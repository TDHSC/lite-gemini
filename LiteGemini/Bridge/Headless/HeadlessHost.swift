#if LG_HEADLESS_CLI
import AppKit
import Darwin
import Foundation

// MARK: - HeadlessCLI

/// Entry point for `Lite Gemini --headless` (or `LITE_GEMINI_HEADLESS=1`), compiled only with
/// `-D LG_HEADLESS_CLI`. Boots the same non-activating run loop as `LiveSmokeRunner`
/// (`.accessory` policy: no Dock icon, no menu bar, never takes focus), then serves JSON Lines on
/// stdin/stdout.
@MainActor
enum HeadlessCLI {

    static func shouldInterceptLaunch(arguments: [String], environment: [String: String]) -> Bool {
        HeadlessOptions.shouldInterceptLaunch(arguments: arguments, environment: environment)
    }

    static func runAndExit(arguments: [String], environment: [String: String]) -> Never {
        let options: HeadlessOptions
        switch HeadlessOptions.parse(arguments: arguments) {
        case .success(let parsed):
            options = parsed
        case .failure(let error):
            HeadlessSupport.writeStderr("[HEADLESS] Argument error: \(error.message)")
            HeadlessSupport.writeStderr(HeadlessOptions.usageText)
            Darwin.exit(2)
        }

        if options.showHelp {
            HeadlessSupport.writeStdout(HeadlessOptions.usageText)
            Darwin.exit(0)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = HeadlessAppDelegate(options: options)
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
        Darwin.exit(1)
    }
}

@MainActor
private final class HeadlessAppDelegate: NSObject, NSApplicationDelegate {
    private let options: HeadlessOptions
    private var host: HeadlessHost?

    init(options: HeadlessOptions) {
        self.options = options
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let host = HeadlessHost(options: options)
        self.host = host
        host.start()
    }
}

// MARK: - HeadlessRunLock

/// `flock`-based single-instance lock in `/tmp/lg-headless/`. The kernel drops it when the process
/// dies, so a crashed run never leaves a stale lock behind.
enum HeadlessRunLock {

    static let rootDirectory = URL(fileURLWithPath: "/tmp/lg-headless", isDirectory: true)

    /// Returns the open descriptor (kept for the process lifetime) or the holder's PID text.
    static func acquire() -> Result<Int32, HeadlessError> {
        try? FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let path = rootDirectory.appendingPathComponent("lock").path
        let descriptor = open(path, O_RDWR | O_CREAT, 0o600)
        guard descriptor >= 0 else {
            return .failure(HeadlessError(.io, "Cannot open lock file \(path): errno \(errno)."))
        }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            var buffer = [UInt8](repeating: 0, count: 32)
            let count = pread(descriptor, &buffer, buffer.count, 0)
            let holder = count > 0 ? String(decoding: buffer.prefix(count), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : "unknown"
            close(descriptor)
            return .failure(HeadlessError(.invalidState, "Another headless run is active (pid \(holder)). Only one run at a time."))
        }
        _ = ftruncate(descriptor, 0)
        let pidText = "\(getpid())\n"
        _ = pidText.withCString { pwrite(descriptor, $0, strlen($0), 0) }
        return .success(descriptor)
    }
}

// MARK: - HeadlessHost

/// Owns one headless run: the lock, the run directory, the object graph, the stdin session loop,
/// and orderly shutdown.
@MainActor
final class HeadlessHost {

    private let options: HeadlessOptions
    private var lockDescriptor: Int32 = -1
    private var world: HeadlessWorld?
    private var dispatcher: HeadlessCommandDispatcher?
    private var watchdogTask: Task<Void, Never>?
    private var signalSources: [DispatchSourceSignal] = []
    private var didFinish = false
    private var requestCounter = 0
    private var anyFailure = false

    /// A `"wait": "none"` generation in flight; only then may interleavable commands overtake it.
    private var detachedGenerationRunning = false

    init(options: HeadlessOptions) {
        self.options = options
    }

    func start() {
        switch HeadlessRunLock.acquire() {
        case .success(let descriptor):
            lockDescriptor = descriptor
        case .failure(let error):
            HeadlessSupport.writeStderr("[HEADLESS] \(error.message)")
            Darwin.exit(3)
        }

        installSignalHandlers()
        watchdogTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: .seconds(self.options.timeoutSeconds))
            } catch {
                return
            }
            HeadlessSupport.writeStderr("[HEADLESS] Overall timeout (\(Int(self.options.timeoutSeconds))s) exceeded.")
            await self.finish(exitCode: 1)
        }

        Task { @MainActor [weak self] in
            await self?.run()
        }
    }

    // MARK: Session

    private func run() async {
        let runId = Self.makeRunId()
        let runDirectory = HeadlessRunLock.rootDirectory.appendingPathComponent(runId, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
            let world = try await HeadlessWorld.make(options: options, runId: runId, runDirectory: runDirectory)
            self.world = world
            let dispatcher = HeadlessCommandDispatcher(world: world)
            dispatcher.emitEvent = { event in
                HeadlessSupport.writeStdout(HeadlessWire.serialize(event))
            }
            self.dispatcher = dispatcher
        } catch {
            HeadlessSupport.writeStderr("[HEADLESS] Startup failed: \((error as? HeadlessError)?.message ?? error.localizedDescription)")
            await finish(exitCode: 1)
            return
        }

        HeadlessSupport.writeStderr(
            "[HEADLESS] run=\(runId) transport=\(options.transport.rawValue) allowHistory=\(options.allowHistory) dir=\(runDirectory.path)"
        )

        var inflight: Task<Void, Never>?
        var extras: [Task<Void, Never>] = []

        for await line in makeLineStream() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            requestCounter += 1

            switch HeadlessRequest.parse(line: trimmed, fallbackId: "auto-\(requestCounter)") {
            case .failure(let failure):
                // Chain behind earlier requests so responses stay in request order.
                let previous = inflight
                inflight = Task { @MainActor [weak self] in
                    await previous?.value
                    self?.anyFailure = true
                    self?.emitResponse(id: failure.id, ms: 0, result: nil, error: failure.error, full: false)
                }
            case .success(let request):
                if detachedGenerationRunning, HeadlessCommandDispatcher.interleavableCommands.contains(request.cmd) {
                    extras.append(Task { @MainActor [weak self] in await self?.handle(request) })
                } else {
                    let previous = inflight
                    let detaches = Self.startsDetachedGeneration(request)
                    if detaches { detachedGenerationRunning = true }
                    inflight = Task { @MainActor [weak self] in
                        await previous?.value
                        await self?.handle(request)
                        if detaches { self?.detachedGenerationRunning = false }
                    }
                }
            }
        }

        await inflight?.value
        for task in extras {
            await task.value
        }
        await finish(exitCode: options.oneShotCommand != nil && anyFailure ? 1 : 0)
    }

    private static func startsDetachedGeneration(_ request: HeadlessRequest) -> Bool {
        ["send", "regenerate", "edit"].contains(request.cmd)
            && ((try? request.args.string("wait")) ?? nil) == "none"
    }

    private func handle(_ request: HeadlessRequest) async {
        guard let dispatcher else { return }
        let started = ContinuousClock.now
        var result: SmokeJSON?
        var failure: HeadlessError?
        do {
            // A one-shot `-c` run is a session with one command, so there is no earlier `boot`.
            // Boot implicitly (temporary chat, default account) for commands that need a booted world.
            if options.oneShotCommand != nil, !dispatcher.isBooted,
               !["boot", "state", "wait", "diagnose", "models"].contains(request.cmd) {
                HeadlessSupport.writeStderr("[HEADLESS] one-shot: running an implicit boot (temporary chat) first.")
                _ = try await dispatcher.execute(
                    HeadlessRequest(id: .string("implicit-boot"), cmd: "boot", args: HeadlessArgs())
                )
            }
            result = try await dispatcher.execute(request)
        } catch let error as HeadlessError {
            failure = error
        } catch let error as ChatTransportError {
            failure = HeadlessError(.session, error.errorDescription ?? String(describing: error))
        } catch {
            failure = HeadlessError(.internalError, error.localizedDescription)
        }
        if failure != nil { anyFailure = true }
        let ms = HeadlessSupport.durationMilliseconds(ContinuousClock.now - started)
        emitResponse(
            id: request.id,
            ms: ms,
            result: result,
            error: failure,
            full: dispatcher.wantsFullState(request)
        )
    }

    private func emitResponse(id: SmokeJSON, ms: Int, result: SmokeJSON?, error: HeadlessError?, full: Bool) {
        let state: SmokeJSON
        if let dispatcher {
            state = dispatcher.projector.project(full: full)
        } else {
            state = .null
        }
        let response = HeadlessWire.response(id: id, ms: ms, result: result, error: error, state: state)
        HeadlessSupport.writeStdout(HeadlessWire.serialize(response))
    }

    /// One-shot mode yields the single `--command` JSON; otherwise stdin lines on a helper thread so
    /// the main actor never blocks in `readLine`.
    private func makeLineStream() -> AsyncStream<String> {
        if let command = options.oneShotCommand {
            return AsyncStream { continuation in
                continuation.yield(command)
                continuation.finish()
            }
        }
        return AsyncStream { continuation in
            Thread.detachNewThread {
                while let line = readLine(strippingNewline: true) {
                    continuation.yield(line)
                }
                continuation.finish()
            }
        }
    }

    // MARK: Shutdown

    private func installSignalHandlers() {
        for signalNumber in [SIGINT, SIGTERM] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { [weak self] in
                Task { @MainActor in
                    HeadlessSupport.writeStderr("[HEADLESS] Received signal \(signalNumber); shutting down.")
                    await self?.finish(exitCode: 128 + signalNumber)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func finish(exitCode: Int32) async {
        guard !didFinish else { return }
        didFinish = true
        watchdogTask?.cancel()
        await world?.tearDown()
        if lockDescriptor >= 0 {
            flock(lockDescriptor, LOCK_UN)
            close(lockDescriptor)
        }
        Darwin.fflush(nil)
        Darwin.exit(exitCode)
    }

    private static func makeRunId() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(formatter.string(from: Date()))-\(getpid())"
    }
}
#endif
