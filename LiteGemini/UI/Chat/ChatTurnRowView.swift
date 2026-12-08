import AppKit
import SwiftUI

// MARK: - ChatTurnRowView

/// Renders a single user prompt + assistant response pair inside `ConversationTimelineView`.
///
/// User turns appear as borderless tonal bubbles (`20pt` continuous corners with `6pt`
/// bottom-trailing corner, capped at ~82% container width) with compact attachment summary chips
/// above the bubble. Assistant turns render directly on the canvas with `MonochromeSparkShape`,
/// inline `ThinkingDisclosureView`, memoized `MarkdownContentView`, `InlineImageGalleryView`,
/// `ArtifactFallbackCardView`, and a unified single-row Turn Footer combining actions and citations.
struct ChatTurnRowView: View {

    let turn: ChatTurn
    let containerWidth: CGFloat
    let isStreaming: Bool
    /// Store-derived facts that decide which footer actions this row offers
    /// (see `TurnActionAvailability`); built by `ConversationTimelineView`.
    let actionContext: TurnActionContext
    var onEdit: (() -> Void)? = nil
    var onRegenerate: (() -> Void)? = nil
    var onRegenerateVariant: ((RegenerateVariant, String?) -> Void)? = nil
    var isQuickMode: Bool = false
    var availableModels: [ModelOption] = []
    var selectedModelId: String? = nil
    var speechController: TurnSpeechController? = nil
    var onSynthesizeSpeechChunk: (@MainActor (String, String) async -> Data?)? = nil
    var onBranchFromTurn: (() -> Void)? = nil
    var onShareThisTurn: (() -> Void)? = nil
    var onShareEntireChat: (() -> Void)? = nil
    var onExportTurnMarkdown: (() -> Void)? = nil
    var onExportTurnPDF: (() -> Void)? = nil
    var onExportGoogleDocs: (() -> Void)? = nil
    var onDraftGmail: (() -> Void)? = nil
    var onOpenGoogleColab: (() -> Void)? = nil
    var onOpenArtifact: ((ArtifactCardInfo) -> Void)? = nil
    var onConfirmResearchPlan: ((ArtifactCardInfo) -> Void)? = nil
    var onEditResearchPlan: (() -> Void)? = nil
    var onOpenInWebMode: (() -> Void)? = nil
    var onSaveInlineImage: ((ImageAttachment) -> Void)? = nil
    var onSelectFollowUp: ((String) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var turnFooterGlassNamespace

    @State private var isHoveringRow = false
    @State private var copyFeedback = CopyFeedbackController()
    @State private var awaitingPulseOpacity: Double = 0.45

    private var userBubbleMaxWidth: CGFloat {
        max(200, containerWidth * 0.82)
    }

    private var trimmedUserPrompt: String {
        turn.userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasThinkingContent: Bool {
        if let thinking = turn.thinkingText,
           !thinking.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }

    private var isAwaitingFirstVisibleContent: Bool {
        isStreaming && turn.assistantParts.isEmpty && !hasThinkingContent
    }

    private var turnRenderPlan: TurnRenderPlan {
        TurnRenderPlanCache.shared.plan(for: turn)
    }

    /// Footer action decisions, computed by the shared pure rules instead of in this view.
    /// `hasPythonCode` is left to the menu button (it needs the clean Markdown only when the menu shows).
    private var actionAvailability: TurnActionAvailability {
        TurnActionAvailability.make(
            context: actionContext,
            content: TurnContentFlags(
                hasCopyableMarkdown: !turnRenderPlan.cleanMarkdown.isEmpty,
                hasAssistantMarkdown: !turn.assistantMarkdown.isEmpty,
                hasArtifacts: turn.hasArtifacts,
                hasCitations: !turn.citations.isEmpty,
                hasPythonCode: false
            )
        )
    }

    private var shouldShowFooter: Bool {
        actionAvailability.footerVisible
    }

    private var isSpeechActiveOnThisTurn: Bool {
        guard let speechController else {
            return false
        }
        return speechController.activeTurnId == TurnSpeechController.stableTurnUUID(for: turn.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            userTurnSection
            assistantTurnSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHoveringRow = hovering
            }
        }
        .onDisappear {
            copyFeedback.cancel()
        }
        .task(id: isAwaitingFirstVisibleContent) {
            guard isAwaitingFirstVisibleContent else {
                awaitingPulseOpacity = 1.0
                return
            }
            awaitingPulseOpacity = 0.40
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                awaitingPulseOpacity = 0.95
            }
        }
    }

    // MARK: - User Turn

    private var userTurnSection: some View {
        HStack(spacing: 0) {
            Spacer(minLength: max(24, containerWidth * 0.14))

            VStack(alignment: .trailing, spacing: 6) {
                if let quotedPassages = turn.quotedPassages, !quotedPassages.isEmpty {
                    userQuotedPassageChips(quotedPassages)
                }

                if !turn.userAttachments.isEmpty {
                    userAttachmentChips
                }

                if !trimmedUserPrompt.isEmpty {
                    Text(turn.userPrompt)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(Color.primary.opacity(0.94))
                        .lineSpacing(3.5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .glassCard(
                            cornerRadius: 18,
                            variant: .clear,
                            tint: LiquidGlassColors.userBubbleGlassTint
                        )
                }
            }
            .frame(maxWidth: userBubbleMaxWidth, alignment: .trailing)
        }
    }

    private func userQuotedPassageChips(_ quotes: [QuotedPassage]) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            ForEach(quotes) { quote in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                        .accessibilityHidden(true)

                    Text(quote.quotedText)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .glassCard(
                    cornerRadius: 12,
                    variant: .clear,
                    tint: LiquidGlassColors.clearCardTint
                )
            }
        }
    }

    private var userAttachmentChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LiquidGlassContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(turn.userAttachments) { attachment in
                        HStack(spacing: 5) {
                            Image(systemName: attachment.isFolder ? "folder.fill" : (attachment.isImage ? "photo" : "doc"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(attachment.isFolder ? LiquidGlassColors.sendButtonBlue : .secondary)

                            Text(attachment.filename)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Color.primary.opacity(0.88))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 160, alignment: .leading)

                            if let fileCount = attachment.folderFileCount, fileCount > 0 {
                                Text("\(fileCount) files")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                            } else if attachment.byteCount > 0 {
                                Text(formattedByteCount(attachment.byteCount))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .glassCapsule(variant: .clear, interactive: true)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Assistant Turn

    private var assistantTurnSection: some View {
        HStack(alignment: .top, spacing: 10) {
            MonochromeSparkShape()
                .fill(
                    LinearGradient(
                        colors: [
                            Color.primary.opacity(0.88),
                            Color.primary.opacity(0.46)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 14, height: 14)
                .opacity(isAwaitingFirstVisibleContent ? awaitingPulseOpacity : 1.0)
                .padding(.top, 3)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 10) {
                if hasThinkingContent, let thinkingText = turn.thinkingText {
                    ThinkingDisclosureView(
                        turnId: turn.id,
                        thinkingText: thinkingText,
                        isComplete: turn.isThinkingComplete || !isStreaming,
                        durationSeconds: turn.metadata.thinkingDurationSeconds
                    )
                } else if isAwaitingFirstVisibleContent {
                    Text("Thinking…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .opacity(awaitingPulseOpacity)
                        .padding(.top, 1)
                }

                let plan = turnRenderPlan
                ForEach(plan.segments) { segment in
                    switch segment {
                    case .markdown(let partIndex, let text):
                        MarkdownContentView(
                            markdown: text,
                            turnId: turn.id,
                            partIndex: partIndex
                        )

                    case .imageGallery(_, let images):
                        InlineImageGalleryView(
                            images: images,
                            onSave: onSaveInlineImage
                        )

                    case .imagePlaceholder(_, let tag):
                        InlineImagePlaceholderCardView(
                            tag: tag,
                            isStreaming: isStreaming,
                            onOpenInWebMode: onOpenInWebMode
                        )

                    case .inlineVisualization(_, let widget, let artifact):
                        InlineVisualizationCardView(
                            widget: widget,
                            artifact: artifact,
                            isStreaming: isStreaming,
                            isQuickMode: isQuickMode,
                            onOpenArtifact: onOpenArtifact,
                            onOpenInWebMode: onOpenInWebMode
                        )

                    case .artifact(let info):
                        ArtifactFallbackCardView(
                            artifact: info,
                            isQuickMode: isQuickMode,
                            onOpenArtifact: onOpenArtifact,
                            onConfirmResearchPlan: onConfirmResearchPlan,
                            onEditResearchPlan: onEditResearchPlan,
                            onOpenInWebMode: onOpenInWebMode
                        )
                    }
                }

                if !isStreaming,
                   let followUps = plan.followUps,
                   !followUps.isEmpty,
                   let onSelectFollowUp {
                    FollowUpSuggestionsView(
                        group: followUps,
                        onSelect: onSelectFollowUp
                    )
                    .padding(.top, 2)
                }

                if shouldShowFooter {
                    unifiedTurnFooter
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Unified Single-Row Turn Footer

    private var unifiedTurnFooter: some View {
        let cleanMarkdown = turnRenderPlan.cleanMarkdown
        let availability = actionAvailability

        return HStack(spacing: 4) {
            LiquidGlassContainer(spacing: 6) {
                HStack(spacing: 4) {
                    if availability.copy {
                        GlassIconOrbButton(
                            systemName: copyFeedback.didCopy ? "checkmark" : "doc.on.doc",
                            size: 28,
                            iconSize: 11.5,
                            iconWeight: .medium,
                            foregroundColor: copyFeedback.didCopy ? Color.green : nil,
                            idleOpacity: 0.68,
                            hoverOpacity: 0.94,
                            helpText: copyFeedback.didCopy ? String(localized: "Copied") : String(localized: "Copy"),
                            action: copyAssistantResponse
                        )
                        .liquidGlassID("turn-footer-copy", in: turnFooterGlassNamespace)
                        .liquidGlassTransitionMaterialize()

                        if availability.listen, let speechController, let onSynthesizeSpeechChunk {
                            TurnSpeechControlView(
                                turnId: TurnSpeechController.stableTurnUUID(for: turn.id),
                                markdown: cleanMarkdown,
                                controller: speechController,
                                synthesizeChunk: onSynthesizeSpeechChunk
                            )
                            .liquidGlassID("turn-footer-speech", in: turnFooterGlassNamespace)
                            .liquidGlassTransitionMaterialize()
                        }
                    }

                    if availability.regenerate {
                        TurnRegenerateSplitButton(
                            hasArtifacts: turn.hasArtifacts,
                            availableModels: availableModels,
                            selectedModelId: selectedModelId,
                            onTryAgain: {
                                if let onRegenerateVariant {
                                    onRegenerateVariant(.tryAgain, nil)
                                } else {
                                    onRegenerate?()
                                }
                            },
                            onSelectVariant: { variant, modelId in
                                if let onRegenerateVariant {
                                    onRegenerateVariant(variant, modelId)
                                } else if variant == .tryAgain && modelId == nil {
                                    onRegenerate?()
                                }
                            }
                        )
                        .liquidGlassID("turn-footer-regenerate", in: turnFooterGlassNamespace)
                        .liquidGlassTransitionMaterialize()
                    }

                    if availability.edit {
                        GlassIconOrbButton(
                            systemName: "pencil",
                            size: 28,
                            iconSize: 11.5,
                            iconWeight: .medium,
                            idleOpacity: 0.68,
                            hoverOpacity: 0.94,
                            helpText: String(localized: "Edit"),
                            action: { onEdit?() }
                        )
                        .liquidGlassID("turn-footer-edit", in: turnFooterGlassNamespace)
                        .liquidGlassTransitionMaterialize()
                    }

                    if availability.branch, let onBranchFromTurn {
                        GlassIconOrbButton(
                            systemName: "arrow.triangle.branch",
                            size: 28,
                            iconSize: 11.5,
                            iconWeight: .medium,
                            idleOpacity: 0.68,
                            hoverOpacity: 0.94,
                            isBusy: availability.branchBusy,
                            helpText: String(localized: "Branch in new chat"),
                            action: onBranchFromTurn
                        )
                        .liquidGlassID("turn-footer-branch", in: turnFooterGlassNamespace)
                        .liquidGlassTransitionMaterialize()
                    }

                    if availability.shareExportMenu {
                        ShareExportMenuButton(
                            style: .turnFooterOrb,
                            isBusy: actionContext.isShareExportBusy,
                            isShareLinkAvailable: onShareThisTurn != nil || onShareEntireChat != nil,
                            hasPythonCode: ShareExportMenuButton.containsPythonCode(in: cleanMarkdown),
                            shareLinkLabel: String(localized: "Share This Response"),
                            secondaryShareLinkLabel: String(localized: "Share Entire Chat"),
                            onCreateShareLink: onShareThisTurn,
                            onCreateSecondaryShareLink: onShareEntireChat,
                            onExportMarkdown: onExportTurnMarkdown,
                            onExportPDF: onExportTurnPDF,
                            onExportGoogleDocs: onExportGoogleDocs,
                            onDraftGmail: onDraftGmail,
                            onOpenGoogleColab: onOpenGoogleColab
                        )
                        .liquidGlassID("turn-footer-share", in: turnFooterGlassNamespace)
                        .liquidGlassTransitionMaterialize()
                    }
                }
            }
            .animation(LiquidGlassMotion.materialize(reduceMotion: reduceMotion), value: availability.canRegenerate)
            .animation(LiquidGlassMotion.materialize(reduceMotion: reduceMotion), value: availability.canEdit)

            if !turn.citations.isEmpty {
                Rectangle()
                    .fill(LiquidGlassColors.subtleHairline)
                    .frame(width: 1, height: 12)
                    .padding(.horizontal, 4)

                CitationChipsStripView(citations: turn.citations)
            }

            Spacer(minLength: 0)
        }
        .opacity(isHoveringRow || copyFeedback.didCopy || isSpeechActiveOnThisTurn || availability.branchBusy || !turn.citations.isEmpty ? 1.0 : 0.72)
    }

    // MARK: - Actions & Helpers

    private func copyAssistantResponse() {
        let cleanMarkdown = turnRenderPlan.cleanMarkdown
        guard !cleanMarkdown.isEmpty else {
            return
        }
        copyFeedback.copy(cleanMarkdown)
    }

    private func formattedByteCount(_ byteCount: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }

    static func buildTurnRenderPlan(for turn: ChatTurn) -> TurnRenderPlan {
        var imagePool: [ImageAttachment] = []
        var artifactPool: [ArtifactCardInfo] = []
        for part in turn.assistantParts {
            switch part {
            case .inlineImage(let img):
                imagePool.append(img)
            case .unsupportedArtifact(let card):
                artifactPool.append(card)
            case .markdown:
                break
            }
        }

        var consumedImageIndices: Set<Int> = []
        var consumedArtifactIndices: Set<Int> = []
        var segments: [RenderedAssistantSegment] = []
        var markdownPartIndex = 0
        var galleryIndex = 0
        var placeholderIndex = 0
        var vizIndex = 0

        var followUpMessage: String? = turn.followUps?.message
        var followUpItems: [FollowUpSuggestion] = turn.followUps?.suggestions ?? []

        for part in turn.assistantParts {
            guard case .markdown(let rawText) = part, !rawText.isEmpty else {
                continue
            }

            let parsed = LmdxParser.parse(rawText)
            if let lmdxFollowUps = parsed.followUps {
                if followUpMessage == nil, let msg = lmdxFollowUps.message, !msg.isEmpty {
                    followUpMessage = msg
                }
                followUpItems.append(contentsOf: lmdxFollowUps.suggestions)
            }

            for item in parsed.segments {
                switch item {
                case .markdown(let cleanMarkdown):
                    guard !cleanMarkdown.isEmpty else { continue }
                    segments.append(.markdown(partIndex: markdownPartIndex, text: cleanMarkdown))
                    markdownPartIndex += 1

                case .imageTag(let imgTag):
                    if let resolvedImage = resolveInlineImage(
                        for: imgTag,
                        pool: imagePool,
                        consumedIndices: &consumedImageIndices,
                        fallbackIndex: galleryIndex
                    ) {
                        segments.append(.imageGallery(id: "inline-img-\(galleryIndex)", images: [resolvedImage]))
                        galleryIndex += 1
                    } else {
                        segments.append(.imagePlaceholder(id: "img-placeholder-\(placeholderIndex)", tag: imgTag))
                        placeholderIndex += 1
                    }

                case .widgetTag(let widgetTag):
                    let matchedArtifact = resolveWidgetArtifact(
                        for: widgetTag,
                        pool: artifactPool,
                        consumedIndices: &consumedArtifactIndices
                    )
                    let vizId = widgetTag.placeholderId ?? matchedArtifact?.id ?? "viz-\(vizIndex)"
                    segments.append(.inlineVisualization(id: "viz-\(vizIndex)-\(vizId)", widget: widgetTag, artifact: matchedArtifact))
                    vizIndex += 1
                }
            }
        }

        // Emit any remaining unconsumed images (e.g. Imagen image generation turns without `<Image>` tags).
        let remainingImages = imagePool.enumerated().compactMap { idx, img in
            consumedImageIndices.contains(idx) ? nil : img
        }
        if !remainingImages.isEmpty {
            segments.append(.imageGallery(id: "gallery-\(galleryIndex)", images: remainingImages))
            galleryIndex += 1
        }

        // Emit any remaining unconsumed artifacts (Canvas, Deep Research Plan/Progress/Report, Extensions).
        for (idx, artifact) in artifactPool.enumerated() where !consumedArtifactIndices.contains(idx) {
            if artifact.isInlineVisualization == true && artifact.supportsLiveWebPreview {
                segments.append(.inlineVisualization(id: "viz-\(vizIndex)-\(artifact.id)", widget: nil, artifact: artifact))
                vizIndex += 1
            } else {
                segments.append(.artifact(artifact))
            }
        }

        var seenQueries: Set<String> = []
        let dedupSuggestions = followUpItems.filter { seenQueries.insert($0.query).inserted }
        let resolvedFollowUps = dedupSuggestions.isEmpty
            ? nil
            : FollowUpGroup(message: followUpMessage, suggestions: dedupSuggestions)

        return TurnRenderPlan(segments: segments, followUps: resolvedFollowUps)
    }

    private static func resolveInlineImage(
        for tag: LmdxImageTag,
        pool: [ImageAttachment],
        consumedIndices: inout Set<Int>,
        fallbackIndex: Int
    ) -> ImageAttachment? {
        var matched: ImageAttachment?

        if let src = tag.src, !src.isEmpty {
            // 1. Exact `tagId` match (e.g. `image_agent_tag_18306716411224817166`).
            if let exactIdx = pool.indices.first(where: { !consumedIndices.contains($0) && pool[$0].tagId == src }) {
                consumedIndices.insert(exactIdx)
                matched = pool[exactIdx]
            } else if let urlIdx = pool.indices.first(where: { !consumedIndices.contains($0) && pool[$0].url.absoluteString == src }) {
                consumedIndices.insert(urlIdx)
                matched = pool[urlIdx]
            } else {
                let lower = src.lowercased()
                if (lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("data:image/")),
                   let directURL = URL(string: src) {
                    matched = ImageAttachment(
                        id: "lmdx-direct-\(fallbackIndex)-\(src)",
                        url: directURL,
                        altText: tag.alt,
                        width: nil,
                        height: nil,
                        suggestedFilename: "gemini-image-\(fallbackIndex + 1).png",
                        caption: tag.caption
                    )
                }
            }
        }

        // 2. Positional match against the next unconsumed retrieved/inline image in the turn.
        if matched == nil,
           let nextIdx = pool.indices.first(where: { !consumedIndices.contains($0) }) {
            consumedIndices.insert(nextIdx)
            matched = pool[nextIdx]
        }

        guard var resolved = matched else {
            return nil
        }
        if let caption = tag.caption, !caption.isEmpty {
            resolved.caption = caption
        }
        if resolved.altText == nil, let alt = tag.alt, !alt.isEmpty {
            resolved = ImageAttachment(
                id: resolved.id,
                url: resolved.url,
                altText: alt,
                width: resolved.width,
                height: resolved.height,
                suggestedFilename: resolved.suggestedFilename,
                caption: resolved.caption,
                tagId: resolved.tagId,
                sourceURL: resolved.sourceURL,
                sourceTitle: resolved.sourceTitle
            )
        }
        return resolved
    }

    private static func resolveWidgetArtifact(
        for widget: LmdxWidgetTag,
        pool: [ArtifactCardInfo],
        consumedIndices: inout Set<Int>
    ) -> ArtifactCardInfo? {
        if let placeholderId = widget.placeholderId,
           let exactIdx = pool.indices.first(where: { !consumedIndices.contains($0) && pool[$0].id == placeholderId }) {
            consumedIndices.insert(exactIdx)
            return pool[exactIdx]
        }
        if let fallbackVizIdx = pool.indices.first(where: {
            !consumedIndices.contains($0) && (pool[$0].isInlineVisualization == true || pool[$0].id.hasPrefix("im_"))
        }) {
            consumedIndices.insert(fallbackVizIdx)
            return pool[fallbackVizIdx]
        }
        return nil
    }
}

// MARK: - TurnRenderPlan & RenderedAssistantSegment

struct TurnRenderPlan {
    let segments: [RenderedAssistantSegment]
    let followUps: FollowUpGroup?
    let cleanMarkdown: String

    init(segments: [RenderedAssistantSegment], followUps: FollowUpGroup?) {
        self.segments = segments
        self.followUps = followUps
        self.cleanMarkdown = segments.compactMap { segment -> String? in
            if case .markdown(_, let text) = segment, !text.isEmpty {
                return text
            }
            return nil
        }.joined(separator: "\n\n")
    }
}

/// `@MainActor` LRU memoization cache mapping `(turnId, partsHash, followUps)` to `TurnRenderPlan`
/// so hover, copy, and scroll invalidations never re-run `LmdxParser.parse`.
@MainActor
private final class TurnRenderPlanCache {

    static let shared = TurnRenderPlanCache()

    private struct CacheEntry {
        let partsHash: Int
        let parts: [MessagePart]
        let followUps: FollowUpGroup?
        let plan: TurnRenderPlan
        var lastAccessTick: UInt64
    }

    private let maxEntries: Int
    private var entries: [String: CacheEntry] = [:]
    private var accessClock: UInt64 = 0

    init(maxEntries: Int = 256) {
        self.maxEntries = max(32, maxEntries)
    }

    func plan(for turn: ChatTurn) -> TurnRenderPlan {
        var hasher = Hasher()
        hasher.combine(turn.assistantParts)
        hasher.combine(turn.followUps)
        let partsHash = hasher.finalize()

        accessClock &+= 1
        if var existing = entries[turn.id],
           existing.partsHash == partsHash,
           existing.followUps == turn.followUps,
           existing.parts == turn.assistantParts {
            existing.lastAccessTick = accessClock
            entries[turn.id] = existing
            return existing.plan
        }

        let computed = ChatTurnRowView.buildTurnRenderPlan(for: turn)
        entries[turn.id] = CacheEntry(
            partsHash: partsHash,
            parts: turn.assistantParts,
            followUps: turn.followUps,
            plan: computed,
            lastAccessTick: accessClock
        )

        if entries.count > maxEntries,
           let oldestKey = entries.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick })?.key {
            entries.removeValue(forKey: oldestKey)
        }

        return computed
    }
}

enum RenderedAssistantSegment: Identifiable {
    case markdown(partIndex: Int, text: String)
    case imageGallery(id: String, images: [ImageAttachment])
    case imagePlaceholder(id: String, tag: LmdxImageTag)
    case inlineVisualization(id: String, widget: LmdxWidgetTag?, artifact: ArtifactCardInfo?)
    case artifact(ArtifactCardInfo)

    var id: String {
        switch self {
        case .markdown(let partIndex, _):
            return "md-\(partIndex)"
        case .imageGallery(let id, _):
            return id
        case .imagePlaceholder(let id, _):
            return id
        case .inlineVisualization(let id, _, _):
            return id
        case .artifact(let info):
            return "artifact-\(info.id)"
        }
    }
}

// MARK: - FollowUpSuggestionsView

/// Renders Gemini `<ElicitationsGroup>` follow-up prompt suggestions as interactive Liquid Glass pills.
private struct FollowUpSuggestionsView: View {

    let group: FollowUpGroup
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let header = group.message?.trimmingCharacters(in: .whitespacesAndNewlines),
               !header.isEmpty {
                Text(header)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 2)
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(group.suggestions) { suggestion in
                    FollowUpSuggestionRowButton(
                        suggestion: suggestion,
                        onSelect: { onSelect(suggestion.query) }
                    )
                }
            }
        }
    }
}

private struct FollowUpSuggestionRowButton: View {

    let suggestion: FollowUpSuggestion
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LiquidGlassColors.sendButtonBlue)
                    .accessibilityHidden(true)

                Text(suggestion.label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(isHovering ? 0.96 : 0.86))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassCard(
                cornerRadius: 12,
                variant: .clear,
                tint: isHovering ? LiquidGlassColors.hoverHighlight : LiquidGlassColors.clearCardTint
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovering = hovering
            }
        }
        .help(suggestion.query)
        .accessibilityLabel(Text(suggestion.label))
    }
}

// MARK: - TurnRegenerateSplitButton

/// Combined Liquid Glass regenerate capsule pairing instant `↻` retry with a compact `▾` menu
/// for tone/length/no-tool variants and model switching.
private struct TurnRegenerateSplitButton: View {

    let hasArtifacts: Bool
    let availableModels: [ModelOption]
    let selectedModelId: String?
    let onTryAgain: () -> Void
    let onSelectVariant: (RegenerateVariant, String?) -> Void

    @State private var isHoveringRetry = false
    @State private var isHoveringMenu = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onTryAgain) {
                ZStack {
                    Capsule(style: .continuous)
                        .fill(isHoveringRetry ? LiquidGlassColors.hoverHighlight : Color.clear)

                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(isHoveringRetry ? 0.96 : 0.70))
                }
                .frame(width: 26, height: 22)
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.14)) {
                    isHoveringRetry = hovering
                }
            }
            .help(String(localized: "Regenerate"))
            .accessibilityLabel(Text("Regenerate"))

            Rectangle()
                .fill(LiquidGlassColors.subtleHairline)
                .frame(width: 1, height: 12)

            Menu {
                Button {
                    onSelectVariant(.tryAgain, nil)
                } label: {
                    Label("Try again", systemImage: "arrow.clockwise")
                }

                Divider()

                Button {
                    onSelectVariant(.shorter, nil)
                } label: {
                    Label("Shorter", systemImage: "arrow.down.right.and.arrow.up.left")
                }

                Button {
                    onSelectVariant(.longer, nil)
                } label: {
                    Label("Longer", systemImage: "arrow.up.left.and.arrow.down.right")
                }

                Button {
                    onSelectVariant(.simpler, nil)
                } label: {
                    Label("Simpler", systemImage: "sparkles")
                }

                Button {
                    onSelectVariant(.casual, nil)
                } label: {
                    Label("More casual", systemImage: "face.smiling")
                }

                Button {
                    onSelectVariant(.professional, nil)
                } label: {
                    Label("More professional", systemImage: "briefcase")
                }

                if hasArtifacts {
                    Divider()

                    Button {
                        onSelectVariant(.retryWithoutTools, nil)
                    } label: {
                        Label("Retry without tools", systemImage: "wrench.and.screwdriver")
                    }
                }

                if availableModels.count > 1 {
                    Divider()

                    Menu("Switch model & retry") {
                        ForEach(availableModels) { option in
                            Button {
                                onSelectVariant(.tryAgain, option.id)
                            } label: {
                                if option.id == selectedModelId {
                                    Label(option.displayName, systemImage: "checkmark")
                                } else {
                                    Text(option.displayName)
                                }
                            }
                        }
                    }
                }
            } label: {
                ZStack {
                    Capsule(style: .continuous)
                        .fill(isHoveringMenu ? LiquidGlassColors.hoverHighlight : Color.clear)

                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(isHoveringMenu ? 0.94 : 0.64))
                }
                .frame(width: 20, height: 22)
                .contentShape(Capsule(style: .continuous))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .frame(width: 20, height: 22)
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.14)) {
                    isHoveringMenu = hovering
                }
            }
            .help(String(localized: "Regenerate options"))
            .accessibilityLabel(Text("Regenerate options"))
        }
        .padding(.horizontal, 3)
        .frame(height: 28)
        .glassCapsule(variant: .clear, interactive: true)
    }
}

// MARK: - CitationChipsStripView

/// Compact horizontal strip of clickable grounding citation pills rendered inline on the turn footer.
private struct CitationChipsStripView: View {

    let citations: [CitationLink]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LiquidGlassContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(citations) { citation in
                        CitationChipButton(citation: citation)
                    }
                }
            }
        }
        .frame(height: 28)
    }
}

private struct CitationChipButton: View {

    let citation: CitationLink

    @State private var isHovering = false

    private var labelText: String {
        if let domain = citation.resolvedDomain, !domain.isEmpty {
            return domain
        }
        return citation.title
    }

    var body: some View {
        Button {
            NSWorkspace.shared.open(citation.url)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "link")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text(labelText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(isHovering ? 0.96 : 0.80))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .glassCapsule(
                variant: .clear,
                tint: isHovering ? LiquidGlassColors.hoverHighlight : nil,
                interactive: true
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovering = hovering
            }
        }
        .help(citation.title.isEmpty ? citation.url.absoluteString : citation.title)
        .accessibilityLabel(Text(citation.title.isEmpty ? labelText : citation.title))
    }
}
