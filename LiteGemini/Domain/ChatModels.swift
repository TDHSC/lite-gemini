import Foundation

// MARK: - ConversationSummary

/// Lightweight summary of a recent Gemini conversation displayed in the Recent Chats popover.
nonisolated struct ConversationSummary: Codable, Equatable, Hashable, Identifiable, Sendable {

    let id: String
    let title: String
    let updatedAt: Date
    let isPinned: Bool

    init(
        id: String,
        title: String,
        updatedAt: Date = Date(),
        isPinned: Bool = false
    ) {
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
        self.isPinned = isPinned
    }
}

// MARK: - CitationLink

/// Grounding citation link returned alongside an assistant response.
nonisolated struct CitationLink: Codable, Equatable, Hashable, Identifiable, Sendable {

    let id: String
    let title: String
    let url: URL
    let domain: String?

    /// Display domain preferring the explicit `domain` field and falling back to the URL host.
    var resolvedDomain: String? {
        if let domain, !domain.isEmpty {
            return domain
        }
        return url.host
    }

    init(
        id: String,
        title: String,
        url: URL,
        domain: String? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.domain = domain
    }
}

// MARK: - ImageAttachment

/// Inline or generated image referenced inside an assistant message.
nonisolated struct ImageAttachment: Codable, Equatable, Hashable, Identifiable, Sendable {

    let id: String
    let url: URL
    let altText: String?
    let width: Int?
    let height: Int?
    let suggestedFilename: String
    var caption: String?
    var tagId: String?
    var sourceURL: URL?
    var sourceTitle: String?

    init(
        id: String,
        url: URL,
        altText: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        suggestedFilename: String,
        caption: String? = nil,
        tagId: String? = nil,
        sourceURL: URL? = nil,
        sourceTitle: String? = nil
    ) {
        self.id = id
        self.url = url
        self.altText = altText
        self.width = width
        self.height = height
        self.suggestedFilename = suggestedFilename
        self.caption = caption
        self.tagId = tagId
        self.sourceURL = sourceURL
        self.sourceTitle = sourceTitle
    }
}

// MARK: - FollowUpSuggestion & FollowUpGroup

/// Single clickable follow-up prompt chip emitted by Gemini (`<Elicitation>` / `StructuredNode` 69).
nonisolated struct FollowUpSuggestion: Codable, Equatable, Hashable, Identifiable, Sendable {

    let id: String
    let label: String
    let query: String

    init(id: String? = nil, label: String, query: String) {
        self.id = id ?? query
        self.label = label
        self.query = query
    }
}

/// Optional follow-up prompt group rendered below an assistant turn (`<ElicitationsGroup>`).
nonisolated struct FollowUpGroup: Codable, Equatable, Hashable, Sendable {

    let message: String?
    let suggestions: [FollowUpSuggestion]

    var isEmpty: Bool {
        suggestions.isEmpty
    }

    init(message: String? = nil, suggestions: [FollowUpSuggestion]) {
        self.message = message
        self.suggestions = suggestions
    }
}

// MARK: - DeepResearchPlanStep

/// Single step in a Gemini Deep Research plan presented before multi-source execution begins.
nonisolated struct DeepResearchPlanStep: Codable, Equatable, Hashable, Identifiable, Sendable {

    let id: String
    let title: String
    let detail: String?

    init(
        id: String,
        title: String,
        detail: String? = nil
    ) {
        self.id = id
        self.title = title
        self.detail = detail
    }
}

// MARK: - DeepResearchPlan

/// Structured research plan requiring user confirmation (`Start Research` / `Edit Plan`).
nonisolated struct DeepResearchPlan: Codable, Equatable, Hashable, Sendable {

    let steps: [DeepResearchPlanStep]
    let estimatedTimeText: String?
    var isConfirmed: Bool

    init(
        steps: [DeepResearchPlanStep],
        estimatedTimeText: String? = nil,
        isConfirmed: Bool = false
    ) {
        self.steps = steps
        self.estimatedTimeText = estimatedTimeText
        self.isConfirmed = isConfirmed
    }
}

// MARK: - DeepResearchProgress

/// Live execution status emitted while Gemini Deep Research browses sources and synthesizes a report.
nonisolated struct DeepResearchProgress: Codable, Equatable, Hashable, Sendable {

    let statusText: String
    let isRunning: Bool
    let browsedSourceCount: Int?

    init(
        statusText: String,
        isRunning: Bool,
        browsedSourceCount: Int? = nil
    ) {
        self.statusText = statusText
        self.isRunning = isRunning
        self.browsedSourceCount = browsedSourceCount
    }
}

// MARK: - ArtifactKind

/// Category of rich Gemini artifact surfaced as a native interactive card or fallback card.
nonisolated enum ArtifactKind: String, Codable, Equatable, Hashable, Sendable {
    case canvas
    case deepResearch
    case gem
    case extensionWidget
    case unknown
}

// MARK: - ArtifactCardInfo

/// Metadata and optional rich payload describing a Gemini Canvas document/code workspace,
/// Deep Research plan/report, or web-only fallback artifact.
///
/// All `v2.1` payload properties are optional so `v2.0` JSON snapshots on disk decode seamlessly.
nonisolated struct ArtifactCardInfo: Codable, Equatable, Hashable, Identifiable, Sendable {

    let id: String
    let kind: ArtifactKind
    let title: String
    let subtitle: String?
    let content: String?
    let language: String?
    let htmlPreviewContent: String?
    var preferredHeightPx: Int?
    var isInlineVisualization: Bool?
    var plan: DeepResearchPlan?
    var progress: DeepResearchProgress?

    init(
        id: String,
        kind: ArtifactKind,
        title: String,
        subtitle: String? = nil,
        content: String? = nil,
        language: String? = nil,
        htmlPreviewContent: String? = nil,
        preferredHeightPx: Int? = nil,
        isInlineVisualization: Bool? = nil,
        plan: DeepResearchPlan? = nil,
        progress: DeepResearchProgress? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.content = content
        self.language = language
        self.htmlPreviewContent = htmlPreviewContent
        self.preferredHeightPx = preferredHeightPx
        self.isInlineVisualization = isInlineVisualization
        self.plan = plan
        self.progress = progress
    }

    /// `true` when this artifact carries native text or HTML content openable in the Split Pane.
    var hasNativeContent: Bool {
        if let content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if let htmlPreviewContent, !htmlPreviewContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }

    /// `true` when this card represents a pre-execution Deep Research plan awaiting user confirmation.
    var isDeepResearchPlanCard: Bool {
        kind == .deepResearch && plan != nil && !hasNativeContent
    }

    /// Unwraps a single outer Markdown code fence (backtick ```` ``` ```` or tilde `~~~`)
    /// that Gemini's `_.Cu` `im_*` visualization artifacts wrap around generated HTML/SVG payloads.
    static func unwrapSingleCodeFence(_ raw: String) -> (code: String, language: String?)? {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let fenceChar = trimmed.first, fenceChar == "`" || fenceChar == "~" else {
            return nil
        }

        var openCount = 0
        var openEnd = trimmed.startIndex
        while openEnd < trimmed.endIndex && trimmed[openEnd] == fenceChar {
            openCount += 1
            openEnd = trimmed.index(after: openEnd)
        }
        guard openCount >= 3,
              let firstNewline = trimmed[openEnd...].firstIndex(of: "\n") else {
            return nil
        }

        let infoString = trimmed[openEnd..<firstNewline]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if fenceChar == "`", infoString.contains("`") {
            return nil
        }
        let fenceLang = infoString
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map { $0.lowercased() } ?? ""

        let afterHeader = trimmed[trimmed.index(after: firstNewline)...]
        let bodySlice: Substring
        if let lastNewline = afterHeader.lastIndex(of: "\n") {
            let lastLine = afterHeader[afterHeader.index(after: lastNewline)...]
                .trimmingCharacters(in: .whitespaces)
            guard lastLine.count >= openCount,
                  lastLine.allSatisfy({ $0 == fenceChar }) else {
                return nil
            }
            bodySlice = afterHeader[..<lastNewline]
            for line in bodySlice.split(separator: "\n", omittingEmptySubsequences: false) {
                let candidate = line.trimmingCharacters(in: .whitespaces)
                if candidate.count >= openCount, candidate.allSatisfy({ $0 == fenceChar }) {
                    return nil
                }
            }
        } else {
            let closingFence = String(repeating: fenceChar, count: openCount)
            guard afterHeader.hasSuffix(closingFence) else {
                return nil
            }
            bodySlice = afterHeader.dropLast(openCount)
        }

        let body = String(bodySlice).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else {
            return nil
        }
        return (body, fenceLang.isEmpty ? nil : fenceLang)
    }

    /// Clean source or HTML string with any single outer code fence wrapper unwrapped.
    var unwrappedContent: String? {
        guard let content else {
            return nil
        }
        if let unwrapped = Self.unwrapSingleCodeFence(content) {
            if let lang = unwrapped.language,
               (lang == "html" || lang == "htm" || lang == "svg" || id.hasPrefix("im_")) {
                return unwrapped.code
            }
            if isCodeWorkspace {
                return unwrapped.code
            }
        }
        return content
    }

    /// Clean HTML/SVG markup suitable for rendering in `SandboxedHTMLPreviewView`.
    var resolvedPreviewMarkup: String? {
        if let html = htmlPreviewContent?.trimmingCharacters(in: .whitespacesAndNewlines), !html.isEmpty {
            if let unwrapped = Self.unwrapSingleCodeFence(html) {
                return unwrapped.code
            }
            return html
        }
        guard supportsLiveWebPreview, let clean = unwrappedContent?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty else {
            return nil
        }
        return clean
    }

    /// Normalized lowercase language tag inferred from `language`, code fence info, or content prefix.
    var normalizedLanguage: String? {
        if let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !raw.isEmpty {
            return raw
        }
        guard let content else {
            return nil
        }
        if let unwrapped = Self.unwrapSingleCodeFence(content) {
            if let fenceLang = unwrapped.language {
                return fenceLang
            }
            let lowerBody = unwrapped.code.lowercased()
            if lowerBody.hasPrefix("<!doctype html") || lowerBody.hasPrefix("<html") {
                return "html"
            }
            if lowerBody.hasPrefix("<svg") {
                return "svg"
            }
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("<!doctype html") || trimmed.hasPrefix("<html") {
            return "html"
        }
        if trimmed.hasPrefix("<svg") {
            return "svg"
        }
        return nil
    }

    /// `true` when this Canvas/Report artifact can render inside the sandboxed live `Preview` tab.
    var supportsLiveWebPreview: Bool {
        if let htmlPreviewContent, !htmlPreviewContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        guard let lang = normalizedLanguage else {
            return false
        }
        if lang == "html" || lang == "htm" || lang == "svg" {
            return true
        }
        if lang == "xml",
           let trimmed = content?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           trimmed.contains("<svg") {
            return true
        }
        return false
    }

    /// `true` when this artifact represents a source code workspace rather than prose Markdown.
    var isCodeWorkspace: Bool {
        guard let lang = normalizedLanguage else {
            return false
        }
        return lang != "markdown" && lang != "md" && lang != "text" && lang != "plaintext"
    }

    ///Suggested file extension when exporting or saving this artifact to disk.
    var suggestedFileExtension: String {
        switch normalizedLanguage {
        case "html", "htm": return "html"
        case "svg": return "svg"
        case "swift": return "swift"
        case "python", "py": return "py"
        case "javascript", "js": return "js"
        case "typescript", "ts": return "ts"
        case "tsx": return "tsx"
        case "jsx": return "jsx"
        case "css": return "css"
        case "json": return "json"
        case "rust", "rs": return "rs"
        case "go": return "go"
        case "java": return "java"
        case "c": return "c"
        case "cpp", "c++", "cxx": return "cpp"
        case "sh", "bash", "zsh": return "sh"
        case "yaml", "yml": return "yaml"
        case "sql": return "sql"
        default: return isCodeWorkspace ? (normalizedLanguage ?? "txt") : "md"
        }
    }
}

// MARK: - MessagePart

/// Structured content segment rendered inside an assistant turn.
nonisolated enum MessagePart: Codable, Equatable, Hashable, Sendable {
    case markdown(String)
    case inlineImage(ImageAttachment)
    case unsupportedArtifact(ArtifactCardInfo)
}

// MARK: - TurnResponseMetadata

/// Canonical identifiers and telemetry attached to an assistant turn.
nonisolated struct TurnResponseMetadata: Codable, Equatable, Hashable, Sendable {

    let responseId: String?
    let choiceId: String?
    let modelId: String?
    let thinkingDurationSeconds: Double?

    init(
        responseId: String? = nil,
        choiceId: String? = nil,
        modelId: String? = nil,
        thinkingDurationSeconds: Double? = nil
    ) {
        self.responseId = responseId
        self.choiceId = choiceId
        self.modelId = modelId
        self.thinkingDurationSeconds = thinkingDurationSeconds
    }
}

// MARK: - ChatTurn

/// Single prompt-and-response pair within a conversation timeline.
nonisolated struct ChatTurn: Codable, Equatable, Hashable, Identifiable, Sendable {

    let id: String
    var userPrompt: String
    var userAttachments: [StagedAttachmentSummary]
    var quotedPassages: [QuotedPassage]?
    var assistantParts: [MessagePart]
    var thinkingText: String?
    var isThinkingComplete: Bool
    var citations: [CitationLink]
    var followUps: FollowUpGroup?
    var metadata: TurnResponseMetadata
    let createdAt: Date

    init(
        id: String,
        userPrompt: String,
        userAttachments: [StagedAttachmentSummary] = [],
        quotedPassages: [QuotedPassage]? = nil,
        assistantParts: [MessagePart] = [],
        thinkingText: String? = nil,
        isThinkingComplete: Bool = true,
        citations: [CitationLink] = [],
        followUps: FollowUpGroup? = nil,
        metadata: TurnResponseMetadata = TurnResponseMetadata(),
        createdAt: Date = Date()
    ) {
        self.id = id
        self.userPrompt = userPrompt
        self.userAttachments = userAttachments
        self.quotedPassages = quotedPassages
        self.assistantParts = assistantParts
        self.thinkingText = thinkingText
        self.isThinkingComplete = isThinkingComplete
        self.citations = citations
        self.followUps = followUps
        self.metadata = metadata
        self.createdAt = createdAt
    }

    /// Concatenated Markdown prose across all `.markdown` parts of the assistant response.
    var assistantMarkdown: String {
        assistantParts.compactMap { part in
            if case .markdown(let text) = part, !text.isEmpty {
                return text
            }
            return nil
        }.joined(separator: "\n\n")
    }

    /// `true` when this turn contains at least one rich artifact (Canvas, Deep Research, Gem, or extension).
    var hasArtifacts: Bool {
        assistantParts.contains { part in
            if case .unsupportedArtifact = part {
                return true
            }
            return false
        }
    }
}

// MARK: - ConversationSnapshot

/// Complete, server-acknowledged conversation snapshot stored atomically per account scope.
nonisolated struct ConversationSnapshot: Codable, Equatable, Sendable {

    let accountScopeId: String
    let conversationId: String
    let title: String
    let modelId: String?
    let updatedAt: Date
    let turns: [ChatTurn]

    init(
        accountScopeId: String,
        conversationId: String,
        title: String,
        modelId: String? = nil,
        updatedAt: Date = Date(),
        turns: [ChatTurn]
    ) {
        self.accountScopeId = accountScopeId
        self.conversationId = conversationId
        self.title = title
        self.modelId = modelId
        self.updatedAt = updatedAt
        self.turns = turns
    }
}

// MARK: - ModelOption

/// Model choice advertised by Gemini for the signed-in account.
nonisolated struct ModelOption: Codable, Equatable, Hashable, Identifiable, Sendable {

    let id: String
    let displayName: String
    let subtitle: String?
    let isThinkingCapable: Bool

    init(
        id: String,
        displayName: String,
        subtitle: String? = nil,
        isThinkingCapable: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.subtitle = subtitle
        self.isThinkingCapable = isThinkingCapable
    }
}

// MARK: - StreamingDelta

/// Cumulative snapshot chunk emitted during an active `StreamGenerate` response.
nonisolated struct StreamingDelta: Equatable, Sendable {

    let conversationId: String?
    let responseId: String?
    let choiceId: String?
    let thinkingText: String?
    let isThinkingComplete: Bool
    let markdownSnapshot: String
    let inlineImages: [ImageAttachment]
    let citations: [CitationLink]
    let artifacts: [ArtifactCardInfo]
    let followUps: FollowUpGroup?
    /// Signals that this delta carries the terminal server snapshot and should flush immediately.
    let isFinal: Bool

    init(
        conversationId: String? = nil,
        responseId: String? = nil,
        choiceId: String? = nil,
        thinkingText: String? = nil,
        isThinkingComplete: Bool = false,
        markdownSnapshot: String = "",
        inlineImages: [ImageAttachment] = [],
        citations: [CitationLink] = [],
        artifacts: [ArtifactCardInfo] = [],
        followUps: FollowUpGroup? = nil,
        isFinal: Bool = false
    ) {
        self.conversationId = conversationId
        self.responseId = responseId
        self.choiceId = choiceId
        self.thinkingText = thinkingText
        self.isThinkingComplete = isThinkingComplete
        self.markdownSnapshot = markdownSnapshot
        self.inlineImages = inlineImages
        self.citations = citations
        self.artifacts = artifacts
        self.followUps = followUps
        self.isFinal = isFinal
    }

    /// Builds ordered `MessagePart` elements from the delta's prose, images, and rich artifacts.
    var messageParts: [MessagePart] {
        var parts: [MessagePart] = []
        if !markdownSnapshot.isEmpty {
            parts.append(.markdown(markdownSnapshot))
        }
        for image in inlineImages {
            parts.append(.inlineImage(image))
        }
        for artifact in artifacts {
            parts.append(.unsupportedArtifact(artifact))
        }
        return parts
    }
}

// MARK: - LmdxParser (Gemini Rich Structured Tag & Markdown Splitter)

/// Inline `<Image .../>` tag extracted from Gemini `lmdx` assistant output.
nonisolated struct LmdxImageTag: Equatable, Hashable, Sendable {
    let src: String?
    let alt: String?
    let caption: String?
    let isComplete: Bool
}

/// Inline `<GenerateWidget ...>...</GenerateWidget>` block extracted from Gemini `lmdx` output.
nonisolated struct LmdxWidgetTag: Equatable, Hashable, Sendable {
    let placeholderId: String?
    let widgetType: String?
    let heightPx: Int?
    let title: String
    let summary: String?
    let isComplete: Bool
}

/// Ordered content segment produced when splitting raw Gemini `lmdx` Markdown.
nonisolated enum LmdxSegment: Equatable, Hashable, Sendable {
    case markdown(String)
    case imageTag(LmdxImageTag)
    case widgetTag(LmdxWidgetTag)
}

/// Parsed result of splitting a raw Gemini `lmdx` response string.
nonisolated struct LmdxParseResult: Equatable, Sendable {
    let segments: [LmdxSegment]
    let followUps: FollowUpGroup?
}

/// Code-fence-safe parser for Gemini's `lmdx` structured XML tags (`<Image>`, `<GenerateWidget>`,
/// `<ElicitationsGroup>`, `<FollowUp>`, `<Steps>`, `<Sequence>`, `<Timeline>`), matching Gemini Web's
/// `lmdxMarkdown` specification and tolerating unclosed tags during live streaming.
nonisolated enum LmdxParser {

    private static let codeMaskStart = "\u{E002}LMDXCODE"
    private static let codeMaskEnd = "\u{E003}"

    private static let quickCheckPattern = try! NSRegularExpression(
        pattern: #"</?(?:lmdx|Sequence|Steps|Step|Timeline|TimelineEvent|ElicitationsGroup|Elicitations|Elicitation|FollowUp|Questionnaire|Carousel|Image|GenerateWidget|TemplateWidget)\b"#,
        options: [.caseInsensitive]
    )

    private static let codeSpanPattern = try! NSRegularExpression(
        pattern: #"```[\s\S]*?(?:```|$)|~~~[\s\S]*?(?:~~~|$)|`[^`\n]*`"#,
        options: []
    )

    private static let attributePattern = try! NSRegularExpression(
        pattern: #"([A-Za-z_][\w-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')"#,
        options: []
    )

    private static let elicitationsClosedPattern = try! NSRegularExpression(
        pattern: #"<(ElicitationsGroup|Elicitations)\b((?:[^>"']|"[^"]*"|'[^']*')*)(?:/>|>([\s\S]*?)</\1\s*>)"#,
        options: []
    )

    private static let elicitationsTrailingOpenPattern = try! NSRegularExpression(
        pattern: #"<(?:ElicitationsGroup|Elicitations)\b[\s\S]*$"#,
        options: []
    )

    private static let elicitationItemPattern = try! NSRegularExpression(
        pattern: #"<Elicitation\b((?:[^>"']|"[^"]*"|'[^']*')*)(?:/>|>[\s\S]*?</Elicitation\s*>)"#,
        options: []
    )

    private static let followUpPattern = try! NSRegularExpression(
        pattern: #"[ \t]*<FollowUp\b((?:[^>"']|"[^"]*"|'[^']*')*)(?:/>|>([\s\S]*?)</FollowUp\s*>)[ \t]*"#,
        options: []
    )

    private static let stepsBlockPattern = try! NSRegularExpression(
        pattern: #"<(Sequence|Steps)\b(?:[^>"']|"[^"]*"|'[^']*')*>([\s\S]*?)</\1\s*>"#,
        options: []
    )

    private static let timelineBlockPattern = try! NSRegularExpression(
        pattern: #"<Timeline\b(?:[^>"']|"[^"]*"|'[^']*')*>([\s\S]*?)</Timeline\s*>"#,
        options: []
    )

    private static let lmdxWrapperPattern = try! NSRegularExpression(
        pattern: #"<lmdx\b[^<>]*>([\s\S]*?)(?:</lmdx\s*>|$)"#,
        options: [.caseInsensitive]
    )

    private static let questionnaireOrCarouselPattern = try! NSRegularExpression(
        pattern: #"[ \t]*<(Questionnaire|Carousel)\b(?:[^>"']|"[^"]*"|'[^']*')*(?:/>|>[\s\S]*?</\1\s*>)[ \t]*"#,
        options: []
    )

    private static let richSegmentTokenPattern = try! NSRegularExpression(
        pattern: #"[ \t]*<Image\b((?:[^>"']|"[^"]*"|'[^']*')*)(?:/>|>([\s\S]*?)</Image\s*>)[ \t]*|<GenerateWidget\b((?:[^>"']|"[^"]*"|'[^']*')*)(?:/>|>([\s\S]*?)</GenerateWidget\s*>)|<GenerateWidget\b([\s\S]*)$|<Image\b([^>]*)$|<TemplateWidget\b((?:[^>"']|"[^"]*"|'[^']*')*)(?:/>|>[\s\S]*?</TemplateWidget\s*>)|<TemplateWidget\b([\s\S]*)$"#,
        options: []
    )

    private static let residualLmdxTagPattern = try! NSRegularExpression(
        pattern: #"</?(?:lmdx|Sequence|Steps|Step|Timeline|TimelineEvent|ElicitationsGroup|Elicitations|Elicitation|FollowUp|Questionnaire|Carousel|skills)\b(?:\s(?:[^>"']|"[^"]*"|'[^']*')*)?\s*/?>"#,
        options: [.caseInsensitive]
    )

    private static let stepPattern = try! NSRegularExpression(
        pattern: #"<Step\b((?:[^>"']|"[^"]*"|'[^']*')*)(?:/>|>([\s\S]*?)</Step\s*>)"#,
        options: []
    )

    private static let eventPattern = try! NSRegularExpression(
        pattern: #"<TimelineEvent\b((?:[^>"']|"[^"]*"|'[^']*')*)(?:/>|>([\s\S]*?)</TimelineEvent\s*>)"#,
        options: []
    )

    private static let pascalPattern = try! NSRegularExpression(
        pattern: #"</?[A-Z][A-Za-z0-9]*(?:\s(?:[^>"']|"[^"]*"|'[^']*')*)?\s*/?>"#,
        options: []
    )

    private static let skillsTagPattern = try! NSRegularExpression(
        pattern: #"<skills>[\s\S]*?</skills>"#,
        options: []
    )

    private static let blankWhitespaceLinePattern = try! NSRegularExpression(
        pattern: #"\n[ \t]+\n"#,
        options: []
    )

    private static let excessNewlinesPattern = try! NSRegularExpression(
        pattern: #"\n{3,}"#,
        options: []
    )

    private static let htmlEntityPattern = try! NSRegularExpression(
        pattern: #"&(quot|apos|lt|gt|amp|nbsp|#[xX][\da-fA-F]+|#\d+);"#,
        options: []
    )

    /// Parses a raw Gemini response string into ordered `.markdown`, `.imageTag`, and `.widgetTag`
    /// segments plus any extracted `<ElicitationsGroup>` follow-up suggestions.
    static func parse(_ raw: String) -> LmdxParseResult {
        guard !raw.isEmpty else {
            return LmdxParseResult(segments: [], followUps: nil)
        }
        let fullRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        guard quickCheckPattern.firstMatch(in: raw, options: [], range: fullRange) != nil else {
            return LmdxParseResult(segments: [.markdown(raw)], followUps: nil)
        }

        var maskedCodeSpans: [String] = []
        var working = maskCodeSpans(in: raw, store: &maskedCodeSpans)

        var followUpMessage: String?
        var suggestions: [FollowUpSuggestion] = []

        // 1. Extract closed `<ElicitationsGroup>` / `<Elicitations>` blocks.
        working = replaceRegex(elicitationsClosedPattern, in: working) { match, source in
            let attrs = parseAttributes(in: substring(source, range: match.range(at: 2)))
            if let msg = attrs["message"], !msg.isEmpty, followUpMessage == nil {
                followUpMessage = msg
            }
            let inner = substring(source, range: match.range(at: 3))
            extractElicitationItems(from: inner, into: &suggestions)
            return ""
        }

        // 2. Strip any unclosed trailing `<ElicitationsGroup...` during live streaming (preserving already closed items).
        working = replaceRegex(elicitationsTrailingOpenPattern, in: working) { match, source in
            let trailing = substring(source, range: match.range)
            let attrs = parseAttributes(in: trailing)
            if let msg = attrs["message"], !msg.isEmpty, followUpMessage == nil {
                followUpMessage = msg
            }
            extractElicitationItems(from: trailing, into: &suggestions)
            return ""
        }

        // 3. Extract `<FollowUp label="..." query="..."/>` or unwrap fallback body.
        working = replaceRegex(followUpPattern, in: working) { match, source in
            let attrs = parseAttributes(in: substring(source, range: match.range(at: 1)))
            if let label = attrs["label"], !label.isEmpty,
               let query = attrs["query"], !query.isEmpty {
                suggestions.append(FollowUpSuggestion(label: label, query: query))
                return "\n\n"
            }
            let body = stripAnyPascalTags(substring(source, range: match.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
            return body.isEmpty ? "\n\n" : "\n\n\(body)\n\n"
        }

        // 4. Normalize `<Steps>` / `<Sequence>`, `<Timeline>`, `<Questionnaire>` / `<Carousel>`, and `<lmdx>`.
        working = replaceRegex(stepsBlockPattern, in: working) { match, source in
            let inner = substring(source, range: match.range(at: 2))
            let formatted = formatSteps(inner)
            return formatted.isEmpty ? "\n\n" : "\n\n\(formatted)\n\n"
        }
        working = replaceRegex(timelineBlockPattern, in: working) { match, source in
            let inner = substring(source, range: match.range(at: 1))
            let formatted = formatTimeline(inner)
            return formatted.isEmpty ? "\n\n" : "\n\n\(formatted)\n\n"
        }
        working = replaceRegex(questionnaireOrCarouselPattern, in: working) { _, _ in "\n\n" }
        working = replaceRegex(lmdxWrapperPattern, in: working) { match, source in
            let inner = substring(source, range: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            return inner.isEmpty ? "" : "\n\n\(inner)\n\n"
        }

        // 5. Split into ordered `.markdown`, `.imageTag`, and `.widgetTag` segments.
        var segments: [LmdxSegment] = []
        let nsRange = NSRange(working.startIndex..<working.endIndex, in: working)
        let matches = richSegmentTokenPattern.matches(in: working, options: [], range: nsRange)

        var cursor = working.startIndex

        func flushMarkdown(_ slice: Substring) {
            let cleaned = cleanProseSlice(String(slice), codeSpans: maskedCodeSpans)
            if !cleaned.isEmpty {
                segments.append(.markdown(cleaned))
            }
        }

        for match in matches {
            guard let fullMatchRange = Range(match.range, in: working) else { continue }
            if fullMatchRange.lowerBound > cursor {
                flushMarkdown(working[cursor..<fullMatchRange.lowerBound])
            }

            if match.range(at: 1).location != NSNotFound {
                // Closed `<Image .../>`
                let attrs = parseAttributes(in: substring(working, range: match.range(at: 1)))
                segments.append(.imageTag(LmdxImageTag(
                    src: nonEmpty(attrs["src"]),
                    alt: nonEmpty(attrs["alt"]),
                    caption: nonEmpty(attrs["caption"]) ?? nonEmpty(attrs["title"]),
                    isComplete: true
                )))
            } else if match.range(at: 3).location != NSNotFound {
                // Closed `<GenerateWidget ...>...</GenerateWidget>`
                let attrs = parseAttributes(in: substring(working, range: match.range(at: 3)))
                let rawBody = restoreCodeSpans(in: substring(working, range: match.range(at: 4)), store: maskedCodeSpans)
                segments.append(.widgetTag(buildWidgetTag(attrs: attrs, rawBody: rawBody, isComplete: true)))
            } else if match.range(at: 5).location != NSNotFound {
                // Unclosed trailing `<GenerateWidget ...` during streaming
                let tail = substring(working, range: match.range(at: 5))
                let headerEnd = tail.firstIndex(of: ">")
                let attrSlice = headerEnd.map { String(tail[..<$0]) } ?? tail
                let bodySlice = headerEnd.map { String(tail[tail.index(after: $0)...]) } ?? ""
                let attrs = parseAttributes(in: attrSlice)
                let rawBody = restoreCodeSpans(in: bodySlice, store: maskedCodeSpans)
                segments.append(.widgetTag(buildWidgetTag(attrs: attrs, rawBody: rawBody, isComplete: false)))
            } else if match.range(at: 6).location != NSNotFound {
                // Unclosed trailing `<Image ...` during streaming
                let attrs = parseAttributes(in: substring(working, range: match.range(at: 6)))
                segments.append(.imageTag(LmdxImageTag(
                    src: nonEmpty(attrs["src"]),
                    alt: nonEmpty(attrs["alt"]),
                    caption: nonEmpty(attrs["caption"]),
                    isComplete: false
                )))
            } else if match.range(at: 7).location != NSNotFound {
                // Closed `<TemplateWidget ...>```json {...}```</TemplateWidget>`. The body is the JSON
                // the server fills its template with; the rendered HTML arrives as the matching
                // `im_` artifact, so the body itself is never shown.
                let attrs = parseAttributes(in: substring(working, range: match.range(at: 7)))
                segments.append(.widgetTag(buildTemplateWidgetTag(attrs: attrs, isComplete: true)))
            } else if match.range(at: 8).location != NSNotFound {
                // Unclosed trailing `<TemplateWidget ...` during streaming
                let tail = substring(working, range: match.range(at: 8))
                let attrSlice = tail.firstIndex(of: ">").map { String(tail[..<$0]) } ?? tail
                let attrs = parseAttributes(in: attrSlice)
                segments.append(.widgetTag(buildTemplateWidgetTag(attrs: attrs, isComplete: false)))
            }

            cursor = fullMatchRange.upperBound
        }

        if cursor < working.endIndex {
            flushMarkdown(working[cursor..<working.endIndex])
        }

        // Deduplicate suggestions preserving order.
        var seenQueries: Set<String> = []
        let uniqueSuggestions = suggestions.filter { seenQueries.insert($0.query).inserted }
        let followUpGroup = uniqueSuggestions.isEmpty
            ? nil
            : FollowUpGroup(message: followUpMessage, suggestions: uniqueSuggestions)

        return LmdxParseResult(segments: segments, followUps: followUpGroup)
    }

    /// Returns clean human-readable Markdown with `<Image>`, `<GenerateWidget>`, and `<ElicitationsGroup>`
    /// XML stripped (used for Copy, Markdown/PDF export, and TTS sanitization).
    static func stripToCleanMarkdown(_ raw: String) -> String {
        let parsed = parse(raw)
        let parts = parsed.segments.compactMap { segment -> String? in
            if case .markdown(let md) = segment, !md.isEmpty {
                return md
            }
            return nil
        }
        return parts.joined(separator: "\n\n")
    }

    /// Decodes named and numeric HTML/XML character references in a single pass without double-decoding.
    static func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return replaceRegex(htmlEntityPattern, in: text) { match, src in
            let token = substring(src, range: match.range(at: 1))
            switch token {
            case "quot": return "\""
            case "apos": return "'"
            case "lt": return "<"
            case "gt": return ">"
            case "amp": return "&"
            case "nbsp": return "\u{00A0}"
            default:
                if token.hasPrefix("#") {
                    let payload = token.dropFirst()
                    let codePoint: UInt32? = (payload.first == "x" || payload.first == "X")
                        ? UInt32(payload.dropFirst(), radix: 16)
                        : UInt32(payload, radix: 10)
                    if let cp = codePoint, let scalar = UnicodeScalar(cp) {
                        return String(scalar)
                    }
                }
                return substring(src, range: match.range)
            }
        }
    }

    // MARK: - Private Helpers

    private static func buildWidgetTag(
        attrs: [String: String],
        rawBody: String,
        isComplete: Bool
    ) -> LmdxWidgetTag {
        let placeholderId = nonEmpty(attrs["component_placeholder_id"]) ?? nonEmpty(attrs["id"])
        let widgetType = nonEmpty(attrs["type"])
        let heightPx: Int? = attrs["height"].flatMap { rawH in
            let digits = rawH.lowercased().replacingOccurrences(of: "px", with: "").trimmingCharacters(in: .whitespaces)
            if let v = Int(digits), v > 0, v <= 4096 {
                return v
            }
            return nil
        }

        let (title, summary) = summarizeWidgetSpec(rawBody, widgetType: widgetType)
        return LmdxWidgetTag(
            placeholderId: placeholderId,
            widgetType: widgetType,
            heightPx: heightPx,
            title: title,
            summary: summary,
            isComplete: isComplete
        )
    }

    /// `<TemplateWidget header_title="…" templateName="budget" component_placeholder_id="im_…">`:
    /// a server-side template (for example `budget`) filled with the JSON in the tag body. Unlike
    /// `<GenerateWidget>` there is no prose spec to summarize, so the title comes from `header_title`.
    private static func buildTemplateWidgetTag(attrs: [String: String], isComplete: Bool) -> LmdxWidgetTag {
        let templateName = nonEmpty(attrs["templatename"]) ?? nonEmpty(attrs["template_name"])  // parseAttributes lowercases keys
        return LmdxWidgetTag(
            placeholderId: nonEmpty(attrs["component_placeholder_id"]) ?? nonEmpty(attrs["id"]),
            widgetType: templateName.map { "template:\($0)" } ?? "template",
            heightPx: nil,
            title: nonEmpty(attrs["header_title"]) ?? nonEmpty(attrs["title"]) ?? String(localized: "Interactive Widget"),
            summary: nil,
            isComplete: isComplete
        )
    }

    private static func summarizeWidgetSpec(_ rawBody: String, widgetType: String?) -> (title: String, summary: String?) {
        let skillsRange = NSRange(rawBody.startIndex..<rawBody.endIndex, in: rawBody)
        let withoutSkills = skillsTagPattern.stringByReplacingMatches(
            in: rawBody,
            options: [],
            range: skillsRange,
            withTemplate: ""
        )
        let lines = withoutSkills
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var ideaText: String?
        var visualTypeText: String?
        var explicitTitle: String?

        for line in lines {
            let cleaned = line
                .replacingOccurrences(of: "**", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "-*• "))
            let lower = cleaned.lowercased()
            if lower.hasPrefix("title:") || lower.hasPrefix("标题:") || lower.hasPrefix("标题：") {
                explicitTitle = dropColonPrefix(cleaned)
            } else if lower.hasPrefix("idea:") || lower.hasPrefix("构思:") || lower.hasPrefix("构思：") {
                ideaText = dropColonPrefix(cleaned)
            } else if lower.hasPrefix("visual type:") || lower.hasPrefix("视觉类型:") || lower.hasPrefix("视觉类型：") {
                visualTypeText = dropColonPrefix(cleaned)
            }
        }

        let resolvedTitle: String
        if let explicitTitle, !explicitTitle.isEmpty {
            resolvedTitle = explicitTitle
        } else if let ideaText, !ideaText.isEmpty {
            let clauseDelimiters = CharacterSet(charactersIn: "，,。；;—")
            if let range = ideaText.rangeOfCharacter(from: clauseDelimiters) {
                let lead = String(ideaText[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                resolvedTitle = (!lead.isEmpty && lead.count <= 48) ? lead : String(ideaText.prefix(48))
            } else {
                resolvedTitle = String(ideaText.prefix(48))
            }
        } else if let visualTypeText, !visualTypeText.isEmpty {
            resolvedTitle = String(visualTypeText.prefix(48))
        } else if widgetType == "inline_visualization" {
            resolvedTitle = String(localized: "Interactive Visualization")
        } else {
            resolvedTitle = String(localized: "Interactive Widget")
        }

        let resolvedSummary = nonEmpty(visualTypeText) ?? nonEmpty(ideaText)
        return (resolvedTitle, resolvedSummary == resolvedTitle ? nil : resolvedSummary)
    }

    private static func dropColonPrefix(_ line: String) -> String? {
        if let idx = line.firstIndex(where: { $0 == ":" || $0 == "：" }) {
            let rest = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? nil : rest
        }
        return nil
    }

    private static func extractElicitationItems(from text: String, into output: inout [FollowUpSuggestion]) {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in elicitationItemPattern.matches(in: text, options: [], range: range) {
            let attrs = parseAttributes(in: substring(text, range: match.range(at: 1)))
            if let label = nonEmpty(attrs["label"]),
               let query = nonEmpty(attrs["query"]) {
                output.append(FollowUpSuggestion(label: label, query: query))
            }
        }
    }

    private static func formatSteps(_ inner: String) -> String {
        let range = NSRange(inner.startIndex..<inner.endIndex, in: inner)
        let matches = stepPattern.matches(in: inner, options: [], range: range)
        guard !matches.isEmpty else {
            return stripAnyPascalTags(inner).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return matches.enumerated().map { idx, match in
            let attrs = parseAttributes(in: substring(inner, range: match.range(at: 1)))
            let body = stripAnyPascalTags(substring(inner, range: match.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
            if let title = nonEmpty(attrs["title"]) {
                let subtitle = nonEmpty(attrs["subtitle"]).map { " \($0)." } ?? ""
                let head = "\(idx + 1). **\(title):**\(subtitle)"
                return body.isEmpty ? head : "\(head)\n\(body)"
            }
            return "\(idx + 1). \(body)"
        }.joined(separator: "\n\n")
    }

    private static func formatTimeline(_ inner: String) -> String {
        let range = NSRange(inner.startIndex..<inner.endIndex, in: inner)
        let matches = eventPattern.matches(in: inner, options: [], range: range)
        guard !matches.isEmpty else {
            return stripAnyPascalTags(inner).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return matches.map { match in
            let attrs = parseAttributes(in: substring(inner, range: match.range(at: 1)))
            let body = stripAnyPascalTags(substring(inner, range: match.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
            let timePrefix = nonEmpty(attrs["time"]).map { "\($0): " } ?? ""
            let title = nonEmpty(attrs["title"]) ?? ""
            let head = "* \(timePrefix)\(title)".trimmingCharacters(in: .whitespaces)
            return body.isEmpty ? head : "\(head)\n\(body)"
        }.joined(separator: "\n\n")
    }

    private static func stripAnyPascalTags(_ input: String) -> String {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return pascalPattern.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
    }

    private static func cleanProseSlice(_ rawSlice: String, codeSpans: [String]) -> String {
        let range = NSRange(rawSlice.startIndex..<rawSlice.endIndex, in: rawSlice)
        let stripped = residualLmdxTagPattern.stringByReplacingMatches(
            in: rawSlice,
            options: [],
            range: range,
            withTemplate: ""
        )
        let blankRange = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
        let withoutBlankLines = blankWhitespaceLinePattern.stringByReplacingMatches(
            in: stripped,
            options: [],
            range: blankRange,
            withTemplate: "\n\n"
        )
        let excessRange = NSRange(withoutBlankLines.startIndex..<withoutBlankLines.endIndex, in: withoutBlankLines)
        let collapsed = excessNewlinesPattern.stringByReplacingMatches(
            in: withoutBlankLines,
            options: [],
            range: excessRange,
            withTemplate: "\n\n"
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else {
            return ""
        }
        return restoreCodeSpans(in: collapsed, store: codeSpans)
    }

    private static func maskCodeSpans(in text: String, store: inout [String]) -> String {
        replaceRegex(codeSpanPattern, in: text) { match, source in
            let span = substring(source, range: match.range)
            let idx = store.count
            store.append(span)
            return "\(codeMaskStart)\(idx)\(codeMaskEnd)"
        }
    }

    private static func restoreCodeSpans(in text: String, store: [String]) -> String {
        guard !store.isEmpty, text.contains(codeMaskStart) else {
            return text
        }
        var result = text
        for (idx, span) in store.enumerated() {
            result = result.replacingOccurrences(of: "\(codeMaskStart)\(idx)\(codeMaskEnd)", with: span)
        }
        return result
    }

    private static func parseAttributes(in rawAttrs: String) -> [String: String] {
        guard !rawAttrs.isEmpty else { return [:] }
        var map: [String: String] = [:]
        let range = NSRange(rawAttrs.startIndex..<rawAttrs.endIndex, in: rawAttrs)
        for match in attributePattern.matches(in: rawAttrs, options: [], range: range) {
            let key = substring(rawAttrs, range: match.range(at: 1)).lowercased()
            let val = match.range(at: 2).location != NSNotFound
                ? substring(rawAttrs, range: match.range(at: 2))
                : substring(rawAttrs, range: match.range(at: 3))
            map[key] = decodeHTMLEntities(val.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return map
    }

    private static func substring(_ source: String, range: NSRange) -> String {
        guard range.location != NSNotFound, let swiftRange = Range(range, in: source) else {
            return ""
        }
        return String(source[swiftRange])
    }

    private static func replaceRegex(
        _ regex: NSRegularExpression,
        in source: String,
        transform: (NSTextCheckingResult, String) -> String
    ) -> String {
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        let matches = regex.matches(in: source, options: [], range: range)
        guard !matches.isEmpty else { return source }

        var output = ""
        output.reserveCapacity(source.count)
        var cursor = source.startIndex
        for match in matches {
            guard let swiftRange = Range(match.range, in: source) else { continue }
            output.append(contentsOf: source[cursor..<swiftRange.lowerBound])
            output.append(contentsOf: transform(match, source))
            cursor = swiftRange.upperBound
        }
        output.append(contentsOf: source[cursor..<source.endIndex])
        return output
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
