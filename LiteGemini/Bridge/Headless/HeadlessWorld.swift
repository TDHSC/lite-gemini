#if LG_HEADLESS_CLI
import AppKit
import Combine
import Foundation
import WebKit

// MARK: - HeadlessWorld

/// The object graph a headless run drives: the same `GeminiSessionEngine` -> `ChatSessionStore` ->
/// `MainWorkspaceStore` chain the main window uses, without views. `MainWorkspaceStore` has no
/// window or app-delegate dependency (its initializer takes a transport, a cache, and closures), so
/// no protocol seam was needed; everything that reads preferences or touches disk is injected:
///
/// - preferences: a throwaway `UserDefaults(suiteName:)` removed at teardown,
/// - conversation cache: a `SWRConversationCache` rooted in the run directory, observing a private
///   `NotificationCenter` so a `browsingDataCleared` post in this process cannot reach anything else,
/// - cookies: cloned into a non-persistent `WKWebsiteDataStore`.
@MainActor
final class HeadlessWorld {

    /// Mutable box behind the `defaultTemporaryChat` closure that the engine and workspace call.
    final class TemporaryDefaultBox {
        var value: Bool
        init(_ value: Bool) { self.value = value }
    }

    let options: HeadlessOptions
    let runId: String
    let runDirectory: URL
    let engine: GeminiSessionEngine?
    let transport: any ChatTransport
    let session: ChatSessionStore
    let workspace: MainWorkspaceStore
    let temporaryDefault: TemporaryDefaultBox
    let clonedCookieCount: Int
    /// Resolved `?authuser=N` for `boot`, from `--auth-user` or the app's last active account.
    let defaultAuthUser: Int?
    /// Host surface `state.ui` is computed for; changed by `state`/`boot` `surface` and `compactWidth`.
    var uiSurface = ChatActionSurface.main

    private var hostWindow: NSWindow?
    private let defaultsSuiteName: String

    private init(
        options: HeadlessOptions,
        runId: String,
        runDirectory: URL,
        engine: GeminiSessionEngine?,
        transport: any ChatTransport,
        session: ChatSessionStore,
        workspace: MainWorkspaceStore,
        temporaryDefault: TemporaryDefaultBox,
        clonedCookieCount: Int,
        defaultAuthUser: Int?,
        hostWindow: NSWindow?,
        defaultsSuiteName: String
    ) {
        self.options = options
        self.runId = runId
        self.runDirectory = runDirectory
        self.engine = engine
        self.transport = transport
        self.session = session
        self.workspace = workspace
        self.temporaryDefault = temporaryDefault
        self.clonedCookieCount = clonedCookieCount
        self.defaultAuthUser = defaultAuthUser
        self.hostWindow = hostWindow
        self.defaultsSuiteName = defaultsSuiteName
    }

    // MARK: Construction

    static func make(options: HeadlessOptions, runId: String, runDirectory: URL) async throws -> HeadlessWorld {
        let suiteName = "io.github.tdhsc.LiteGemini.headless.\(runId)"
        guard let throwawayDefaults = UserDefaults(suiteName: suiteName) else {
            throw HeadlessError(.internalError, "Could not create the throwaway UserDefaults suite.")
        }
        throwawayDefaults.removePersistentDomain(forName: suiteName)

        let temporaryDefault = TemporaryDefaultBox(true)
        let privateCenter = NotificationCenter()
        let cache = SWRConversationCache(
            baseDirectory: runDirectory.appendingPathComponent("cache", isDirectory: true),
            notificationCenter: privateCenter
        )

        let engine: GeminiSessionEngine?
        let transport: any ChatTransport
        var hostWindow: NSWindow?
        var cookieCount = 0

        switch options.transport {
        case .live:
            let (ephemeralStore, cloned) = await HeadlessSupport.makeEphemeralDataStoreCloningDefaultCookies()
            cookieCount = cloned
            let registry = AccountRegistry(defaults: throwawayDefaults, notificationCenter: privateCenter)
            let liveEngine = GeminiSessionEngine(
                websiteDataStore: ephemeralStore,
                userAgent: HeadlessSupport.resolveReadOnlyUserAgent(defaults: throwawayDefaults),
                surfaceBackgroundColor: AppDelegate.geminiSurfaceNSColor,
                defaultTemporaryChat: { [temporaryDefault] in temporaryDefault.value },
                accountRegistry: registry,
                requestTimeout: .seconds(25)
            )
            hostWindow = HeadlessSupport.makeOffscreenHostWindow(for: liveEngine.webView)
            engine = liveEngine
            transport = liveEngine
            // One AppKit/SwiftUI layout pass so HiddenSessionWebViewHost mounts the 1280x800 web view.
            try? await Task.sleep(for: .milliseconds(50))
        case .demo:
            #if DEBUG
            engine = nil
            transport = DemoChatTransport()
            #else
            throw HeadlessError(.notSupported, "--transport demo needs a Debug build (DemoChatTransport is DEBUG-only).")
            #endif
        }

        let session = ChatSessionStore(
            transport: transport,
            cache: nil,
            initialTemporaryChat: false,
            attachToTransportEvents: false
        )
        let workspace = MainWorkspaceStore(
            transport: transport,
            cache: cache,
            session: session,
            defaultTemporaryChat: { [temporaryDefault] in temporaryDefault.value },
            clearDataNotificationName: SWRConversationCache.defaultClearDataNotificationName,
            notificationCenter: privateCenter
        )

        return HeadlessWorld(
            options: options,
            runId: runId,
            runDirectory: runDirectory,
            engine: engine,
            transport: transport,
            session: session,
            workspace: workspace,
            temporaryDefault: temporaryDefault,
            clonedCookieCount: cookieCount,
            defaultAuthUser: options.authUser ?? Self.peekLastActiveAuthUser(),
            hostWindow: hostWindow,
            defaultsSuiteName: suiteName
        )
    }

    /// Reads (never writes) the app's last active account index so a bare `boot` targets the same
    /// Google account the owner uses. `--auth-user` or `boot {authUser}` overrides it.
    private static func peekLastActiveAuthUser() -> Int? {
        let key = "lastActiveAuthUserIndex"
        guard UserDefaults.standard.object(forKey: key) != nil else { return nil }
        let stored = UserDefaults.standard.integer(forKey: key)
        return stored >= 0 ? stored : nil
    }

    // MARK: Temporary-chat verification

    /// Confirms that the chat mode the store reports is the mode the page is really in, so a prompt
    /// can never land in saved history while the store believes it is temporary. Mock transports have
    /// no page and pass trivially.
    ///
    /// - Parameter correct: `true` toggles the page to match `expected` when it disagrees (boot,
    ///   `new_chat`, `set_temporary`); `false` only reports (pre-send guard).
    func verifyTemporaryMode(expected: Bool, reason: String, correct: Bool) async throws {
        guard let engine else { return }
        var domState = await engine.temporaryChatController.readState()

        // `nil` means the toggle is absent (for example inside a saved conversation).
        func isConsistent(_ state: Bool?) -> Bool {
            expected ? (correct ? state == true : state != false) : state != true
        }

        if correct, !isConsistent(domState) {
            try await engine.temporaryChatController.setTemporaryChat(expected, reason: reason)
            domState = await engine.temporaryChatController.readState()
        }

        guard isConsistent(domState) else {
            throw HeadlessError(
                .invalidState,
                "Page temporary-chat state (\(domState.map(String.init) ?? "absent")) does not match the expected \(expected)."
            )
        }
    }

    // MARK: Teardown

    func tearDown() async {
        if session.isStreaming {
            await session.stop()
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
        hostWindow = nil
        UserDefaults(suiteName: defaultsSuiteName)?.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: runDirectory.appendingPathComponent("cache", isDirectory: true))
    }
}
#endif
