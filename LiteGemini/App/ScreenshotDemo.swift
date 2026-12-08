#if DEBUG
import AppKit
import Foundation

// MARK: - ScreenshotDemo

/// Debug-only demo mode for README screenshots.
///
/// Launch a Debug build with `-LiteGeminiScreenshotDemo <scene>` (`main`, `quick` or `quick-answer`).
/// The main window and Quick Mode then talk to `DemoChatTransport` instead of the hidden Gemini page,
/// so screenshots show a fake account and a canned conversation, never a real Google session.
/// The conversation cache moves to a temporary directory so the real cache is never touched.
/// Use a separate bundle ID for the build (see `scripts/make_readme_screenshots.sh`) so settings and
/// WebKit data stay apart from an installed copy.
@MainActor
enum ScreenshotDemo {

    enum Scene: String {
        case main
        case quick
        case quickAnswer = "quick-answer"
    }

    static let scene: Scene? = {
        guard let raw = UserDefaults.standard.string(forKey: "LiteGeminiScreenshotDemo") else {
            return nil
        }
        return Scene(rawValue: raw)
    }()

    static var isEnabled: Bool { scene != nil }

    static func makeCache() -> SWRConversationCache {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiteGeminiScreenshotDemo-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        return SWRConversationCache(baseDirectory: directory)
    }

    /// Drives the window into the requested scene once the app has finished launching.
    static func stage(workspace: MainWorkspaceStore, quick: QuickWorkspaceController) {
        guard let scene else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            // Every scene shows the featured conversation in the main window, so Quick Mode's glass has
            // real content behind it.
            resizeMainWindow(to: NSSize(width: 1000, height: scene == .quick ? 880 : 700))
            await workspace.selectConversation(id: DemoChatTransport.featuredConversationId)
            switch scene {
            case .main:
                break
            case .quick:
                quick.triggerNewQuickChat(temporaryOverride: false)
                try? await Task.sleep(for: .milliseconds(400))
                quick.session.draft.text = "Rewrite this paragraph so it sounds less formal"
            case .quickAnswer:
                quick.triggerNewQuickChat(temporaryOverride: false)
                try? await Task.sleep(for: .milliseconds(400))
                quick.session.draft.text = "What's a good name for a cat who only sleeps on keyboards?"
                quick.expandForFirstSend()
                await quick.session.send()
            }
        }
    }

    private static func resizeMainWindow(to size: NSSize) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Lite Gemini" }) else {
            return
        }
        window.setContentSize(size)
        window.center()
    }
}

// MARK: - DemoChatTransport

/// Canned `ChatTransport` used by `ScreenshotDemo`. It never touches the network.
@MainActor
final class DemoChatTransport: ChatTransport {

    static let featuredConversationId = "c_demo_softmax"

    var onEvent: (@MainActor (ChatTransportEvent) -> Void)?

    private let account = AccountScope(
        email: "ada@example.com",
        displayName: "Ada",
        authUserIndex: 0
    )

    private let models = [
        ModelOption(id: "fast", displayName: "Fast", subtitle: "Answers quickly"),
        ModelOption(id: "thinking", displayName: "Thinking", subtitle: "Solves complex problems", isThinkingCapable: true),
        ModelOption(id: "pro", displayName: "Pro", subtitle: "Thinks longer for advanced math & code", isThinkingCapable: true),
    ]

    // In-memory side-effect state so the headless CLI's ledger and cleanup run offline end to end.
    private var deletedConversationIds: Set<String> = []
    private var demoShareLinks: [PublicShareLinkSummary] = []
    private var demoSideEffectCounter = 0

    func branchConversation(conversationId: String, requestId: String?, responseId: String?) async -> String? {
        demoSideEffectCounter += 1
        return "c_demo_branch_\(demoSideEffectCounter)"
    }

    func createPublicShareLink(
        conversationId: String,
        scope: ShareLinkScope,
        selectedDraftId: String?
    ) async throws -> ShareLinkResult {
        demoSideEffectCounter += 1
        let id = "demo-share-\(demoSideEffectCounter)"
        demoShareLinks.insert(PublicShareLinkSummary(externalUrlId: id, title: "Demo link", createdAt: Date()), at: 0)
        return ShareLinkResult(url: URL(string: "https://gemini.google.com/share/\(id)")!, externalUrlId: id)
    }

    func exportToCloudService(service: CloudExportService, title: String, markdownText: String) async throws -> URL {
        demoSideEffectCounter += 1
        return URL(string: "https://docs.google.com/document/d/demo-\(demoSideEffectCounter)/edit")!
    }

    func deleteConversation(id: String) async throws {
        deletedConversationIds.insert(id)
    }

    func deletePublicShareLink(externalUrlId: String) async throws {
        demoShareLinks.removeAll { $0.externalUrlId == externalUrlId }
    }

    func listPublicShareLinks(limit: Int) async throws -> [PublicShareLinkSummary] {
        Array(demoShareLinks.prefix(limit))
    }

    private var recent: [ConversationSummary] {
        let now = Date()
        return [
            ConversationSummary(id: Self.featuredConversationId, title: "Numerically stable softmax", updatedAt: now),
            ConversationSummary(id: "c_demo_2", title: "Weekend trip ideas near Kyoto", updatedAt: now.addingTimeInterval(-3_600)),
            ConversationSummary(id: "c_demo_3", title: "SwiftUI list performance tips", updatedAt: now.addingTimeInterval(-86_400)),
            ConversationSummary(id: "c_demo_4", title: "Explain the CAP theorem simply", updatedAt: now.addingTimeInterval(-172_800)),
        ].filter { !deletedConversationIds.contains($0.id) }
    }

    func loadHome(authUser: Int?, temporaryChat: Bool) async throws -> HomeLoadResult {
        HomeLoadResult(
            authState: .signedIn(active: account, available: [account]),
            recentConversations: recent,
            availableModels: models,
            selectedModelId: "thinking",
            isTemporaryChat: temporaryChat
        )
    }

    func switchAccount(authUserIndex: Int) async throws -> HomeLoadResult {
        try await loadHome(authUser: authUserIndex, temporaryChat: false)
    }

    func loadConversation(id: String, authUser: Int?) async throws -> ConversationSnapshot {
        ConversationSnapshot(
            accountScopeId: account.scopeId,
            conversationId: id,
            title: "Numerically stable softmax",
            modelId: "thinking",
            turns: [
                ChatTurn(
                    id: "t_demo_1",
                    userPrompt: "Why does softmax overflow? Show me a stable version in Swift.",
                    assistantParts: [.markdown(Self.softmaxAnswer)],
                    metadata: TurnResponseMetadata(responseId: "r_demo_1", modelId: "thinking", thinkingDurationSeconds: 6)
                ),
            ]
        )
    }

    func refreshRecentConversations() async throws -> [ConversationSummary] {
        recent
    }

    func sendPrompt(
        text: String,
        attachments: [StagedAttachment],
        modelId: String?,
        isTemporaryChat: Bool
    ) -> AsyncThrowingStream<StreamingDelta, Error> {
        Self.stream(Self.catNameAnswer)
    }

    func stopStreaming() async {}

    func editLastTurn(newText: String) -> AsyncThrowingStream<StreamingDelta, Error> {
        Self.stream(Self.catNameAnswer)
    }

    func regenerateLastTurn() -> AsyncThrowingStream<StreamingDelta, Error> {
        Self.stream(Self.catNameAnswer)
    }

    func selectModel(id: String) async throws {}

    func setTemporaryChat(_ enabled: Bool) async throws {}

    private static func stream(_ markdown: String) -> AsyncThrowingStream<StreamingDelta, Error> {
        AsyncThrowingStream { continuation in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                continuation.yield(StreamingDelta(
                    conversationId: "c_demo_quick",
                    responseId: "r_demo_quick",
                    isThinkingComplete: true,
                    markdownSnapshot: markdown,
                    isFinal: true
                ))
                continuation.finish()
            }
        }
    }

    // MARK: Canned replies

    private static let softmaxAnswer = #"""
    Softmax turns a vector of scores into probabilities:

    $$\sigma(\mathbf{z})_i = \frac{e^{z_i}}{\sum_{j=1}^{K} e^{z_j}}$$

    The problem is $e^{z_i}$. A `Double` overflows to `inf` once $z_i > 709$, and then you get `inf / inf = NaN`.

    **The fix:** subtracting the same constant $c$ from every score doesn't change the result. Pick $c = \max_j z_j$ and every exponent stays at or below zero.

    ```swift
    func softmax(_ z: [Double]) -> [Double] {
        guard let m = z.max() else { return [] }
        let exps = z.map { exp($0 - m) }
        let sum = exps.reduce(0, +)
        return exps.map { $0 / sum }
    }
    ```

    - The largest term becomes $e^0 = 1$, so the sum is never zero.
    - Results match the naive version whenever that one doesn't overflow.
    """#

    private static let catNameAnswer = #"""
    A few that fit a keyboard-loving cat:

    1. **Ctrl**, because they're always in control
    2. **Qwerty**, the obvious classic
    3. **Caps Lock**, for a loud one
    4. **Backspace**, who undoes all your work

    My pick is **Ctrl**. It's easy to call out, and "Ctrl, off the keyboard!" works every time.
    """#
}
#endif
