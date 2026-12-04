import AppKit
import Combine
import SwiftUI
import WebKit

// MARK: - HiddenSessionWebViewHost

/// Keeps Quick Mode's current hidden engine (if any) mounted in the Quick panel. A new engine gets a
/// new view identity, because `HiddenSessionWebViewHost` never swaps the web view it was built with.
private struct QuickHiddenEngineHost: View {
    @ObservedObject var coordinator: AppCoordinator

    var body: some View {
        if let engine = coordinator.activeQuickEngine {
            HiddenSessionWebViewHost(webView: engine.webView)
                .id(ObjectIdentifier(engine))
        }
    }
}

/// Mounts a `GeminiSessionEngine`'s `WKWebView` with desktop viewport geometry (`1280×800`) inside a
/// `1×1` non-expanding SwiftUI anchor so Gemini Web always renders desktop controls (`isDesktop = true`,
/// `<gem-popover>` menus instead of mobile bottom sheets) without affecting narrow `360×400` window sizing.
struct HiddenSessionWebViewHost: View {

    static let desktopViewportSize = CGSize(width: 1280, height: 800)

    let webView: WKWebView

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .overlay(alignment: .topLeading) {
                Representable(webView: webView)
                    .frame(
                        width: Self.desktopViewportSize.width,
                        height: Self.desktopViewportSize.height
                    )
            }
            .opacity(0.001)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private struct Representable: NSViewRepresentable {
        let webView: WKWebView

        func makeNSView(context: Context) -> WKWebView {
            webView
        }

        func updateNSView(_ nsView: WKWebView, context: Context) {}
    }
}

// MARK: - NativeEmptyConversationView

/// Calm monochrome empty-state view shown in Main Window when starting a fresh conversation.
struct NativeEmptyConversationView: View {

    let isTemporaryChat: Bool

    var body: some View {
        VStack(spacing: 14) {
            Group {
                if isTemporaryChat {
                    TemporaryChatGhostShape()
                        .fill(LiquidGlassColors.tempActiveAccent, style: FillStyle(eoFill: true))
                        .frame(width: 24, height: 24)
                } else {
                    MonochromeSparkShape()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.primary.opacity(0.86),
                                    Color.primary.opacity(0.42)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 24, height: 24)
                }
            }
            .glassOrb(
                size: 52,
                tint: isTemporaryChat ? LiquidGlassColors.tempActiveTint : nil,
                interactive: false
            )
            .accessibilityHidden(true)

            VStack(spacing: 5) {
                Text(isTemporaryChat ? LocalizedStringKey("Temporary Chat") : LocalizedStringKey("How can I help?"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.90))

                Text(
                    isTemporaryChat
                        ? LocalizedStringKey("Chats here aren't saved to local cache or Gemini history.")
                        : LocalizedStringKey("Ask anything with 120Hz native Liquid Glass.")
                )
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - AppCoordinator

/// Single `@MainActor` composition root wiring `ClassicWebViewModel`, `MainWorkspaceStore`,
/// `InterfaceModeHandoffCoordinator`, lazy `QuickWorkspaceController` (`⌥Space` / `⌥⇧Space`),
/// and `HotKeyManager` callbacks.
@MainActor
final class AppCoordinator: ObservableObject {

    // MARK: - Owned Subsystems

    let accountRegistry: AccountRegistry
    let popupCoordinator: PopupCoordinator
    let downloadManager: DownloadManager
    let classicWebViewModel: ClassicWebViewModel
    let mainSessionEngine: GeminiSessionEngine
    let workspaceStore: MainWorkspaceStore
    let handoffCoordinator: InterfaceModeHandoffCoordinator
    let quickWorkspaceController: QuickWorkspaceController
    private(set) var quickPanelController: QuickPanelController!

    /// Published lazily when Quick Mode allocates its isolated `GeminiSessionEngine` on first summon.
    @Published private(set) var activeQuickEngine: GeminiSessionEngine?
    /// Published lazily while `Btw` holds an isolated temporary-chat `GeminiSessionEngine`.
    @Published private(set) var activeBtwEngine: GeminiSessionEngine?

    /// Monotonically incremented token focusing Main Window's native `ComposerTextView`.
    @Published var mainComposerFocusTrigger: Int = 0

    private var hasBootstrappedMainNativeEngine: Bool = false
    private var cancellables: Set<AnyCancellable> = []

    @MainActor
    private final class WeakCoordinatorBox {
        weak var coordinator: AppCoordinator?
    }

    // MARK: - Initialization

    init(
        settings: SettingsManager = .shared,
        accountRegistry: AccountRegistry = .shared,
        popupCoordinator: PopupCoordinator = PopupCoordinator(),
        downloadManager: DownloadManager = DownloadManager()
    ) {
        self.accountRegistry = accountRegistry
        self.popupCoordinator = popupCoordinator
        self.downloadManager = downloadManager

        let classicVM = ClassicWebViewModel(
            popupCoordinator: popupCoordinator,
            downloadManager: downloadManager
        )
        #if DEBUG
        let sharedCache = ScreenshotDemo.isEnabled ? ScreenshotDemo.makeCache() : SWRConversationCache()
        #else
        let sharedCache = SWRConversationCache()
        #endif
        let weakBox = WeakCoordinatorBox()

        let mainEngine = Self.makeSessionEngine(
            popupCoordinator: popupCoordinator,
            downloadManager: downloadManager,
            accountRegistry: accountRegistry,
            userAgent: settings.userAgent,
            defaultTemporaryChat: { SettingsManager.shared.defaultTemporaryChat }
        )

        #if DEBUG
        let mainTransport: any ChatTransport = ScreenshotDemo.isEnabled ? DemoChatTransport() : mainEngine
        #else
        let mainTransport: any ChatTransport = mainEngine
        #endif

        let workspace = MainWorkspaceStore(
            transport: mainTransport,
            cache: sharedCache,
            btwTransportFactory: {
                let btwEngine = weakBox.coordinator?.makeSessionEngine(
                    defaultTemporaryChat: { true }
                ) ?? Self.makeSessionEngine(
                    popupCoordinator: popupCoordinator,
                    downloadManager: downloadManager,
                    accountRegistry: accountRegistry,
                    userAgent: SettingsManager.shared.userAgent,
                    defaultTemporaryChat: { true }
                )
                weakBox.coordinator?.activeBtwEngine = btwEngine
                return btwEngine
            },
            onTearDownBtwTransport: { transport in
                if let engine = transport as? GeminiSessionEngine,
                   weakBox.coordinator?.activeBtwEngine === engine {
                    weakBox.coordinator?.activeBtwEngine = nil
                }
            },
            backgroundTimeoutSeconds: { SettingsManager.shared.backgroundTimeout.seconds },
            defaultTemporaryChat: { SettingsManager.shared.defaultTemporaryChat }
        )

        let handoff = InterfaceModeHandoffCoordinator(
            workspace: workspace,
            currentWebURL: { [weak classicVM] in
                classicVM?.webView.url
            },
            loadWebURL: { [weak classicVM] url in
                classicVM?.loadURL(url)
            },
            reloadWebView: { [weak classicVM] in
                guard let classicVM else { return }
                if classicVM.webView.url != nil {
                    classicVM.webView.reload()
                } else {
                    classicVM.activateIfNeeded()
                }
            }
        )

        self.classicWebViewModel = classicVM
        self.mainSessionEngine = mainEngine
        self.workspaceStore = workspace
        self.handoffCoordinator = handoff

        let quickController = QuickWorkspaceController(
            transportFactory: {
                #if DEBUG
                if ScreenshotDemo.isEnabled {
                    return DemoChatTransport()
                }
                #endif
                let quickEngine = weakBox.coordinator?.makeSessionEngine(
                    defaultTemporaryChat: { SettingsManager.shared.quickModeTemporaryChat }
                ) ?? Self.makeSessionEngine(
                    popupCoordinator: popupCoordinator,
                    downloadManager: downloadManager,
                    accountRegistry: accountRegistry,
                    userAgent: SettingsManager.shared.userAgent,
                    defaultTemporaryChat: { SettingsManager.shared.quickModeTemporaryChat }
                )
                weakBox.coordinator?.activeQuickEngine = quickEngine
                return quickEngine
            },
            onReleaseTransport: { transport in
                if let engine = transport as? GeminiSessionEngine,
                   weakBox.coordinator?.activeQuickEngine === engine {
                    weakBox.coordinator?.activeQuickEngine = nil
                }
            },
            cache: sharedCache,
            activeAuthUserProvider: { [weak workspace, weak accountRegistry] in
                workspace?.activeAuthUserIndex ?? accountRegistry?.lastActiveAuthUserIndex
            }
        )
        self.quickWorkspaceController = quickController
        weakBox.coordinator = self

        accountRegistry.onActiveAccountIndexChanged = { [weak quickController] _ in
            quickController?.handleActiveAccountSwitched()
        }

        self.quickPanelController = QuickPanelController(controller: quickController) { [weak self] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(self.makeQuickPanelContent())
        }

        // Restore cached active account & recent chats in 0ms on cold launch; when Native Mode is active,
        // `bootstrapMainNativeEngineIfNeeded()` runs `loadInitialState` immediately after and triggers
        // revalidation once home auth completes so we don't start and cancel a duplicate navigation.
        if let restoredActive = accountRegistry.preferredActiveAccount {
            _ = workspace.restoreOnColdStart(
                for: restoredActive,
                availableAccounts: accountRegistry.accounts,
                scheduleRevalidation: !settings.isNativeUIActive
            )
        }

        bindSettingsAndHotKeys(settings: settings)

        if settings.isNativeUIActive {
            bootstrapMainNativeEngineIfNeeded()
        }

        #if DEBUG
        ScreenshotDemo.stage(workspace: workspace, quick: quickController)
        #endif
    }

    // MARK: - Session Engine Factory

    /// Builds a `GeminiSessionEngine` wired to the coordinator's shared `PopupCoordinator`,
    /// `DownloadManager`, `AccountRegistry`, and active `userAgent`.
    func makeSessionEngine(
        defaultTemporaryChat: @escaping () -> Bool
    ) -> GeminiSessionEngine {
        Self.makeSessionEngine(
            popupCoordinator: popupCoordinator,
            downloadManager: downloadManager,
            accountRegistry: accountRegistry,
            userAgent: SettingsManager.shared.userAgent,
            defaultTemporaryChat: defaultTemporaryChat
        )
    }

    private static func makeSessionEngine(
        popupCoordinator: PopupCoordinator,
        downloadManager: DownloadManager,
        accountRegistry: AccountRegistry,
        userAgent: String,
        defaultTemporaryChat: @escaping () -> Bool
    ) -> GeminiSessionEngine {
        GeminiSessionEngine(
            websiteDataStore: .default(),
            popupCoordinator: popupCoordinator,
            downloadManager: downloadManager,
            userAgent: userAgent,
            surfaceBackgroundColor: AppDelegate.geminiSurfaceNSColor,
            defaultTemporaryChat: defaultTemporaryChat,
            accountRegistry: accountRegistry
        )
    }

    // MARK: - Public Actions

    func bootstrapMainNativeEngineIfNeeded() {
        guard !hasBootstrappedMainNativeEngine else { return }
        hasBootstrappedMainNativeEngine = true
        let initialAuthUser = accountRegistry.lastActiveAuthUserIndex
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.workspaceStore.loadInitialState(authUser: initialAuthUser)
        }
    }

    func focusMainComposer() {
        mainComposerFocusTrigger &+= 1
    }

    // MARK: - v2.2 Keyboard Shortcut & Selection Commands

    func toggleSearchChats() {
        guard SettingsManager.shared.isNativeUIActive, workspaceStore.authState != .signedOut else {
            return
        }
        let wasPresented = workspaceStore.isSearchModalPresented
        workspaceStore.toggleSearchModal()
        if wasPresented {
            focusMainComposer()
        }
    }

    func quoteCurrentSelectionIntoComposer() {
        guard SettingsManager.shared.isNativeUIActive, workspaceStore.authState != .signedOut else {
            return
        }
        guard let selectedText = ResponseSelectionPillController.captureSelectedTextNonDestructively(),
              !selectedText.isEmpty else {
            return
        }
        if quickWorkspaceController.isVisible, let quickSession = quickWorkspaceController.activeSessionIfLoaded {
            let trimmed = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTurnId = quickSession.turns.last(where: {
                !trimmed.isEmpty && $0.assistantMarkdown.localizedStandardContains(trimmed)
            })?.id
            _ = quickSession.draft.addQuote(
                QuotedPassage(
                    quotedText: selectedText,
                    conversationId: quickSession.conversationId,
                    turnId: resolvedTurnId
                )
            )
            return
        }
        workspaceStore.stageQuotedText(selectedText)
        focusMainComposer()
    }

    func triggerBtwFromShortcut() {
        guard SettingsManager.shared.isNativeUIActive, workspaceStore.authState != .signedOut else {
            return
        }
        let selectedText = ResponseSelectionPillController.captureSelectedTextNonDestructively()
        if let selectedText, !selectedText.isEmpty {
            workspaceStore.openBtwPanel(withQuotedText: selectedText)
        } else if workspaceStore.btwStore.isPresented {
            workspaceStore.btwStore.close()
            focusMainComposer()
        } else {
            workspaceStore.openBtwPanel(withQuotedText: nil)
        }
    }

    func handleSignInFromMain() {
        mainSessionEngine.openSignInPopup()
    }

    func handleAddAccountFromMain() {
        mainSessionEngine.openAddAccountPopup()
    }

    func handleVerifyChallengeFromMain(_ banner: ChallengeBannerState) {
        mainSessionEngine.openChallengePopup(url: banner.challengeURL)
    }

    func saveInlineImage(_ attachment: ImageAttachment) {
        downloadManager.saveImageAttachment(attachment)
    }

    func openArtifactInMainWebMode(conversationId: String?) {
        WindowVisibility.shared.show()
        handoffCoordinator.switchToWebMode(overrideConversationId: conversationId)
    }

    func openQuickArtifactInMainWindow(_ artifact: ArtifactCardInfo) {
        SettingsManager.shared.enableNativeUI = true
        SettingsManager.shared.interfaceMode = .native
        bootstrapMainNativeEngineIfNeeded()
        WindowVisibility.shared.show()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let quickSession = self.quickWorkspaceController.session
            await self.quickWorkspaceController.closeQuickWindow()
            await self.workspaceStore.openQuickModeArtifact(from: quickSession, artifact: artifact)
        }
    }

    // MARK: - Private Wiring

    private func bindSettingsAndHotKeys(settings: SettingsManager) {
        HotKeyManager.shared.onQuickNewHotKey = { [weak self] temporary in
            self?.quickWorkspaceController.triggerNewQuickChat(temporaryOverride: temporary)
        }
        HotKeyManager.shared.onQuickRecentHotKey = { [weak self] in
            self?.quickWorkspaceController.triggerRecentQuickChat()
        }

        settings.$userAgent
            .dropFirst()
            .sink { [weak self] ua in
                self?.mainSessionEngine.updateUserAgent(ua)
                self?.activeQuickEngine?.updateUserAgent(ua)
                self?.activeBtwEngine?.updateUserAgent(ua)
            }
            .store(in: &cancellables)

        settings.$enableNativeUI
            .combineLatest(settings.$interfaceMode)
            .sink { [weak self] enabled, mode in
                guard enabled, mode == .native else { return }
                self?.bootstrapMainNativeEngineIfNeeded()
            }
            .store(in: &cancellables)
    }

    private func closeQuickAndOpenMainWebMode(conversationId: String? = nil) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.quickWorkspaceController.closeQuickWindow()
            self.openArtifactInMainWebMode(conversationId: conversationId)
        }
    }

    @ViewBuilder
    private func makeQuickPanelContent() -> some View {
        ZStack {
            // This content is built once for the panel's lifetime, so the engine host must observe
            // the coordinator itself to follow Quick Mode's engine being released and recreated.
            QuickHiddenEngineHost(coordinator: self)

            QuickRootView(
                controller: quickWorkspaceController,
                presentation: quickPanelController.presentation,
                onClose: { [weak self] in
                    self?.quickPanelController.handleCloseButton()
                },
                onMinimize: { [weak self] in
                    self?.quickPanelController.handleMinimizeButton()
                },
                onZoom: { [weak self] in
                    self?.quickPanelController.handleZoomButton()
                },
                onSignIn: { [weak self] in
                    guard let self else { return }
                    _ = self.quickWorkspaceController.session
                    self.activeQuickEngine?.openSignInPopup()
                },
                onSwitchToWebMode: { [weak self] in
                    self?.closeQuickAndOpenMainWebMode()
                },
                onBarHeightChanged: { [weak self] height in
                    self?.quickPanelController.updateIntrinsicBarHeight(height)
                }
            ) { [weak self] isExpanded in
                // `activeSessionIfLoaded`, not `session`: re-rendering the hidden panel must not
                // recreate the page an idle release just dropped. Every summon creates the session
                // before showing the panel.
                if let coordinator = self,
                   let quickSession = coordinator.quickWorkspaceController.activeSessionIfLoaded {
                    ChatSurfaceView(
                        store: quickSession,
                        isExpanded: isExpanded,
                        topContentInset: LiquidGlassMetrics.topBarHeight,
                        isQuickMode: true,
                        onOpenArtifact: { [weak coordinator] artifact in
                            coordinator?.openQuickArtifactInMainWindow(artifact)
                        },
                        onOpenInWebMode: { [weak coordinator] convId in
                            coordinator?.closeQuickAndOpenMainWebMode(conversationId: convId)
                        },
                        onSaveInlineImage: { [weak coordinator] attachment in
                            coordinator?.saveInlineImage(attachment)
                        },
                        topBar: { [weak coordinator] in
                            QuickMiniTopBarView(
                                onClose: { [weak coordinator] in coordinator?.quickPanelController.handleCloseButton() },
                                onMinimize: { [weak coordinator] in coordinator?.quickPanelController.handleMinimizeButton() },
                                onZoom: { [weak coordinator] in coordinator?.quickPanelController.handleZoomButton() },
                                onNewQuickChat: { [weak coordinator] in coordinator?.quickPanelController.handleNewQuickChatButton() }
                            )
                        },
                        emptyState: {
                            EmptyView()
                        },
                        composer: { [weak coordinator] in
                            if let coordinator {
                                AdaptiveComposerView(
                                    store: quickSession,
                                    quickModeTempBinding: coordinator.quickWorkspaceController.temporaryChatBinding,
                                    focusTrigger: coordinator.quickWorkspaceController.focusTrigger,
                                    onOpenFolderInWebMode: { [weak coordinator] in
                                        coordinator?.closeQuickAndOpenMainWebMode()
                                    },
                                    onEscapeUnhandled: { [weak coordinator] in
                                        _ = coordinator?.quickWorkspaceController.handleEscapeKey()
                                    }
                                )
                            }
                        }
                    )
                }
            }
        }
    }
}
