import Foundation

// MARK: - ChatActionSurface

/// Facts about the surface (window or panel) that hosts a chat and that change which actions it
/// offers, independent of the chat's own state.
nonisolated struct ChatActionSurface: Equatable, Sendable, Encodable {
    /// `true` for the Quick Mode panel, which never offers server-side turn actions or exports.
    var isQuickMode: Bool = false
    /// `true` when the main top bar is narrower than `LiquidGlassMetrics.compactTopBarBreakpoint`.
    var isCompactWidth: Bool = false
    /// Whether a speech controller and synthesis closure are wired into turn rows (always true in the app).
    var hasSpeechPlayback: Bool = true

    static let main = ChatActionSurface()
    static let quick = ChatActionSurface(isQuickMode: true)
}

// MARK: - TurnContentFlags

/// Content-derived facts about one turn that gate its footer actions. These come from the turn's
/// rendered assistant output, so callers that already hold a render plan pass it in directly and
/// non-UI callers use `TurnContentFlags(turn:)`.
nonisolated struct TurnContentFlags: Equatable, Sendable {
    /// Rendered Markdown (after Lmdx tags are stripped) is non-empty, so Copy and Listen make sense.
    var hasCopyableMarkdown: Bool = false
    /// Turn raw assistant Markdown is non-empty (`ChatTurn.assistantMarkdown`).
    var hasAssistantMarkdown: Bool = false
    var hasArtifacts: Bool = false
    var hasCitations: Bool = false
    /// Rendered Markdown contains a Python code block, which adds "Open in Google Colab".
    var hasPythonCode: Bool = false

    init(
        hasCopyableMarkdown: Bool = false,
        hasAssistantMarkdown: Bool = false,
        hasArtifacts: Bool = false,
        hasCitations: Bool = false,
        hasPythonCode: Bool = false
    ) {
        self.hasCopyableMarkdown = hasCopyableMarkdown
        self.hasAssistantMarkdown = hasAssistantMarkdown
        self.hasArtifacts = hasArtifacts
        self.hasCitations = hasCitations
        self.hasPythonCode = hasPythonCode
    }

    /// Derives the flags from the turn itself, parsing Lmdx exactly as `TurnRenderPlan` does:
    /// the clean Markdown is the concatenation of non-empty `.markdown` segments of every
    /// non-empty `.markdown` part.
    init(turn: ChatTurn) {
        var copyable: [String] = []
        for part in turn.assistantParts {
            guard case .markdown(let raw) = part, !raw.isEmpty else {
                continue
            }
            for segment in LmdxParser.parse(raw).segments {
                if case .markdown(let text) = segment, !text.isEmpty {
                    copyable.append(text)
                }
            }
        }
        let clean = copyable.joined(separator: "\n\n")
        self.init(
            hasCopyableMarkdown: !clean.isEmpty,
            hasAssistantMarkdown: !turn.assistantMarkdown.isEmpty,
            hasArtifacts: turn.hasArtifacts,
            hasCitations: !turn.citations.isEmpty,
            hasPythonCode: IncrementalMarkdownParser.containsPythonCode(in: clean)
        )
    }
}

// MARK: - TurnActionContext

/// Everything a single turn row needs to know about the chat to decide its footer actions,
/// except content flags. Built per row from store state.
nonisolated struct TurnActionContext: Equatable, Sendable {
    var turnId: String
    var isLatest: Bool
    /// This turn is the one currently streaming (`isLatest && (store.isStreaming || active turn id matches)`).
    var isTurnStreaming: Bool
    /// Store-level `canEditLastTurn` (not yet restricted to the latest turn).
    var canEditLastTurn: Bool
    /// Store-level `canRegenerateLastTurn` (not yet restricted to the latest turn).
    var canRegenerateLastTurn: Bool
    var isQuickMode: Bool
    var isTemporaryChat: Bool
    var hasConversationId: Bool
    var isBranchingThisTurn: Bool
    var isShareExportBusy: Bool
    var hasSpeechPlayback: Bool
}

// MARK: - TurnActionAvailability

/// Which actions one turn's footer offers. Keys are the property names (camelCase) and are stable
/// because the headless CLI serializes them under `state.ui.turns`.
nonisolated struct TurnActionAvailability: Equatable, Sendable, Encodable {
    var turnId: String
    var isLatest: Bool
    var isStreaming: Bool

    /// Branch, Share This Response and Share Entire Chat are wired for this turn: not Quick Mode,
    /// not a temporary chat, and the chat has a server conversation id. Independent of streaming
    /// and content (the footer separately hides everything while streaming).
    var serverTurnActions: Bool
    /// Raw `isLatest && store.canEditLastTurn`; footer rendering additionally needs `footerVisible`.
    var canEdit: Bool
    /// Raw `isLatest && store.canRegenerateLastTurn`; footer rendering additionally needs `footerVisible`.
    var canRegenerate: Bool

    /// The unified turn footer row is rendered at all.
    var footerVisible: Bool
    var copy: Bool
    /// Listen (neural TTS) button.
    var listen: Bool
    var regenerate: Bool
    var edit: Bool
    var branch: Bool
    /// Branch button shows its busy spinner.
    var branchBusy: Bool

    /// The per-turn Share & Export menu button is shown.
    var shareExportMenu: Bool
    /// The menu is shown but disabled while a share link or export is in flight.
    var shareExportMenuEnabled: Bool
    var shareThisTurn: Bool
    var shareEntireChat: Bool
    var exportMarkdown: Bool
    var exportPDF: Bool
    var exportGoogleDocs: Bool
    var draftGmail: Bool
    var openGoogleColab: Bool

    static func make(context c: TurnActionContext, content: TurnContentFlags) -> TurnActionAvailability {
        let serverTurnActions = !c.isQuickMode && !c.isTemporaryChat && c.hasConversationId
        let canEdit = c.isLatest && c.canEditLastTurn
        let canRegenerate = c.isLatest && c.canRegenerateLastTurn

        let footerVisible: Bool = {
            guard !c.isTurnStreaming else {
                return false
            }
            return content.hasAssistantMarkdown
                || content.hasArtifacts
                || content.hasCitations
                || (c.isLatest && (canEdit || canRegenerate))
                || serverTurnActions
        }()

        // Branch, share and export live behind the same gate minus the conversation id requirement:
        // the menu still appears for a saved chat without an id (export only, no share links).
        let allowsExtendedActions = footerVisible && !c.isQuickMode && !c.isTemporaryChat
        let showsMenu = allowsExtendedActions && (content.hasCopyableMarkdown || content.hasArtifacts)
        let copy = footerVisible && content.hasCopyableMarkdown

        return TurnActionAvailability(
            turnId: c.turnId,
            isLatest: c.isLatest,
            isStreaming: c.isTurnStreaming,
            serverTurnActions: serverTurnActions,
            canEdit: canEdit,
            canRegenerate: canRegenerate,
            footerVisible: footerVisible,
            copy: copy,
            listen: copy && c.hasSpeechPlayback,
            regenerate: footerVisible && canRegenerate,
            edit: footerVisible && canEdit,
            branch: allowsExtendedActions && serverTurnActions,
            branchBusy: c.isBranchingThisTurn,
            shareExportMenu: showsMenu,
            shareExportMenuEnabled: showsMenu && !c.isShareExportBusy,
            shareThisTurn: showsMenu && serverTurnActions,
            shareEntireChat: showsMenu && serverTurnActions,
            exportMarkdown: showsMenu,
            exportPDF: showsMenu,
            exportGoogleDocs: showsMenu,
            draftGmail: showsMenu,
            openGoogleColab: showsMenu && content.hasPythonCode
        )
    }
}

// MARK: - ComposerActionAvailability

/// Composer button states. Keys are stable (camelCase) for `state.ui.composer`.
nonisolated struct ComposerActionAvailability: Equatable, Sendable, Encodable {
    /// Submitting would send: not streaming and the draft has text or attachments.
    var send: Bool
    /// The primary button is the Stop button.
    var stop: Bool
    /// The primary (send/stop) button is enabled.
    var primaryEnabled: Bool
    /// Up-arrow / "edit last message" shortcut is honored.
    var editLastTurn: Bool
    /// The composer is currently editing a previous turn (primary button reads "Update Message").
    var isEditingTurn: Bool

    static func make(
        isStreaming: Bool,
        draftCanSubmit: Bool,
        isEditingDraft: Bool,
        canEditLastTurn: Bool
    ) -> ComposerActionAvailability {
        ComposerActionAvailability(
            send: !isStreaming && draftCanSubmit,
            stop: isStreaming,
            primaryEnabled: draftCanSubmit || isStreaming,
            editLastTurn: canEditLastTurn,
            isEditingTurn: isEditingDraft
        )
    }
}

// MARK: - ChatActionInputs

/// Explicit store-derived inputs for `ChatActionAvailability.make`. Plain values so tests and the
/// headless CLI can build them without a live store.
nonisolated struct ChatActionInputs: Equatable, Sendable {
    var conversationId: String?
    var isTemporaryChat: Bool
    var isStreaming: Bool
    var canEditLastTurn: Bool
    var canRegenerateLastTurn: Bool
    var isCreatingShareLink: Bool
    var isExportingDocument: Bool
    var branchingTurnId: String?
    /// `streamingState.activeTurnId`.
    var activeStreamingTurnId: String?
    var turnCount: Int
    /// Per-turn ids and content flags in display order. May be empty to ask for chat-level values
    /// only (cheap); when non-empty it must have `turnCount` entries.
    var turns: [TurnInput]
    var draftCanSubmit: Bool
    var isEditingDraft: Bool

    nonisolated struct TurnInput: Equatable, Sendable {
        var id: String
        var content: TurnContentFlags
    }

    init(
        conversationId: String? = nil,
        isTemporaryChat: Bool = false,
        isStreaming: Bool = false,
        canEditLastTurn: Bool = false,
        canRegenerateLastTurn: Bool = false,
        isCreatingShareLink: Bool = false,
        isExportingDocument: Bool = false,
        branchingTurnId: String? = nil,
        activeStreamingTurnId: String? = nil,
        turnCount: Int = 0,
        turns: [TurnInput] = [],
        draftCanSubmit: Bool = false,
        isEditingDraft: Bool = false
    ) {
        self.conversationId = conversationId
        self.isTemporaryChat = isTemporaryChat
        self.isStreaming = isStreaming
        self.canEditLastTurn = canEditLastTurn
        self.canRegenerateLastTurn = canRegenerateLastTurn
        self.isCreatingShareLink = isCreatingShareLink
        self.isExportingDocument = isExportingDocument
        self.branchingTurnId = branchingTurnId
        self.activeStreamingTurnId = activeStreamingTurnId
        self.turnCount = turnCount
        self.turns = turns
        self.draftCanSubmit = draftCanSubmit
        self.isEditingDraft = isEditingDraft
    }
}

// MARK: - ChatActionAvailability

/// Pure description of which chat actions a surface offers for a given chat state. The views read
/// these booleans instead of recomputing them, and the headless CLI serializes the value under
/// `state.ui`. JSON keys are the property names below (camelCase); renaming one is a CLI contract change.
nonisolated struct ChatActionAvailability: Equatable, Sendable, Encodable {
    var hasTurns: Bool
    var hasConversationId: Bool
    var isTemporaryChat: Bool
    var isQuickMode: Bool
    var isCompactWidth: Bool
    var isStreaming: Bool
    /// A share link or document export is in flight.
    var shareExportBusy: Bool

    /// Chat-level equivalent of `TurnActionAvailability.serverTurnActions`.
    var serverTurnActions: Bool
    /// Top-bar Share & Export button is shown (main window only).
    var topBarShareExport: Bool
    /// Top-bar button is shown and not disabled by an in-flight share or export.
    var topBarShareExportEnabled: Bool
    /// Top-bar menu offers "Copy Public Share Link".
    var topBarShareLink: Bool
    /// Temporary Chat toggle exists (top bar in the main window, model picker in Quick Mode).
    var temporaryToggle: Bool
    var temporaryToggleActive: Bool

    var composer: ComposerActionAvailability
    /// Per-turn footers in display order; empty when computed chat-level only.
    var turns: [TurnActionAvailability]

    static func make(inputs i: ChatActionInputs, surface: ChatActionSurface) -> ChatActionAvailability {
        let hasTurns = i.turnCount > 0
        let hasConversationId = i.conversationId != nil
        let busy = i.isCreatingShareLink || i.isExportingDocument
        let topBar = hasTurns && !i.isTemporaryChat && !surface.isCompactWidth && !surface.isQuickMode

        var turnAvailabilities: [TurnActionAvailability] = []
        turnAvailabilities.reserveCapacity(i.turns.count)
        for (index, turn) in i.turns.enumerated() {
            let isLatest = index == i.turns.count - 1
            let context = TurnActionContext(
                turnId: turn.id,
                isLatest: isLatest,
                isTurnStreaming: isLatest && (i.isStreaming || i.activeStreamingTurnId == turn.id),
                canEditLastTurn: i.canEditLastTurn,
                canRegenerateLastTurn: i.canRegenerateLastTurn,
                isQuickMode: surface.isQuickMode,
                isTemporaryChat: i.isTemporaryChat,
                hasConversationId: hasConversationId,
                isBranchingThisTurn: i.branchingTurnId == turn.id,
                isShareExportBusy: busy,
                hasSpeechPlayback: surface.hasSpeechPlayback
            )
            turnAvailabilities.append(.make(context: context, content: turn.content))
        }

        return ChatActionAvailability(
            hasTurns: hasTurns,
            hasConversationId: hasConversationId,
            isTemporaryChat: i.isTemporaryChat,
            isQuickMode: surface.isQuickMode,
            isCompactWidth: surface.isCompactWidth,
            isStreaming: i.isStreaming,
            shareExportBusy: busy,
            serverTurnActions: !surface.isQuickMode && !i.isTemporaryChat && hasConversationId,
            topBarShareExport: topBar,
            topBarShareExportEnabled: topBar && !busy,
            topBarShareLink: topBar && hasConversationId,
            temporaryToggle: true,
            temporaryToggleActive: i.isTemporaryChat,
            composer: .make(
                isStreaming: i.isStreaming,
                draftCanSubmit: i.draftCanSubmit,
                isEditingDraft: i.isEditingDraft,
                canEditLastTurn: i.canEditLastTurn
            ),
            turns: turnAvailabilities
        )
    }
}

// MARK: - ChatSessionStore Convenience

extension ChatSessionStore {

    /// Snapshot of the store facts that decide action availability.
    /// - Parameter includeTurns: when `false`, per-turn content is not parsed and `turns` stays
    ///   empty, which is what views that only need chat-level values (top bar) should use while streaming.
    func actionInputs(includeTurns: Bool = true) -> ChatActionInputs {
        ChatActionInputs(
            conversationId: conversationId,
            isTemporaryChat: isTemporaryChat,
            isStreaming: isStreaming,
            canEditLastTurn: canEditLastTurn,
            canRegenerateLastTurn: canRegenerateLastTurn,
            isCreatingShareLink: isCreatingShareLink,
            isExportingDocument: isExportingDocument,
            branchingTurnId: branchingTurnId,
            activeStreamingTurnId: streamingState.activeTurnId,
            turnCount: turns.count,
            turns: includeTurns
                ? turns.map { .init(id: $0.id, content: TurnContentFlags(turn: $0)) }
                : [],
            draftCanSubmit: draft.canSubmit,
            isEditingDraft: draft.isEditing
        )
    }

    /// Which actions the UI offers for the live chat on the given surface.
    func actionAvailability(
        surface: ChatActionSurface = .main,
        includeTurns: Bool = true
    ) -> ChatActionAvailability {
        .make(inputs: actionInputs(includeTurns: includeTurns), surface: surface)
    }
}
