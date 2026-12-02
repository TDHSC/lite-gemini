import SwiftUI
import WebKit
import Combine

/// Convenience alias preserving compatibility with legacy `WebViewModel` references.
typealias WebViewModel = ClassicWebViewModel

/// View model managing the Classic `WKWebView` session, navigation delegates, downloads,
/// popups, IME workarounds, and theme synchronization.
class ClassicWebViewModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {

    // MARK: - Constants

    private enum Constants {
        static let geminiURL = URL(string: GeminiBridgeSelectors.Endpoints.appURLString)!
    }

    /// Settings manager reference
    private let settings = SettingsManager.shared

    /// Subscriptions for observing settings changes
    private var cancellables = Set<AnyCancellable>()

    // MARK: - Public Properties

    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    /// Loading error message; non-nil indicates an error occurred
    @Published var errorMessage: String?
    /// Whether the page input field is ready (contenteditable or textarea detected)
    @Published var isPageReady: Bool = false
    /// Latest download notice to show in the window; nil when hidden
    @Published var downloadNotice: DownloadNotice?
    /// Synced background color of the Gemini web page for seamless titlebar & backdrop blending
    @Published var pageBackgroundColor: Color = Color(nsColor: AppDelegate.geminiSurfaceNSColor)
    private(set) var syncedWindowNSColor: NSColor = AppDelegate.geminiSurfaceNSColor
    /// Whether Classic Web Mode has kicked off its initial page load.
    private(set) var hasActivated: Bool = false

    let webView: WKWebView

    /// Owns the web view's downloads; kept here because WKDownload's delegate is weak
    let downloadManager: DownloadManager

    /// Shared coordinator owning open in-app sign-in and OAuth popup windows
    let popupCoordinator: PopupCoordinator

    /// Turns on Gemini's temporary chat for new chats when the setting is enabled
    private var temporaryChatController: TemporaryChatController!

    /// Background timeout task; navigates back to homepage on timeout
    private var backgroundTimeoutTask: Task<Void, Never>?

    /// Task that polls for input field readiness via JavaScript
    private var inputReadyTask: Task<Void, Never>?

    /// Fallback task that loads the homepage when the new-chat shortcut had no effect
    private var newChatFallbackTask: Task<Void, Never>?

    /// Canonical home URL for the user's last selected Google account (`/u/<N>/app` or `/app`).
    private var defaultHomeURL: URL {
        AccountRegistry.shared.defaultHomeURL
    }

    /// Check if currently on the Gemini homepage (`/app` or `/u/<N>/app`)
    private var isOnHomePage: Bool {
        guard let url = webView.url,
              let route = GeminiURLRoute.parse(url) else {
            return false
        }
        if case .newChat = route {
            return true
        }
        return false
    }

    // MARK: - Initialization

    init(
        popupCoordinator: PopupCoordinator = PopupCoordinator(),
        downloadManager: DownloadManager = DownloadManager()
    ) {
        self.popupCoordinator = popupCoordinator
        self.downloadManager = downloadManager

        webView = GeminiWebViewFactory.makeWebView(
            profile: .interactiveClassicWeb(),
            userAgent: settings.userAgent,
            surfaceBackgroundColor: AppDelegate.geminiSurfaceNSColor
        )

        super.init()

        // Register message handlers (must be after super.init() so self is available)
        let weakHandler = WeakScriptMessageHandler(self)
        webView.configuration.userContentController.add(weakHandler, name: "imeEnterFix")
        #if DEBUG
        webView.configuration.userContentController.add(weakHandler, name: "consoleLog")
        #endif
        webView.configuration.userContentController.add(weakHandler, name: "temporaryChatIntent")
        webView.configuration.userContentController.add(weakHandler, name: "themeColor")

        webView.navigationDelegate = self
        webView.uiDelegate = self

        temporaryChatController = TemporaryChatController(webView: webView) { [weak self] in
            self?.settings.defaultTemporaryChat ?? false
        }

        // Observe shared DownloadManager notices without clobbering `onNotice`
        downloadManager.$latestNotice
            .sink { [weak self] notice in
                if self?.downloadNotice?.id != notice?.id {
                    self?.downloadNotice = notice
                }
            }
            .store(in: &cancellables)

        // Apply User-Agent edits from Settings; they take effect on the next load (Cmd+R)
        settings.$userAgent
            .dropFirst()
            .sink { [weak self] userAgent in
                self?.webView.customUserAgent = userAgent
            }
            .store(in: &cancellables)

        webView.publisher(for: \.url)
            .removeDuplicates { $0?.path == $1?.path }
            .sink { [weak self] url in
                guard let url, case .newChat = GeminiURLRoute.parse(url) else { return }
                self?.temporaryChatController.ensure(reason: "url")
            }
            .store(in: &cancellables)

        settings.$defaultTemporaryChat
            .dropFirst()
            // @Published emits from willSet; hop so the property is stored
            // before isEnabled reads it.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                guard enabled,
                      let self,
                      let url = self.webView.url,
                      case .newChat = GeminiURLRoute.parse(url) else {
                    return
                }
                self.temporaryChatController.ensure(reason: "setting")
            }
            .store(in: &cancellables)

        if !settings.isNativeUIActive {
            activateIfNeeded()
        }

        // Observe app activation / deactivation events
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidResignActive),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )

        // Listen for browsing data cleared notification to reload the page
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleBrowsingDataCleared),
            name: .browsingDataCleared,
            object: nil
        )

        // Listen for the global new-chat hotkey
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleNewChatRequested),
            name: .newChatRequested,
            object: nil
        )

        // Focus the Classic Web input when the main window is shown or becomes key
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMainWindowDidShow(_:)),
            name: .mainWindowDidShow,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: nil
        )
    }

    isolated deinit {
        backgroundTimeoutTask?.cancel()
        inputReadyTask?.cancel()
        newChatFallbackTask?.cancel()
        temporaryChatController.cancel()
        popupCoordinator.closeAll()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "imeEnterFix")
        #if DEBUG
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "consoleLog")
        #endif
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "temporaryChatIntent")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "themeColor")
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Public Methods

    /// Boots the Classic WebView on first use so Native Mode launches without spinning up an unused page.
    func activateIfNeeded() {
        guard !hasActivated else { return }
        hasActivated = true
        webView.load(URLRequest(url: defaultHomeURL))
    }

    /// Marks the Classic WebView active and loads `url`.
    func loadURL(_ url: URL) {
        hasActivated = true
        webView.load(URLRequest(url: url))
    }

    /// Dismisses the active download notice across both the view model and shared `DownloadManager`.
    func dismissDownloadNotice() {
        downloadManager.latestNotice = nil
        downloadNotice = nil
    }

    /// Focus the input field in the page (contenteditable area or textarea)
    func focusInput() {
        guard !settings.isNativeUIActive, hasActivated else { return }
        if let window = webView.window,
           window.isKeyWindow,
           window.attachedSheet == nil,
           NSApp.modalWindow == nil,
           window.firstResponder !== webView {
            window.makeFirstResponder(webView)
        }
        let js = """
        (function() {
            // Prefer contenteditable input area (used by Gemini)
            var el = document.querySelector('[contenteditable="true"]');
            if (!el) {
                el = document.querySelector('textarea');
            }
            if (el) {
                el.focus();
            }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    /// When app becomes active, cancel the timer and focus the input field in Classic Web Mode
    @objc private func appDidBecomeActive() {
        backgroundTimeoutTask?.cancel()
        backgroundTimeoutTask = nil
        guard !settings.isNativeUIActive else { return }

        // Delay briefly to ensure the window and WebView are fully ready before focusing
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.settings.isNativeUIActive, self.webView.window?.isKeyWindow == true else { return }
            self.focusInput()
        }
    }

    @objc private func handleMainWindowDidShow(_ notification: Notification) {
        guard !settings.isNativeUIActive else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.settings.isNativeUIActive, self.webView.window?.isKeyWindow == true else { return }
            self.focusInput()
        }
    }

    @objc private func handleWindowDidBecomeKey(_ notification: Notification) {
        guard !settings.isNativeUIActive,
              let window = notification.object as? NSWindow,
              window === webView.window else {
            return
        }
        focusInput()
    }

    /// Reload the homepage after browsing data has been cleared (only if Classic Web Mode is active)
    @objc private func handleBrowsingDataCleared() {
        popupCoordinator.closeAll()
        guard !settings.isNativeUIActive else {
            if hasActivated {
                webView.stopLoading()
                hasActivated = false
                isPageReady = false
                isLoading = false
            }
            return
        }
        loadURL(Constants.geminiURL)
    }

    /// Handle the global new-chat hotkey: send Cmd+Shift+O to the page, and fall back to
    /// loading /app when the shortcut has no effect (custom non-Mac User-Agent, or a
    /// Google-side shortcut change)
    @objc private func handleNewChatRequested(_ notification: Notification) {
        guard !settings.isNativeUIActive else { return }
        let tempOverride = notification.userInfo?["temporary"] as? Bool
        // No page yet: load Gemini and stop
        guard let url = webView.url else {
            loadURL(defaultHomeURL)
            return
        }

        // Compare paths only, never full URLs, because query strings change
        let pathBefore = url.path

        if let window = webView.window {
            window.makeFirstResponder(webView)
            GeminiWebKitDelegateHelpers.sendSyntheticKeyCombo(
                virtualKey: 0x1F,
                flags: [.maskCommand, .maskShift],
                to: window
            )
        }
        // Without a window the shortcut cannot be sent; go straight to the fallback check

        newChatFallbackTask?.cancel()
        newChatFallbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            // The user is already on a fresh chat; the shortcut legitimately changes nothing
            if let currentURL = self.webView.url,
               case .newChat = GeminiURLRoute.parse(currentURL) {
                return
            }
            // The URL path is unchanged, so the shortcut had no effect
            if self.webView.url?.path == pathBefore {
                self.loadURL(self.defaultHomeURL)
            }
        }

        if let tempOverride {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                try? await self?.temporaryChatController.setTemporaryChat(tempOverride, reason: "hotkey")
            }
        } else {
            temporaryChatController.ensure(reason: "hotkey")
        }
    }

    /// Start the timeout when the app enters background (not started when set to "never" or in Native Mode)
    @objc private func appDidResignActive() {
        backgroundTimeoutTask?.cancel()
        backgroundTimeoutTask = nil

        guard !settings.isNativeUIActive else { return }

        // Do not start the timeout when "never" is selected
        guard let interval = settings.backgroundTimeout.seconds else { return }

        backgroundTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled, let self, !self.settings.isNativeUIActive, !self.isOnHomePage else { return }
            self.loadURL(self.defaultHomeURL)
        }
    }

    /// Reload the current page and clear error state; fall back to homepage if no current URL
    func retry() {
        errorMessage = nil
        if webView.url != nil {
            hasActivated = true
            webView.reload()
        } else {
            loadURL(defaultHomeURL)
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(DownloadManager.downloadPolicy(for: navigationAction))
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(DownloadManager.downloadPolicy(
            for: navigationResponse.response,
            canShowMIMEType: navigationResponse.canShowMIMEType,
            isForMainFrame: navigationResponse.isForMainFrame
        ))
    }

    func webView(_ webView: WKWebView,
                 navigationAction: WKNavigationAction,
                 didBecome download: WKDownload) {
        downloadManager.begin(download)
    }

    func webView(_ webView: WKWebView,
                 navigationResponse: WKNavigationResponse,
                 didBecome download: WKDownload) {
        downloadManager.begin(download)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        errorMessage = nil
        startInputReadyPolling()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        // Ensure page is marked ready when navigation fully completes
        if !isPageReady {
            isPageReady = true
            if !settings.isNativeUIActive, webView.window?.isKeyWindow == true {
                focusInput()
            }
        }
        stopInputReadyPolling()
        if let url = webView.url, let route = GeminiURLRoute.parse(url) {
            if !settings.isNativeUIActive, let authUser = route.authUser {
                AccountRegistry.shared.selectAuthUserIndex(authUser)
            }
            if case .newChat = route {
                temporaryChatController.ensure(reason: "load")
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        // Ignore cancellation errors, which are normal navigation cancellations
        if !GeminiWebKitDelegateHelpers.isIgnoredNavigationError(error) {
            print("Navigation failed: \(error.localizedDescription)")
            errorMessage = String(localized: "Failed to load. Please check your network connection.")
        }
        isLoading = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !GeminiWebKitDelegateHelpers.isIgnoredNavigationError(error) {
            print("Provisional navigation failed: \(error.localizedDescription)")
            errorMessage = String(localized: "Unable to connect to Gemini. Please check your network connection.")
        }
        isLoading = false
    }

    // MARK: - Input Ready Polling

    /// Start polling for input field availability every 200ms, up to 30s
    private func startInputReadyPolling() {
        stopInputReadyPolling()
        isPageReady = false

        let js = """
        (function() {
            var el = document.querySelector('[contenteditable="true"]');
            if (!el) el = document.querySelector('textarea');
            return el !== null;
        })();
        """

        inputReadyTask = Task { [weak self] in
            // Timeout after 30 seconds, fall back to didFinish
            let deadline = ContinuousClock.now + .seconds(30)
            while ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { return }

                if let ready = try? await self.webView.evaluateJavaScript(js) as? Bool, ready {
                    if !self.isPageReady {
                        self.isPageReady = true
                        if !self.settings.isNativeUIActive, self.webView.window?.isKeyWindow == true {
                            self.focusInput()
                        }
                    }
                    return
                }
            }
        }
    }

    /// Stop the input ready polling task
    private func stopInputReadyPolling() {
        inputReadyTask?.cancel()
        inputReadyTask = nil
    }

    // MARK: - WKUIDelegate

    /// Route a new-window request through `PopupCoordinator`.
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        popupCoordinator.handleCreateWebView(
            configuration: configuration,
            navigationAction: navigationAction,
            windowFeatures: windowFeatures,
            parentWindow: self.webView.window,
            openInMain: { [weak self] url in
                self?.loadURL(url)
            }
        )
    }

    /// Show the system open panel for `<input type=file>` elements, which Apple disables
    /// unless the UI delegate implements this method
    func webView(_ webView: WKWebView,
                 runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        GeminiWebKitDelegateHelpers.presentOpenPanel(
            parameters: parameters,
            for: webView,
            allowModalFallback: true,
            completionHandler: completionHandler
        )
    }

    /// Grant microphone capture only to gemini.google.com over https; deny everything else.
    /// Granting avoids WebKit's extra per-session prompt on top of the one-time macOS prompt.
    func webView(_ webView: WKWebView,
                 requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(GeminiWebKitDelegateHelpers.evaluateMediaCapturePermission(origin: origin, type: type))
    }

    // MARK: - WKScriptMessageHandler (IME Enter Fix & Theme Sync)

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        switch message.name {
        #if DEBUG
        case "consoleLog":
            if let msg = message.body as? String {
                print("[JS] \(msg)")
            }
        #endif
        case "imeEnterFix":
            #if DEBUG
            print("[IME Debug] Native received imeEnterFix message: \(message.body)")
            #endif
            // Delay to allow WKWebView to clear its internal stale composing state
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                #if DEBUG
                print("[IME Debug] Native sending synthetic Enter key after 150ms delay")
                #endif
                guard let window = self?.webView.window else { return }
                GeminiWebKitDelegateHelpers.sendSyntheticKeyCombo(virtualKey: 0x24, to: window)
            }
        case "temporaryChatIntent":
            temporaryChatController.ensure(reason: "page")
        case "themeColor":
            if let cssColor = message.body as? String,
               let parsedColor = GeminiWebKitDelegateHelpers.parseCSSRGB(cssColor) {
                syncedWindowNSColor = parsedColor
                pageBackgroundColor = Color(nsColor: parsedColor)
                webView.underPageBackgroundColor = parsedColor
                if !SettingsManager.shared.isNativeUIActive {
                    webView.window?.backgroundColor = parsedColor
                }
            }
        default:
            break
        }
    }
}
