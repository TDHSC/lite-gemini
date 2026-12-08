#if LG_HEADLESS_CLI
import Foundation

// MARK: - HeadlessStateProjector

/// Projects store state into the compact `state` object every response carries. Built from the
/// stores only (never the DOM), so a stray flip like the 2026-12-07 temporary-chat bug shows up on
/// the very next command.
@MainActor
struct HeadlessStateProjector {

    /// Phase 3 wires `ChatActionAvailability` in here: set this to a closure that serializes the
    /// availability the views would compute. Until then `state.ui` is JSON `null`.
    static var chatActionAvailabilityHook: (@MainActor (HeadlessWorld) -> SmokeJSON)?

    let world: HeadlessWorld

    private static let previewLength = 80

    func project(full: Bool = false) -> SmokeJSON {
        let session = world.session
        let workspace = world.workspace

        var state: [String: SmokeJSON] = [
            "authState": .string(Self.authStateName(workspace.authState)),
            "authUser": workspace.activeAuthUserIndex.map { .int($0) } ?? .null,
            "conversationId": session.conversationId.map { .string($0) } ?? .null,
            "title": .string(SmokeJSON.redactString(session.title)),
            "isTemporaryChat": .bool(session.isTemporaryChat),
            "selectedModelId": session.selectedModelId.map { .string($0) } ?? .null,
            "streamingState": .string(Self.streamingStateName(session.streamingState)),
            "isSyncing": .bool(session.isSyncing),
            "isEditing": .bool(session.draft.isEditing),
            "lastErrorMessage": session.lastErrorMessage.map { .string(SmokeJSON.redactString($0)) } ?? .null,
            "challengeBanner": session.challengeBanner.map {
                .object([
                    "kind": .string($0.kind.rawValue),
                    "message": .string(SmokeJSON.redactString($0.message))
                ])
            } ?? .null,
            "transientStatusMessage": session.transientStatusMessage.map { .string(SmokeJSON.redactString($0)) } ?? .null,
            "turnCount": .int(session.turns.count),
            "turns": .array(session.turns.map(projectTurn)),
            "ui": Self.chatActionAvailabilityHook?(world) ?? .null
        ]

        if full {
            state["activeConversationId"] = workspace.activeConversationId.map { .string($0) } ?? .null
            state["coalescedFlushCount"] = .int(session.coalescedFlushCount)
            state["availableModels"] = .array(session.availableModels.map(projectModel))
            state["recent"] = .array(workspace.recentConversations.map(projectSummary))
            state["isRefreshingRecent"] = .bool(workspace.isRefreshingRecent)
            state["searchQuery"] = .string(SmokeJSON.redactString(workspace.searchQuery))
            state["isSearchingCloud"] = .bool(workspace.isSearchingCloud)
            state["searchResults"] = .array(workspace.searchResults.map(Self.projectSearchItem))
        }
        return .object(state)
    }

    // MARK: Pieces (shared with command results)

    func projectTurn(_ turn: ChatTurn) -> SmokeJSON {
        let markdown = turn.assistantMarkdown
        var imageCount = 0
        var artifactCount = 0
        for part in turn.assistantParts {
            switch part {
            case .inlineImage: imageCount += 1
            case .unsupportedArtifact: artifactCount += 1
            case .markdown: break
            }
        }
        var object: [String: SmokeJSON] = [
            "requestId": .string(turn.id),
            "responseId": turn.metadata.responseId.map { .string($0) } ?? .null,
            "modelId": turn.metadata.modelId.map { .string($0) } ?? .null,
            "promptChars": .int(turn.userPrompt.count),
            "markdownChars": .int(markdown.count),
            "thinkingChars": .int(turn.thinkingText?.count ?? 0),
            "artifactCount": .int(artifactCount),
            "imageCount": .int(imageCount),
            "citationCount": .int(turn.citations.count)
        ]
        if world.options.showText {
            object["textPreview"] = .string(SmokeJSON.redactString(String(markdown.prefix(Self.previewLength))))
        }
        return .object(object)
    }

    func projectSummary(_ summary: ConversationSummary) -> SmokeJSON {
        .object([
            "id": .string(summary.id),
            "title": .string(SmokeJSON.redactString(summary.title)),
            "updatedAt": .string(summary.updatedAt.formatted(.iso8601)),
            "isPinned": .bool(summary.isPinned)
        ])
    }

    func projectModel(_ model: ModelOption) -> SmokeJSON {
        .object([
            "id": .string(model.id),
            "displayName": .string(model.displayName),
            "subtitle": model.subtitle.map { .string($0) } ?? .null,
            "isThinkingCapable": .bool(model.isThinkingCapable)
        ])
    }

    static func projectSearchItem(_ item: ConversationSearchItem) -> SmokeJSON {
        .object([
            "conversationId": .string(item.conversationId),
            "title": .string(SmokeJSON.redactString(item.title)),
            "snippet": item.snippet.map { .string(SmokeJSON.redactString($0)) } ?? .null,
            "updatedAt": .string(item.updatedAt.formatted(.iso8601)),
            "isCloudMatch": .bool(item.isCloudMatch)
        ])
    }

    static func authStateName(_ state: AuthState) -> String {
        switch state {
        case .unknown: return "unknown"
        case .signedOut: return "signedOut"
        case .signedIn: return "signedIn"
        }
    }

    static func streamingStateName(_ state: StreamingState) -> String {
        switch state {
        case .idle: return "idle"
        case .awaitingFirstDelta: return "awaitingFirstDelta"
        case .streaming: return "streaming"
        }
    }
}
#endif
