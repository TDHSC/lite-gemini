import AppKit
import Darwin
import Foundation
import SwiftUI
import WebKit

// MARK: - LiveSmokeRunner

/// Headless, zero-UI live temporary-chat smoke test runner triggered by `--live-smoke` or
/// `LITE_GEMINI_LIVE_SMOKE=1`.
///
/// Clones cookies non-destructively from `WKWebsiteDataStore.default()` into a fresh
/// `WKWebsiteDataStore.nonPersistent()`, mounts `GeminiSessionEngine.webView` inside an
/// invisible offscreen `1280×800` `HiddenSessionWebViewHost`, and runs a 7-step live
/// temporary-chat verification suite without mutating `UserDefaults` or `SWRConversationCache`.
@MainActor
enum LiveSmokeRunner {

    // MARK: - Types

    nonisolated enum StepID: String, CaseIterable, Equatable, Hashable, Sendable {
        case bootAndTempChat = "boot_and_temp_chat"
        case sendAndPostFinalSettle = "send_and_post_final_settle"
        case regenerateFirst = "regenerate_first"
        case regenerateSecondConsecutive = "regenerate_second_consecutive"
        case editCancelAndUnchangedAutoRegenerate = "edit_cancel_and_unchanged_auto_regenerate"
        case editModifiedPrompt = "edit_modified_prompt"
        case postEditRegenerate = "post_edit_regenerate"
    }

    nonisolated enum StepStatus: String, Equatable, Sendable {
        case pass = "PASS"
        case fail = "FAIL"
        case skip = "SKIP"
    }

    nonisolated struct Options: Equatable, Sendable {
        static let defaultTimeoutSeconds: Double = 150

        let authUserOverride: Int?
        let timeoutSeconds: Double
        let jsonOutPath: String?
        let onlySteps: Set<StepID>?
        let showHelp: Bool

        init(
            authUserOverride: Int? = nil,
            timeoutSeconds: Double = Options.defaultTimeoutSeconds,
            jsonOutPath: String? = nil,
            onlySteps: Set<StepID>? = nil,
            showHelp: Bool = false
        ) {
            self.authUserOverride = authUserOverride
            self.timeoutSeconds = timeoutSeconds
            self.jsonOutPath = jsonOutPath
            self.onlySteps = onlySteps
            self.showHelp = showHelp
        }
    }

    nonisolated enum ParseError: Error, Equatable, Sendable {
        case invalidArgument(String)

        var message: String {
            switch self {
            case .invalidArgument(let detail):
                return detail
            }
        }
    }

    private nonisolated struct StepFailure: Error, Sendable {
        let message: String

        init(_ message: String) {
            self.message = message
        }
    }

    private nonisolated struct StepReport: Sendable {
        let name: String
        let status: StepStatus
        let durationMs: Int
        let error: String?
        let diagnostics: [String: SmokeJSON]?

        func toSmokeJSON() -> SmokeJSON {
            var dict: [String: SmokeJSON] = [
                "name": .string(name),
                "status": .string(status.rawValue),
                "durationMs": .int(durationMs)
            ]
            if let error {
                dict["error"] = .string(error)
            }
            if let diagnostics {
                dict["diagnostics"] = .object(diagnostics)
            }
            return .object(dict)
        }
    }

    // MARK: - Launch Interception

    /// Returns `true` when process launch arguments or environment opt into the live smoke runner.
    nonisolated static func shouldInterceptLaunch(
        arguments: [String],
        environment: [String: String]
    ) -> Bool {
        arguments.contains("--live-smoke") || environment["LITE_GEMINI_LIVE_SMOKE"] == "1"
    }

    /// Parses CLI options for the live smoke suite.
    nonisolated static func parseOptions(
        arguments: [String]
    ) -> Result<Options, ParseError> {
        var authUserOverride: Int?
        var timeoutSeconds = Options.defaultTimeoutSeconds
        var jsonOutPath: String?
        var onlySteps: Set<StepID>?
        var showHelp = false

        var index = 1
        while index < arguments.count {
            let arg = arguments[index]

            func requireValue(for flag: String, inlineValue: String?) -> Result<String, ParseError> {
                if let inlineValue {
                    guard !inlineValue.isEmpty else {
                        return .failure(.invalidArgument("Missing value for \(flag)."))
                    }
                    return .success(inlineValue)
                }
                guard index + 1 < arguments.count else {
                    return .failure(.invalidArgument("Missing value for \(flag)."))
                }
                index += 1
                let next = arguments[index]
                guard !next.isEmpty else {
                    return .failure(.invalidArgument("Missing value for \(flag)."))
                }
                return .success(next)
            }

            if arg == "--live-smoke" {
                index += 1
                continue
            }
            if arg == "--help" || arg == "-h" {
                showHelp = true
                index += 1
                continue
            }
            if arg.hasPrefix("-psn_") {
                index += 1
                continue
            }
            if arg == "-NSDocumentRevisionsDebugMode" || arg == "-AppleLanguages" {
                index += 2
                continue
            }

            if arg == "--auth-user" || arg.hasPrefix("--auth-user=") {
                let inline = arg.hasPrefix("--auth-user=") ? String(arg.dropFirst("--auth-user=".count)) : nil
                switch requireValue(for: "--auth-user", inlineValue: inline) {
                case .failure(let err):
                    return .failure(err)
                case .success(let raw):
                    guard let parsed = Int(raw), parsed >= 0 else {
                        return .failure(.invalidArgument("Invalid --auth-user value '\(raw)' (expected non-negative integer)."))
                    }
                    authUserOverride = parsed
                }
                index += 1
                continue
            }

            if arg == "--timeout" || arg.hasPrefix("--timeout=") {
                let inline = arg.hasPrefix("--timeout=") ? String(arg.dropFirst("--timeout=".count)) : nil
                switch requireValue(for: "--timeout", inlineValue: inline) {
                case .failure(let err):
                    return .failure(err)
                case .success(let raw):
                    guard let parsed = Double(raw), parsed.isFinite, parsed > 0 else {
                        return .failure(.invalidArgument("Invalid --timeout value '\(raw)' (expected positive number of seconds)."))
                    }
                    timeoutSeconds = parsed
                }
                index += 1
                continue
            }

            if arg == "--json-out" || arg.hasPrefix("--json-out=") {
                let inline = arg.hasPrefix("--json-out=") ? String(arg.dropFirst("--json-out=".count)) : nil
                switch requireValue(for: "--json-out", inlineValue: inline) {
                case .failure(let err):
                    return .failure(err)
                case .success(let raw):
                    jsonOutPath = raw
                }
                index += 1
                continue
            }

            if arg == "--only" || arg.hasPrefix("--only=") {
                let inline = arg.hasPrefix("--only=") ? String(arg.dropFirst("--only=".count)) : nil
                switch requireValue(for: "--only", inlineValue: inline) {
                case .failure(let err):
                    return .failure(err)
                case .success(let raw):
                    let tokens = raw
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    guard !tokens.isEmpty else {
                        return .failure(.invalidArgument("Empty --only filter."))
                    }
                    var selected: Set<StepID> = onlySteps ?? []
                    for token in tokens {
                        guard let step = StepID(rawValue: token) else {
                            let valid = StepID.allCases.map(\.rawValue).joined(separator: ", ")
                            return .failure(.invalidArgument("Unknown step '\(token)' in --only. Valid steps: \(valid)"))
                        }
                        selected.insert(step)
                    }
                    onlySteps = selected
                }
                index += 1
                continue
            }

            return .failure(.invalidArgument("Unrecognized argument '\(arg)'. Run with --live-smoke --help for usage."))
        }

        return .success(Options(
            authUserOverride: authUserOverride,
            timeoutSeconds: timeoutSeconds,
            jsonOutPath: jsonOutPath,
            onlySteps: onlySteps,
            showHelp: showHelp
        ))
    }

    // MARK: - Process Entry Point

    /// Boots a non-activating AppKit run loop, executes the live temporary-chat smoke suite,
    /// tears down all WebKit resources, and terminates the process with exit code `0` or `1`.
    static func runAndExit(
        arguments: [String],
        environment: [String: String]
    ) -> Never {
        let options: Options
        switch parseOptions(arguments: arguments) {
        case .success(let parsed):
            options = parsed
        case .failure(let error):
            HeadlessSupport.writeStderr("[LIVE SMOKE] Argument error: \(error.message)")
            HeadlessSupport.writeStderr(usageText)
            Darwin.fflush(nil)
            Darwin.exit(2)
        }

        if options.showHelp {
            HeadlessSupport.writeStdout(usageText)
            Darwin.fflush(nil)
            Darwin.exit(0)
        }

        let app = NSApplication.shared
        // `.accessory` provides full WindowServer / CALayer backing required by WKWebView while
        // showing no Dock icon, no menu bar, and never activating or stealing focus from the user.
        app.setActivationPolicy(.accessory)

        let delegate = SmokeAppDelegate(options: options)
        app.delegate = delegate

        withExtendedLifetime(delegate) {
            app.run()
        }

        Darwin.fflush(nil)
        Darwin.exit(1)
    }

    // MARK: - AppKit Delegate

    @MainActor
    private final class SmokeAppDelegate: NSObject, NSApplicationDelegate {
        private let options: Options
        private var coordinator: SmokeSessionCoordinator?

        init(options: Options) {
            self.options = options
            super.init()
        }

        func applicationDidFinishLaunching(_ notification: Notification) {
            let coordinator = SmokeSessionCoordinator(options: options)
            self.coordinator = coordinator
            coordinator.start()
        }
    }

    // MARK: - Suite Coordinator

    @MainActor
    private final class SmokeSessionCoordinator {
        private let options: Options
        private let suiteStartedAt: ContinuousClock.Instant = .now

        private var suiteTask: Task<Void, Never>?
        private var watchdogTask: Task<Void, Never>?
        private var didFinalize: Bool = false

        private var targetAuthUser: Int?
        private var clonedCookieCount: Int = 0
        private var engine: GeminiSessionEngine?
        private var store: ChatSessionStore?
        private var hostWindow: NSWindow?

        private var completedSteps: [StepReport] = []
        private var activeStep: (id: StepID, startedAt: ContinuousClock.Instant)?

        init(options: Options) {
            self.options = options
        }

        func start() {
            watchdogTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await Task.sleep(for: .seconds(self.options.timeoutSeconds))
                } catch {
                    return
                }
                await self.handleOverallTimeout()
            }

            suiteTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.runSuite()
            }
        }

        private func runSuite() async {
            let preferredAuthUser = AccountRegistry.shared.lastActiveAuthUserIndex
            let resolvedAuthUser = options.authUserOverride ?? preferredAuthUser
            self.targetAuthUser = resolvedAuthUser

            let (ephemeralStore, cookieCount) = await HeadlessSupport.makeEphemeralDataStoreCloningDefaultCookies()
            guard !didFinalize, !Task.isCancelled else { return }
            self.clonedCookieCount = cookieCount

            let engine = GeminiSessionEngine(
                websiteDataStore: ephemeralStore,
                userAgent: HeadlessSupport.resolveReadOnlyUserAgent(),
                surfaceBackgroundColor: AppDelegate.geminiSurfaceNSColor,
                defaultTemporaryChat: { false },
                accountRegistry: nil,
                requestTimeout: .seconds(25)
            )
            let store = ChatSessionStore(
                transport: engine,
                cache: nil,
                initialTemporaryChat: false,
                attachToTransportEvents: true
            )
            let hostWindow = HeadlessSupport.makeOffscreenHostWindow(for: engine.webView)

            self.engine = engine
            self.store = store
            self.hostWindow = hostWindow

            // Allow one AppKit/SwiftUI layout pass so HiddenSessionWebViewHost mounts the 1280x800 WKWebView.
            try? await Task.sleep(for: .milliseconds(50))
            guard !didFinalize, !Task.isCancelled else { return }

            let authLabel = resolvedAuthUser.map(String.init) ?? "default"
            HeadlessSupport.writeStdout(
                "[LIVE SMOKE] Starting 7-step temporary-chat suite (authUser=\(authLabel), timeout=\(Int(options.timeoutSeconds))s, cookiesCloned=\(cookieCount))"
            )

            var bootFailed = false
            var sendFailed = false

            for step in StepID.allCases {
                guard !didFinalize, !Task.isCancelled else { return }

                if let onlySteps = options.onlySteps, !onlySteps.contains(step) {
                    recordSkipped(step: step, reason: nil)
                    continue
                }

                if bootFailed && step != .bootAndTempChat {
                    recordSkipped(step: step, reason: "Skipped because \(StepID.bootAndTempChat.rawValue) failed.")
                    continue
                }

                if sendFailed && step != .bootAndTempChat && step != .sendAndPostFinalSettle && store.turns.isEmpty {
                    recordSkipped(step: step, reason: "Skipped because \(StepID.sendAndPostFinalSettle.rawValue) produced no turn.")
                    continue
                }

                let stepStart = ContinuousClock.now
                activeStep = (step, stepStart)

                do {
                    try await executeStep(step, engine: engine, store: store, targetAuthUser: resolvedAuthUser)
                    guard !didFinalize else { return }
                    let elapsedMs = HeadlessSupport.durationMilliseconds(ContinuousClock.now - stepStart)
                    activeStep = nil
                    let report = StepReport(
                        name: step.rawValue,
                        status: .pass,
                        durationMs: elapsedMs,
                        error: nil,
                        diagnostics: nil
                    )
                    completedSteps.append(report)
                    HeadlessSupport.writeStdout("[LIVE SMOKE] [PASS] \(step.rawValue) (\(elapsedMs) ms)")
                } catch {
                    if didFinalize || (error is CancellationError && Task.isCancelled) {
                        return
                    }
                    let elapsedMs = HeadlessSupport.durationMilliseconds(ContinuousClock.now - stepStart)
                    activeStep = nil

                    let rawMessage: String
                    if let failure = error as? StepFailure {
                        rawMessage = failure.message
                    } else if let transportError = error as? ChatTransportError {
                        rawMessage = transportError.errorDescription ?? String(describing: transportError)
                    } else {
                        rawMessage = error.localizedDescription
                    }
                    let sanitizedError = SmokeJSON.redactString(rawMessage)
                    let diagnostics = await HeadlessSupport.captureFailureDiagnostics(engine: engine, store: store)
                    guard !didFinalize else { return }

                    let report = StepReport(
                        name: step.rawValue,
                        status: .fail,
                        durationMs: elapsedMs,
                        error: sanitizedError,
                        diagnostics: diagnostics
                    )
                    completedSteps.append(report)
                    HeadlessSupport.writeStdout("[LIVE SMOKE] [FAIL] \(step.rawValue) (\(elapsedMs) ms) — \(sanitizedError)")

                    if step == .bootAndTempChat {
                        bootFailed = true
                    } else if step == .sendAndPostFinalSettle {
                        sendFailed = true
                    }

                    if store.isStreaming {
                        await store.stop()
                    }
                }
            }

            let failedCount = completedSteps.filter { $0.status == .fail }.count
            await finalizeAndExit(exitCode: failedCount == 0 ? 0 : 1, timedOut: false)
        }

        private func handleOverallTimeout() async {
            guard !didFinalize else { return }
            didFinalize = true
            suiteTask?.cancel()
            suiteTask = nil

            let timeoutMessage = "Overall timeout (\(Int(options.timeoutSeconds))s) exceeded."

            var diagnostics: [String: SmokeJSON]?
            if let engine, let store {
                diagnostics = await HeadlessSupport.captureFailureDiagnostics(engine: engine, store: store, timeout: .seconds(3))
            }

            if let active = activeStep {
                let elapsedMs = HeadlessSupport.durationMilliseconds(ContinuousClock.now - active.startedAt)
                activeStep = nil
                completedSteps.append(StepReport(
                    name: active.id.rawValue,
                    status: .fail,
                    durationMs: elapsedMs,
                    error: timeoutMessage,
                    diagnostics: diagnostics
                ))
                HeadlessSupport.writeStdout("[LIVE SMOKE] [FAIL] \(active.id.rawValue) (\(elapsedMs) ms) — \(timeoutMessage)")
            } else {
                let elapsedMs = HeadlessSupport.durationMilliseconds(ContinuousClock.now - suiteStartedAt)
                let fallbackStep = StepID.allCases.first { step in
                    !completedSteps.contains(where: { $0.name == step.rawValue })
                        && (options.onlySteps?.contains(step) ?? true)
                } ?? .bootAndTempChat
                completedSteps.append(StepReport(
                    name: fallbackStep.rawValue,
                    status: .fail,
                    durationMs: elapsedMs,
                    error: timeoutMessage,
                    diagnostics: diagnostics
                ))
                HeadlessSupport.writeStdout("[LIVE SMOKE] [FAIL] \(fallbackStep.rawValue) (\(elapsedMs) ms) — \(timeoutMessage)")
            }

            let recordedNames = Set(completedSteps.map(\.name))
            for step in StepID.allCases where !recordedNames.contains(step.rawValue) {
                recordSkipped(step: step, reason: "Skipped after overall timeout.")
            }

            await finishTeardownAndExit(exitCode: 1, timedOut: true)
        }

        private func finalizeAndExit(exitCode: Int32, timedOut: Bool) async {
            guard !didFinalize else { return }
            didFinalize = true
            watchdogTask?.cancel()
            watchdogTask = nil
            await finishTeardownAndExit(exitCode: exitCode, timedOut: timedOut)
        }

        private func finishTeardownAndExit(exitCode: Int32, timedOut: Bool) async {
            let totalDurationMs = HeadlessSupport.durationMilliseconds(ContinuousClock.now - suiteStartedAt)
            let passedCount = completedSteps.filter { $0.status == .pass }.count
            let failedCount = completedSteps.filter { $0.status == .fail }.count
            let skippedCount = completedSteps.filter { $0.status == .skip }.count

            if let jsonOutPath = options.jsonOutPath {
                writeJSONReport(
                    to: jsonOutPath,
                    exitCode: exitCode,
                    timedOut: timedOut,
                    totalDurationMs: totalDurationMs,
                    passedCount: passedCount,
                    failedCount: failedCount,
                    skippedCount: skippedCount
                )
            }

            HeadlessSupport.writeStdout(
                "[LIVE SMOKE] Summary: passed=\(passedCount) failed=\(failedCount) skipped=\(skippedCount) totalMs=\(totalDurationMs)"
            )

            await tearDownEnvironment()
            Darwin.fflush(nil)
            Darwin.exit(exitCode)
        }

        private func tearDownEnvironment() async {
            if let store, store.isStreaming {
                await store.stop()
            }
            if let engine {
                engine.webView.stopLoading()
                engine.webView.navigationDelegate = nil
                engine.webView.uiDelegate = nil
                engine.onEvent = nil
            }
            if let hostWindow {
                hostWindow.contentView = nil
                hostWindow.orderOut(nil)
                hostWindow.close()
            }
            self.store = nil
            self.engine = nil
            self.hostWindow = nil
        }

        private func recordSkipped(step: StepID, reason: String?) {
            let report = StepReport(
                name: step.rawValue,
                status: .skip,
                durationMs: 0,
                error: reason,
                diagnostics: nil
            )
            completedSteps.append(report)
            HeadlessSupport.writeStdout("[LIVE SMOKE] [SKIP] \(step.rawValue) (0 ms)")
        }

        // MARK: - 7-Step Live Temporary-Chat Suite

        private func executeStep(
            _ step: StepID,
            engine: GeminiSessionEngine,
            store: ChatSessionStore,
            targetAuthUser: Int?
        ) async throws {
            switch step {
            case .bootAndTempChat:
                try await runBootAndTempChat(engine: engine, store: store, targetAuthUser: targetAuthUser)
            case .sendAndPostFinalSettle:
                try await runSendAndPostFinalSettle(store: store)
            case .regenerateFirst:
                try await runRegenerate(store: store, stepLabel: "first regenerate")
            case .regenerateSecondConsecutive:
                try await runRegenerate(store: store, stepLabel: "second consecutive regenerate")
            case .editCancelAndUnchangedAutoRegenerate:
                try await runEditCancelAndUnchangedAutoRegenerate(store: store)
            case .editModifiedPrompt:
                try await runEditModifiedPrompt(store: store)
            case .postEditRegenerate:
                try await runPostEditRegenerate(engine: engine, store: store)
            }
        }

        private func runBootAndTempChat(
            engine: GeminiSessionEngine,
            store: ChatSessionStore,
            targetAuthUser: Int?
        ) async throws {
            let home = try await engine.loadHome(authUser: targetAuthUser, temporaryChat: true)
            switch home.authState {
            case .signedOut:
                throw StepFailure("Not signed into Google in Lite Gemini. Sign in once in Lite Gemini.app and re-run.")
            case .unknown:
                throw StepFailure("Not signed into Google in Lite Gemini (auth state unresolved). Sign in once in Lite Gemini.app and re-run.")
            case .signedIn:
                break
            }

            store.applyHomeMetadata(home)
            if !store.isTemporaryChat {
                await store.setTemporaryChat(true)
                guard store.isTemporaryChat, store.lastErrorMessage == nil, store.challengeBanner == nil else {
                    throw StepFailure(
                        "Failed to enable temporary chat via store.setTemporaryChat(true) (isTemporaryChat=\(store.isTemporaryChat), lastError=\(store.lastErrorMessage ?? "nil"), challenge=\(store.challengeBanner?.message ?? "nil"))."
                    )
                }
            } else if await engine.temporaryChatController.readState() != true {
                // `loadHome` may optimistically assume temporary chat before `<temp-chat-button>` renders;
                // explicitly toggle and confirm the DOM state so no prompt can ever land in saved history.
                try await engine.temporaryChatController.setTemporaryChat(true, reason: "liveSmokeBoot")
            }

            let domTempEnabled = await engine.temporaryChatController.readState()
            guard store.isTemporaryChat,
                  domTempEnabled == true,
                  store.lastErrorMessage == nil,
                  store.challengeBanner == nil else {
                throw StepFailure(
                    "Temporary chat verification failed (store.isTemporaryChat=\(store.isTemporaryChat), domTempEnabled=\(domTempEnabled.map(String.init) ?? "nil"), lastError=\(store.lastErrorMessage ?? "nil"), challenge=\(store.challengeBanner?.message ?? "nil"))."
                )
            }
        }

        private func runSendAndPostFinalSettle(store: ChatSessionStore) async throws {
            let prompt = "Reply with ONLY the word PINEAPPLE."
            let flushesBefore = store.coalescedFlushCount
            store.draft.text = prompt
            await store.send()

            try verifyCleanSingleTurnResponse(
                store: store,
                flushesBefore: flushesBefore,
                context: "send_and_post_final_settle (immediate)"
            )

            try await Task.sleep(for: .milliseconds(600))

            guard store.turns.count == 1,
                  store.lastErrorMessage == nil,
                  store.challengeBanner == nil else {
                throw StepFailure(
                    "Post-final settle regression detected after 600ms (turns=\(store.turns.count), lastError=\(store.lastErrorMessage ?? "nil"), challenge=\(store.challengeBanner?.message ?? "nil"))."
                )
            }
        }

        private func runRegenerate(
            store: ChatSessionStore,
            stepLabel: String
        ) async throws {
            guard store.turns.count == 1 else {
                throw StepFailure("Expected 1 existing turn before \(stepLabel), found \(store.turns.count).")
            }

            let flushesBefore = store.coalescedFlushCount
            await store.regenerateLastTurn()
            try await Task.sleep(for: .milliseconds(400))

            try verifyCleanSingleTurnResponse(
                store: store,
                flushesBefore: flushesBefore,
                context: stepLabel
            )
        }

        private func runEditCancelAndUnchangedAutoRegenerate(store: ChatSessionStore) async throws {
            guard store.turns.count == 1 else {
                throw StepFailure("Expected 1 existing turn before edit_cancel_and_unchanged_auto_regenerate, found \(store.turns.count).")
            }

            store.beginEditingLastTurn()
            guard store.draft.isEditing else {
                throw StepFailure("Expected store.draft.isEditing == true after first beginEditingLastTurn().")
            }

            store.cancelEditing()
            try await Task.sleep(for: .milliseconds(250))
            guard !store.draft.isEditing else {
                throw StepFailure("Expected store.draft.isEditing == false after cancelEditing().")
            }

            store.beginEditingLastTurn()
            guard store.draft.isEditing else {
                throw StepFailure("Expected store.draft.isEditing == true after second beginEditingLastTurn().")
            }

            let flushesBefore = store.coalescedFlushCount
            await store.send()
            try await Task.sleep(for: .milliseconds(400))

            guard !store.draft.isEditing else {
                throw StepFailure("Expected store.draft.isEditing == false after unchanged-text edit auto-regenerate.")
            }

            try verifyCleanSingleTurnResponse(
                store: store,
                flushesBefore: flushesBefore,
                context: "unchanged-text edit auto-regenerate"
            )
        }

        private func runEditModifiedPrompt(store: ChatSessionStore) async throws {
            guard store.turns.count == 1 else {
                throw StepFailure("Expected 1 existing turn before edit_modified_prompt, found \(store.turns.count).")
            }

            let updatedPrompt = "Reply with ONLY the digits 42."
            store.beginEditingLastTurn()
            guard store.draft.isEditing else {
                throw StepFailure("Expected store.draft.isEditing == true before modified edit submission.")
            }

            store.draft.text = updatedPrompt
            let flushesBefore = store.coalescedFlushCount
            await store.send()
            try await Task.sleep(for: .milliseconds(400))

            guard !store.draft.isEditing else {
                throw StepFailure("Expected store.draft.isEditing == false after modified prompt edit.")
            }

            try verifyCleanSingleTurnResponse(
                store: store,
                flushesBefore: flushesBefore,
                context: "edit_modified_prompt"
            )

            guard store.turns[0].userPrompt == updatedPrompt else {
                throw StepFailure("Expected turns[0].userPrompt to equal updated prompt after edit.")
            }

            let markdown = store.turns[0].assistantMarkdown
            guard markdown.contains("42") else {
                throw StepFailure("Expected edited turn assistantMarkdown to contain '42' (charCount=\(markdown.count)).")
            }
        }

        private func runPostEditRegenerate(
            engine: GeminiSessionEngine,
            store: ChatSessionStore
        ) async throws {
            guard store.turns.count == 1 else {
                throw StepFailure("Expected 1 existing turn before post_edit_regenerate, found \(store.turns.count).")
            }

            let flushesBefore = store.coalescedFlushCount
            await store.regenerateLastTurn()
            try await Task.sleep(for: .milliseconds(400))

            guard !store.draft.isEditing else {
                throw StepFailure("Leftover store.draft.isEditing == true after post_edit_regenerate.")
            }

            let hasInlineEditMode = (try? await engine.webView.callAsyncJavaScript(
                "return Boolean(document.querySelector('user-query .query-content.edit-mode'));",
                arguments: [:],
                in: nil,
                contentWorld: .page
            ) as? Bool) ?? false

            guard !hasInlineEditMode else {
                throw StepFailure("Detected leftover DOM inline edit-mode (`user-query .query-content.edit-mode`) after post_edit_regenerate.")
            }

            try verifyCleanSingleTurnResponse(
                store: store,
                flushesBefore: flushesBefore,
                context: "post_edit_regenerate"
            )
        }

        private func verifyCleanSingleTurnResponse(
            store: ChatSessionStore,
            flushesBefore: Int,
            context: String
        ) throws {
            guard store.lastErrorMessage == nil else {
                throw StepFailure("\(context) surfaced lastErrorMessage: \(store.lastErrorMessage ?? "")")
            }
            guard store.challengeBanner == nil else {
                throw StepFailure("\(context) surfaced challengeBanner: \(store.challengeBanner?.message ?? "")")
            }
            guard store.coalescedFlushCount > flushesBefore else {
                throw StepFailure("\(context) completed without receiving any streaming deltas.")
            }
            guard store.turns.count == 1 else {
                throw StepFailure("\(context) expected store.turns.count == 1, got \(store.turns.count).")
            }
            let trimmedMarkdown = store.turns[0].assistantMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedMarkdown.isEmpty else {
                throw StepFailure("\(context) returned empty assistantMarkdown.")
            }
        }

        // MARK: - Diagnostics & JSON Output

        private func writeJSONReport(
            to path: String,
            exitCode: Int32,
            timedOut: Bool,
            totalDurationMs: Int,
            passedCount: Int,
            failedCount: Int,
            skippedCount: Int
        ) {
            let report: SmokeJSON = .object([
                "schemaVersion": .int(1),
                "timestamp": .string(Date().formatted(.iso8601)),
                "passed": .bool(exitCode == 0),
                "timedOut": .bool(timedOut),
                "exitCode": .int(Int(exitCode)),
                "durationMs": .int(totalDurationMs),
                "timeoutSeconds": .double(options.timeoutSeconds),
                "authUser": targetAuthUser.map { .int($0) } ?? .null,
                "cookiesCloned": .int(clonedCookieCount),
                "summary": .object([
                    "total": .int(completedSteps.count),
                    "passed": .int(passedCount),
                    "failed": .int(failedCount),
                    "skipped": .int(skippedCount)
                ]),
                "steps": .array(completedSteps.map { $0.toSmokeJSON() })
            ])

            let foundationObject = report.toFoundationObject()
            guard JSONSerialization.isValidJSONObject(foundationObject) else {
                HeadlessSupport.writeStderr("[LIVE SMOKE] Failed to serialize JSON report (invalid JSON object).")
                return
            }

            do {
                let data = try JSONSerialization.data(
                    withJSONObject: foundationObject,
                    options: [.prettyPrinted, .sortedKeys]
                )
                let fileURL = URL(fileURLWithPath: path)
                let parentURL = fileURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
                try data.write(to: fileURL, options: .atomic)
            } catch {
                HeadlessSupport.writeStderr("[LIVE SMOKE] Failed to write JSON report to \(path): \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Logging & Formatting Helpers

    private nonisolated static let usageText: String = {
        let steps = StepID.allCases.map(\.rawValue).joined(separator: ", ")
        return """
        Usage: "Lite Gemini" --live-smoke [options]

        Options:
          --auth-user <N>          Override Google multi-login authuser index (default: last active)
          --timeout <seconds>      Overall suite timeout in seconds (default: 150)
          --json-out <path>        Write redacted structured JSON report to <path>
          --only <step1,step2>     Run only the specified steps
          --help, -h               Show this help text

        Steps:
          \(steps)
        """
    }()
}
