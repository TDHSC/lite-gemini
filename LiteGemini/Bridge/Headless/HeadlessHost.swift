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
        run(options: options)
    }

    /// Shared by `--headless` and the `--live-smoke` alias (which builds its options itself).
    static func run(options: HeadlessOptions) -> Never {
        if options.recoveryLedgerPath != nil {
            // `--ledger` only makes sense with the cleanup command.
            if let command = options.oneShotCommand,
               let object = (try? JSONSerialization.jsonObject(with: Data(command.utf8))) as? [String: Any],
               (object["cmd"] as? String) != "cleanup" {
                HeadlessSupport.writeStderr("[HEADLESS] Argument error: --ledger can only be combined with the cleanup command.")
                Darwin.exit(2)
            }
        }
        if options.showHelp {
            HeadlessSupport.writeStdout(HeadlessOptions.usageText)
            Darwin.exit(0)
        }

        var scenario: HeadlessScenario?
        if let path = options.scenarioPath {
            if options.oneShotCommand != nil || options.recoveryLedgerPath != nil {
                HeadlessSupport.writeStderr("[HEADLESS] Argument error: --scenario cannot be combined with --command or --ledger.")
                Darwin.exit(2)
            }
            let loaded: HeadlessScenario
            do {
                loaded = try HeadlessScenario.load(path: path)
            } catch let error as HeadlessScenario.LoadError {
                HeadlessSupport.writeStderr("[HEADLESS] Scenario error: \(error.message)")
                Darwin.exit(2)
            } catch {
                HeadlessSupport.writeStderr("[HEADLESS] Scenario error: \(error.localizedDescription)")
                Darwin.exit(2)
            }
            if let only = options.onlyGroups {
                let unknown = only.subtracting(loaded.groups).sorted()
                if !unknown.isEmpty {
                    HeadlessSupport.writeStderr("[HEADLESS] Argument error: unknown --only group(s) \(unknown.joined(separator: ", ")). Groups in this scenario: \(loaded.groups.joined(separator: ", ")).")
                    Darwin.exit(2)
                }
            }
            let unmet = loaded.unmetRequirements(for: options)
            if !unmet.isEmpty {
                HeadlessSupport.writeStderr("\(options.logPrefix) [SKIP] Scenario '\(loaded.name)' - requires \(unmet.joined(separator: ", "))")
                if let reportPath = options.reportPath {
                    HeadlessScenarioRunner.writeReport(
                        HeadlessScenarioRunner.skippedReport(scenario: loaded, options: options, unmet: unmet),
                        to: reportPath
                    )
                }
                Darwin.exit(0)
            }
            scenario = loaded
        } else if options.reportPath != nil || options.onlyGroups != nil {
            HeadlessSupport.writeStderr("[HEADLESS] Argument error: --report and --only need --scenario.")
            Darwin.exit(2)
        }

        if options.transport == .demo {
            // The demo transport has no web view, so nothing needs AppKit. Skipping NSApplication
            // lets a demo scenario run where there is no WindowServer session (CI runners, ssh).
            let host = HeadlessHost(options: options, scenario: scenario)
            host.start()
            dispatchMain()
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = HeadlessAppDelegate(options: options, scenario: scenario)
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
    private let scenario: HeadlessScenario?
    private var host: HeadlessHost?

    init(options: HeadlessOptions, scenario: HeadlessScenario?) {
        self.options = options
        self.scenario = scenario
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let host = HeadlessHost(options: options, scenario: scenario)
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
    private let scenario: HeadlessScenario?
    private var scenarioRunner: HeadlessScenarioRunner?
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

    init(options: HeadlessOptions, scenario: HeadlessScenario? = nil) {
        self.options = options
        self.scenario = scenario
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
            let ledger: SideEffectLedger
            if let recovery = options.recoveryLedgerPath {
                ledger = try SideEffectLedger(loading: URL(fileURLWithPath: recovery))
            } else {
                ledger = try SideEffectLedger(
                    path: runDirectory.appendingPathComponent("ledger.json"),
                    runId: runId
                )
            }
            let dispatcher = HeadlessCommandDispatcher(world: world, ledger: ledger)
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
            "[HEADLESS] run=\(runId) transport=\(options.transport.rawValue) allowHistory=\(options.allowHistory) allowPublic=\(options.allowPublic) allowExternal=\(options.allowExternal) ledger=\(dispatcher?.ledger.path.path ?? "-")"
        )

        if let scenario, let dispatcher {
            let runner = HeadlessScenarioRunner(scenario: scenario, options: options)
            scenarioRunner = runner
            await runner.run { [weak self] request, fullState in
                guard let self else {
                    return .init(result: nil, error: HeadlessError(.internalError, "Host went away."), state: .null, ms: 0)
                }
                return await self.perform(request, dispatcher: dispatcher, fullState: fullState)
            }
            await finish(exitCode: runner.passed ? 0 : 1)
            return
        }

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
        let isSingleShot = options.oneShotCommand != nil || options.recoveryLedgerPath != nil
        await finish(exitCode: isSingleShot && anyFailure ? 1 : 0)
    }

    private static func startsDetachedGeneration(_ request: HeadlessRequest) -> Bool {
        ["send", "regenerate", "edit"].contains(request.cmd)
            && ((try? request.args.string("wait")) ?? nil) == "none"
    }

    private func handle(_ request: HeadlessRequest) async {
        guard let dispatcher else { return }
        let outcome = await perform(request, dispatcher: dispatcher, fullState: dispatcher.wantsFullState(request))
        if outcome.error != nil { anyFailure = true }
        let response = HeadlessWire.response(
            id: request.id, ms: outcome.ms, result: outcome.result, error: outcome.error, state: outcome.state
        )
        HeadlessSupport.writeStdout(HeadlessWire.serialize(response))
    }

    /// Runs one request and projects the state after it. Shared by session lines and scenario steps.
    private func perform(
        _ request: HeadlessRequest,
        dispatcher: HeadlessCommandDispatcher,
        fullState: Bool
    ) async -> HeadlessScenarioRunner.Outcome {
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
            if case .conversationNotFound = error {
                failure = HeadlessError(.notFound, error.errorDescription ?? String(describing: error))
            } else {
                failure = HeadlessError(.session, error.errorDescription ?? String(describing: error))
            }
        } catch let error as GeminiTransportActionError {
            if case .graphQLError(let code, _) = error {
                failure = HeadlessError(.session, error.errorDescription ?? String(describing: error), code: code)
            } else {
                failure = HeadlessError(.session, error.errorDescription ?? String(describing: error))
            }
        } catch {
            failure = HeadlessError(.internalError, error.localizedDescription)
        }
        let ms = HeadlessSupport.durationMilliseconds(ContinuousClock.now - started)
        return .init(result: result, error: failure, state: dispatcher.projector.project(full: fullState), ms: ms)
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
        if let command = options.oneShotCommand ?? (options.recoveryLedgerPath != nil ? #"{"id":"cleanup","cmd":"cleanup"}"# : nil) {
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
        var exitCode = exitCode
        if let runner = scenarioRunner, exitCode >= 128 || (exitCode != 0 && runner.records.count < runner.scenario.steps.count) {
            runner.abort(reason: exitCode >= 128 ? "interrupted by signal \(exitCode - 128)" : "overall timeout (\(Int(options.timeoutSeconds))s) exceeded")
        }
        var cleanupJSON: SmokeJSON?
        var cleanupOk = true

        // Cleanup runs on every way out except a crash or SIGKILL (those leave the ledger on disk for
        // `cleanup --ledger`). The run loop stays alive until it finishes, bounded by its own
        // deadline; a watchdog on a non-main queue force-exits if the main actor ever wedges.
        if let dispatcher, dispatcher.ledger.hasPendingDeletions || !dispatcher.ledger.manualFollowUps.isEmpty {
            let budget = Self.cleanupBudgetSeconds
            DispatchQueue.global().asyncAfter(deadline: .now() + budget + 30) {
                HeadlessSupport.writeStderr("[HEADLESS] Cleanup did not finish in time; leaving the ledger for 'cleanup --ledger'.")
                Darwin._exit(1)
            }
            let report = await dispatcher.cleanupAll(deadline: ContinuousClock.now.advanced(by: .seconds(budget)))
            var event = report.toJSON(ledgerPath: dispatcher.ledger.path.path)
            cleanupJSON = event
            cleanupOk = report.failed.isEmpty
            if case .object(var fields) = event {
                fields["event"] = .string("cleanup")
                event = .object(fields)
            }
            HeadlessSupport.writeStdout(HeadlessWire.serialize(event))
            for failure in report.failed {
                HeadlessSupport.writeStderr("[HEADLESS] LEFTOVER \(failure.id): \(failure.error)")
            }
            for export in report.manual {
                HeadlessSupport.writeStderr("[HEADLESS] MANUAL FOLLOW-UP: \(export.service ?? "export") \(export.url ?? "")")
            }
            if !report.failed.isEmpty {
                HeadlessSupport.writeStderr("[HEADLESS] Retry with: lg-headless.sh cleanup --ledger \(dispatcher.ledger.path.path)")
                exitCode = exitCode == 0 ? 1 : exitCode
            }
        }
        if let runner = scenarioRunner {
            HeadlessSupport.writeStderr(runner.summaryLine(cleanupOk: cleanupOk))
            if let reportPath = options.reportPath {
                HeadlessScenarioRunner.writeReport(
                    runner.reportJSON(authUser: dispatcher?.workspace.activeAuthUserIndex, cleanup: cleanupJSON),
                    to: reportPath
                )
            }
            if !runner.passed { exitCode = exitCode == 0 ? 1 : exitCode }
        }
        await world?.tearDown()
        if lockDescriptor >= 0 {
            flock(lockDescriptor, LOCK_UN)
            close(lockDescriptor)
        }
        // Flush only our output streams: `fflush(nil)` also locks stdin, which the reader thread holds
        // while blocked in `readLine`, so an idle session killed by SIGTERM would hang here forever.
        Darwin.fflush(stdout)
        Darwin.fflush(stderr)
        Darwin.exit(exitCode)
    }

    private static let cleanupBudgetSeconds: Double = 180

    private static func makeRunId() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(formatter.string(from: Date()))-\(getpid())"
    }
}
#endif
