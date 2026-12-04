import AppKit

// MARK: - MarkdownProseSegment

/// One vertical slice of a rendered Markdown response.
///
/// Consecutive prose blocks (paragraphs, headings, lists, blockquotes, thematic breaks) are merged
/// into a single `.prose` attributed string so one `NSTextView` can render them and the user can
/// drag-select across paragraphs and list items. Code blocks, tables and display math keep their
/// dedicated card views as `.block` segments, so a selection stops at their edges.
enum MarkdownProseSegment: Identifiable {
    case prose(id: String, content: NSAttributedString)
    /// A block rendered by its own SwiftUI card, indented to the list or quote that contains it.
    case block(MarkdownBlock, leadingIndent: CGFloat)

    var id: String {
        switch self {
        case .prose(let id, _):
            return id
        case .block(let block, _):
            return block.id
        }
    }
}

// MARK: - Custom Attributes

extension NSAttributedString.Key {
    /// `MarkdownProseCopyText`: text written to the pasteboard instead of the run's visible characters
    /// (list markers, inline math attachments, inline code padding, thematic breaks, block separators).
    static let liteGeminiCopyText = NSAttributedString.Key("LiteGeminiProseCopyText")
    /// `[MarkdownProseQuoteBar]`: blockquote bars to draw beside this paragraph, outermost first.
    static let liteGeminiQuoteBars = NSAttributedString.Key("LiteGeminiProseQuoteBars")
    /// `MarkdownProseRule`: draws a horizontal rule through this paragraph's line.
    static let liteGeminiRule = NSAttributedString.Key("LiteGeminiProseRule")
    /// `MarkdownProseInlineBackground`: a rounded pill drawn behind this run on each line it spans
    /// (inline code, unrendered inline math).
    static let liteGeminiInlineBackground = NSAttributedString.Key("LiteGeminiProseInlineBackground")
}

/// Background pill for an inline run. Drawn by `MarkdownProseNSTextView` instead of using
/// `.backgroundColor`: TextKit 1 extends that background to the line fragment's edges whenever the
/// run wraps, so a wrapped code span painted a bar out to the container's left and right edges.
///
/// A class without an `isEqual` override, so two adjacent spans stay separate runs and get two pills.
final class MarkdownProseInlineBackground: NSObject {
    let color: NSColor

    init(color: NSColor) {
        self.color = color
    }
}

extension MarkdownProseLayout {
    /// Padding on each side of an inline code or math span: U+202F NARROW NO-BREAK SPACE, so a line
    /// never breaks between the padding and the span's text (U+2009 THIN SPACE allowed that, which
    /// left a lone padded sliver at a line end).
    static let inlinePadding = "\u{202F}"

    static func padded(_ text: String) -> String {
        inlinePadding + text + inlinePadding
    }
}

/// Pasteboard replacement for an attributed run.
///
/// A class without an `isEqual` override, so two adjacent runs with the same text (two identical
/// inline formulas, for example) stay separate runs when the copy routine enumerates them.
final class MarkdownProseCopyText: NSObject {
    let text: String

    init(_ text: String) {
        self.text = text
    }
}

/// One blockquote's left bar. Paragraphs that share an `id` belong to the same quote, so the bar is
/// drawn once from the quote's first line to its last.
final class MarkdownProseQuoteBar: NSObject {
    let id: Int
    let x: CGFloat
    let color: NSColor
    let borderColor: NSColor

    init(id: Int, x: CGFloat, color: NSColor, borderColor: NSColor) {
        self.id = id
        self.x = x
        self.color = color
        self.borderColor = borderColor
    }
}

/// A thematic break drawn as a hairline from `x` to the trailing edge of the text container.
final class MarkdownProseRule: NSObject {
    let x: CGFloat
    let color: NSColor

    init(x: CGFloat, color: NSColor) {
        self.x = x
        self.color = color
    }
}

// MARK: - MarkdownProseStyle

/// Visual parameters shared by every prose segment of one rendered response.
struct MarkdownProseStyle: Equatable, Hashable {
    var baseFontSize: CGFloat = 13.5
    var foregroundOpacity: Double = 0.92
    var isDark: Bool = false

    var primary: NSColor {
        isDark ? .white : .black
    }

    var accentBlue: NSColor {
        isDark
            ? NSColor(srgbRed: 0.161, green: 0.522, blue: 1.000, alpha: 1.0)
            : NSColor(srgbRed: 0.047, green: 0.439, blue: 0.980, alpha: 1.0)
    }

    var hairline: NSColor {
        isDark
            ? NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.12)
            : NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.10)
    }

    var secondary: NSColor {
        isDark
            ? NSColor(white: 1.0, alpha: 0.55)
            : NSColor(white: 0.0, alpha: 0.50)
    }
}

// MARK: - Inline Math Hook

/// Rendered inline formula supplied by the UI layer (SwiftMath lives outside this module's tests).
struct MarkdownProseInlineMathImage {
    let image: NSImage
    let size: CGSize
    let descent: CGFloat
}

// MARK: - MarkdownProseLayout

/// Flattens parsed `[MarkdownBlock]` into `MarkdownProseSegment`s with TextKit-ready attributed strings.
///
/// Geometry mirrors the former per-block SwiftUI views: 10pt between top-level blocks, 6pt inside
/// lists and quotes, list markers in an 18pt (number) / 14pt (bullet) / 16pt (task) column with an
/// 8pt gutter, and quotes indented 13.5pt behind a 2.5pt bar.
enum MarkdownProseLayout {

    typealias InlineMathRenderer = (_ latex: String, _ fontSize: CGFloat) -> MarkdownProseInlineMathImage?

    static let topLevelBlockSpacing: CGFloat = 10
    static let nestedBlockSpacing: CGFloat = 6
    static let quoteBarWidth: CGFloat = 2.5
    static let quoteContentInset: CGFloat = 13.5
    static let quoteVerticalPadding: CGFloat = 2
    static let ruleVerticalPadding: CGFloat = 6

    static func segments(
        for blocks: [MarkdownBlock],
        style: MarkdownProseStyle,
        inlineMath: InlineMathRenderer? = nil
    ) -> [MarkdownProseSegment] {
        var builder = Builder(style: style, inlineMath: inlineMath)
        builder.appendBlocks(
            blocks,
            context: Context(indent: 0, nestingDepth: 0, opacity: style.foregroundOpacity, quoteBars: []),
            leadingSpacing: 0,
            pendingMarker: nil
        )
        builder.flush()
        return builder.segments
    }

    /// Pasteboard text for `range` of a prose string: visible characters, except that runs carrying
    /// `.liteGeminiCopyText` contribute their replacement text instead.
    static func copyText(in content: NSAttributedString, range: NSRange) -> String {
        let fullRange = NSRange(location: 0, length: content.length)
        let clamped = NSIntersectionRange(range, fullRange)
        guard clamped.length > 0 else {
            return ""
        }
        let source = content.string as NSString
        var result = ""
        content.enumerateAttribute(.liteGeminiCopyText, in: clamped, options: []) { value, runRange, _ in
            if let replacement = value as? MarkdownProseCopyText {
                result += replacement.text
            } else {
                result += source.substring(with: runRange)
            }
        }
        return result
    }

    // MARK: - Context

    fileprivate struct Context {
        /// Leading x of this container's content, in points from the text container's left edge.
        var indent: CGFloat
        /// List and blockquote nesting, as the former `listDepth` (drives bullet glyph and list inset).
        var nestingDepth: Int
        var opacity: Double
        var quoteBars: [MarkdownProseQuoteBar]
        /// Number of enclosing lists, used to indent copied list markers.
        var listDepth: Int = 0

        var blockSpacing: CGFloat {
            nestingDepth == 0 ? MarkdownProseLayout.topLevelBlockSpacing : MarkdownProseLayout.nestedBlockSpacing
        }
    }

    /// A list marker waiting for the first paragraph of its item.
    fileprivate struct PendingMarker {
        var text: String
        var copyText: String
        var font: NSFont
        var color: NSColor
        var attachment: NSTextAttachment?
        var tabStops: [NSTextTab]
        var markerStart: CGFloat
    }

    // MARK: - Builder

    fileprivate struct Builder {
        let style: MarkdownProseStyle
        let inlineMath: InlineMathRenderer?

        var segments: [MarkdownProseSegment] = []
        var current = NSMutableAttributedString()
        var currentId: String?
        var nextQuoteId = 0

        init(style: MarkdownProseStyle, inlineMath: InlineMathRenderer?) {
            self.style = style
            self.inlineMath = inlineMath
        }

        mutating func flush() {
            guard let currentId, current.length > 0 else {
                current = NSMutableAttributedString()
                self.currentId = nil
                return
            }
            segments.append(.prose(id: "prose-\(currentId)", content: current))
            current = NSMutableAttributedString()
            self.currentId = nil
        }

        // MARK: Blocks

        mutating func appendBlocks(
            _ blocks: [MarkdownBlock],
            context: Context,
            leadingSpacing: CGFloat,
            pendingMarker: PendingMarker?
        ) {
            var marker = pendingMarker
            if blocks.isEmpty, let pending = marker {
                appendMarkerOnlyParagraph(pending, id: "marker-\(segments.count)-\(current.length)", context: context, spacing: leadingSpacing)
                return
            }
            for (index, block) in blocks.enumerated() {
                let spacing = index == 0 ? leadingSpacing : context.blockSpacing
                appendBlock(block, context: context, spacing: spacing, marker: &marker)
            }
        }

        private mutating func appendBlock(
            _ block: MarkdownBlock,
            context: Context,
            spacing: CGFloat,
            marker: inout PendingMarker?
        ) {
            switch block.kind {
            case .paragraph(let runs):
                appendParagraph(
                    runs: runs,
                    id: block.id,
                    size: style.baseFontSize,
                    weight: .regular,
                    opacity: context.opacity,
                    lineSpacing: 4,
                    context: context,
                    spacing: spacing,
                    marker: &marker
                )

            case .heading(let level, let runs):
                let base = style.baseFontSize
                let (size, weight, topPadding): (CGFloat, NSFont.Weight, CGFloat) = switch level {
                case 1: (base + 6.5, .bold, 8)
                case 2: (base + 3.5, .semibold, 7)
                case 3: (base + 1.5, .semibold, 5)
                case 4: (base + 0.5, .semibold, 4)
                default: (base, .semibold, 3)
                }
                let opacity = level >= 5 ? context.opacity * 0.86 : 0.96
                appendParagraph(
                    runs: runs,
                    id: block.id,
                    size: size,
                    weight: weight,
                    opacity: opacity,
                    lineSpacing: 3,
                    context: context,
                    spacing: spacing + topPadding,
                    marker: &marker
                )

            case .list(let ordered, let startIndex, let items):
                if let pending = marker {
                    appendMarkerOnlyParagraph(pending, id: "\(block.id)-marker", context: context, spacing: spacing)
                    marker = nil
                }
                appendList(ordered: ordered, startIndex: startIndex, items: items, context: context, spacing: spacing)

            case .blockquote(let innerBlocks):
                let bar = MarkdownProseQuoteBar(
                    id: nextQuoteId,
                    x: context.indent,
                    color: style.primary.withAlphaComponent(0.22),
                    borderColor: style.hairline
                )
                nextQuoteId += 1
                var inner = context
                inner.indent += MarkdownProseLayout.quoteContentInset
                inner.nestingDepth += 1
                inner.opacity *= 0.85
                inner.quoteBars.append(bar)
                let pending = marker
                marker = nil
                appendBlocks(
                    innerBlocks,
                    context: inner,
                    leadingSpacing: spacing + MarkdownProseLayout.quoteVerticalPadding,
                    pendingMarker: pending
                )

            case .thematicBreak:
                if let pending = marker {
                    appendMarkerOnlyParagraph(pending, id: "\(block.id)-marker", context: context, spacing: spacing)
                    marker = nil
                }
                appendRule(id: block.id, context: context, spacing: spacing)

            case .codeBlock, .table, .mathBlock:
                if let pending = marker {
                    appendMarkerOnlyParagraph(pending, id: "\(block.id)-marker", context: context, spacing: spacing)
                    marker = nil
                }
                flush()
                segments.append(.block(block, leadingIndent: context.indent))
            }
        }

        private mutating func appendList(
            ordered: Bool,
            startIndex: Int,
            items: [MarkdownListItem],
            context: Context,
            spacing: CGFloat
        ) {
            let markerStart = context.indent + (context.nestingDepth == 0 ? 2 : 12)
            let copyIndent = String(repeating: "    ", count: context.listDepth)

            for (offset, item) in items.enumerated() {
                let markerWidth: CGFloat
                var marker: PendingMarker

                if let taskState = item.taskState {
                    markerWidth = 16
                    let checked = taskState == .checked
                    marker = PendingMarker(
                        text: "",
                        copyText: copyIndent + (checked ? "- [x] " : "- [ ] "),
                        font: font(size: style.baseFontSize, weight: .regular),
                        color: style.secondary,
                        attachment: checkboxAttachment(checked: checked),
                        tabStops: [NSTextTab(textAlignment: .center, location: markerStart + markerWidth / 2)],
                        markerStart: markerStart
                    )
                } else if ordered {
                    markerWidth = 18
                    let number = startIndex + offset
                    marker = PendingMarker(
                        text: "\(number).",
                        copyText: copyIndent + "\(number). ",
                        font: NSFont.monospacedDigitSystemFont(ofSize: style.baseFontSize - 0.5, weight: .medium),
                        color: style.secondary,
                        attachment: nil,
                        tabStops: [NSTextTab(textAlignment: .right, location: markerStart + markerWidth)],
                        markerStart: markerStart
                    )
                } else {
                    markerWidth = 14
                    let bullet: String = switch context.nestingDepth % 3 {
                    case 0: "•"
                    case 1: "◦"
                    default: "▪"
                    }
                    marker = PendingMarker(
                        text: bullet,
                        copyText: copyIndent + "- ",
                        font: font(size: style.baseFontSize, weight: .semibold),
                        color: style.secondary,
                        attachment: nil,
                        tabStops: [NSTextTab(textAlignment: .center, location: markerStart + markerWidth / 2)],
                        markerStart: markerStart
                    )
                }

                var itemContext = context
                itemContext.indent = markerStart + markerWidth + 8
                itemContext.nestingDepth += 1
                itemContext.listDepth += 1
                marker.tabStops.append(NSTextTab(textAlignment: .left, location: itemContext.indent))

                appendBlocks(
                    item.blocks,
                    context: itemContext,
                    leadingSpacing: offset == 0 ? spacing : MarkdownProseLayout.nestedBlockSpacing,
                    pendingMarker: marker
                )
            }
        }

        // MARK: Paragraphs

        private mutating func appendParagraph(
            runs: [MarkdownInlineRun],
            id: String,
            size: CGFloat,
            weight: NSFont.Weight,
            opacity: Double,
            lineSpacing: CGFloat,
            context: Context,
            spacing: CGFloat,
            marker: inout PendingMarker?
        ) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = lineSpacing
            paragraph.headIndent = context.indent
            paragraph.firstLineHeadIndent = context.indent
            paragraph.defaultTabInterval = 28
            paragraph.tabStops = []

            let text = NSMutableAttributedString()
            if let pending = marker {
                paragraph.firstLineHeadIndent = pending.markerStart
                paragraph.tabStops = pending.tabStops
                text.append(markerString(pending))
                marker = nil
            }

            text.append(inlineString(runs: runs, size: size, baseWeight: weight, color: style.primary.withAlphaComponent(opacity)))
            appendParagraphText(text, paragraph: paragraph, id: id, context: context, spacing: spacing)
        }

        private mutating func appendMarkerOnlyParagraph(
            _ marker: PendingMarker,
            id: String,
            context: Context,
            spacing: CGFloat
        ) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.firstLineHeadIndent = marker.markerStart
            paragraph.headIndent = context.indent
            paragraph.tabStops = marker.tabStops
            paragraph.lineSpacing = 4
            appendParagraphText(markerString(marker), paragraph: paragraph, id: id, context: context, spacing: spacing)
        }

        private mutating func appendRule(id: String, context: Context, spacing: CGFloat) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.headIndent = context.indent
            paragraph.firstLineHeadIndent = context.indent
            paragraph.minimumLineHeight = 1
            paragraph.maximumLineHeight = 1
            paragraph.paragraphSpacing = MarkdownProseLayout.ruleVerticalPadding

            let rule = NSAttributedString(
                string: "\u{00A0}",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 1),
                    .liteGeminiRule: MarkdownProseRule(x: context.indent, color: style.hairline),
                    .liteGeminiCopyText: MarkdownProseCopyText("---"),
                ]
            )
            appendParagraphText(
                rule,
                paragraph: paragraph,
                id: id,
                context: context,
                spacing: spacing + MarkdownProseLayout.ruleVerticalPadding
            )
        }

        /// Appends one paragraph, preceded by a newline separator when the segment already has text.
        private mutating func appendParagraphText(
            _ text: NSAttributedString,
            paragraph: NSMutableParagraphStyle,
            id: String,
            context: Context,
            spacing: CGFloat
        ) {
            if current.length == 0 {
                currentId = id
                paragraph.paragraphSpacingBefore = 0
            } else {
                paragraph.paragraphSpacingBefore = spacing
                // The separator belongs to the previous paragraph, so it takes that paragraph's style.
                var separatorAttributes = current.attributes(at: current.length - 1, effectiveRange: nil)
                separatorAttributes[.liteGeminiRule] = nil
                // Browsers copy a blank line between top-level blocks (10pt apart) and a single
                // newline between list items and nested blocks (6pt apart).
                let isNewBlock = spacing >= MarkdownProseLayout.topLevelBlockSpacing
                separatorAttributes[.liteGeminiCopyText] = MarkdownProseCopyText(isNewBlock ? "\n\n" : "\n")
                current.append(NSAttributedString(string: "\n", attributes: separatorAttributes))
            }

            let start = current.length
            current.append(text)
            let range = NSRange(location: start, length: current.length - start)
            current.addAttribute(.paragraphStyle, value: paragraph.copy(), range: range)
            if !context.quoteBars.isEmpty {
                current.addAttribute(.liteGeminiQuoteBars, value: context.quoteBars, range: range)
            }
        }

        // MARK: Inline Runs

        private func markerString(_ marker: PendingMarker) -> NSAttributedString {
            let result = NSMutableAttributedString(string: "\t", attributes: [.font: marker.font])
            if let attachment = marker.attachment {
                let attachmentString = NSMutableAttributedString(attachment: attachment)
                attachmentString.addAttribute(.font, value: marker.font, range: NSRange(location: 0, length: attachmentString.length))
                result.append(attachmentString)
            } else {
                result.append(NSAttributedString(
                    string: marker.text,
                    attributes: [.font: marker.font, .foregroundColor: marker.color]
                ))
            }
            result.append(NSAttributedString(string: "\t", attributes: [.font: marker.font]))
            result.addAttribute(
                .liteGeminiCopyText,
                value: MarkdownProseCopyText(marker.copyText),
                range: NSRange(location: 0, length: result.length)
            )
            return result
        }

        private func inlineString(
            runs: [MarkdownInlineRun],
            size: CGFloat,
            baseWeight: NSFont.Weight,
            color: NSColor
        ) -> NSAttributedString {
            let result = NSMutableAttributedString()
            let baseFont = NSFont.systemFont(ofSize: size, weight: baseWeight)

            for run in runs {
                var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color]
                let segment: NSMutableAttributedString

                switch run.kind {
                case .text:
                    attributes[.font] = proseFont(size: size, baseWeight: baseWeight, style: run.style)
                    segment = NSMutableAttributedString(string: run.text, attributes: attributes)

                case .inlineCode:
                    attributes[.font] = NSFont.monospacedSystemFont(
                        ofSize: max(11, size - 1),
                        weight: run.style.contains(.bold) ? .semibold : .regular
                    )
                    attributes[.liteGeminiInlineBackground] = MarkdownProseInlineBackground(
                        color: style.primary.withAlphaComponent(style.isDark ? 0.13 : 0.07)
                    )
                    attributes[.liteGeminiCopyText] = MarkdownProseCopyText(run.text)
                    segment = NSMutableAttributedString(string: MarkdownProseLayout.padded(run.text), attributes: attributes)

                case .inlineMath:
                    if let rendered = inlineMath?(run.text, size + 0.5) {
                        let attachment = NSTextAttachment()
                        attachment.image = rendered.image
                        attachment.bounds = CGRect(
                            x: 0,
                            y: -rendered.descent,
                            width: rendered.size.width,
                            height: rendered.size.height
                        )
                        segment = NSMutableAttributedString(attachment: attachment)
                        segment.addAttributes(
                            [.font: baseFont, .liteGeminiCopyText: MarkdownProseCopyText("$\(run.text)$")],
                            range: NSRange(location: 0, length: segment.length)
                        )
                    } else {
                        attributes[.font] = NSFont.monospacedSystemFont(
                            ofSize: max(11.5, size - 0.5),
                            weight: run.style.contains(.bold) ? .semibold : .regular
                        )
                        attributes[.liteGeminiInlineBackground] = MarkdownProseInlineBackground(
                            color: style.accentBlue.withAlphaComponent(style.isDark ? 0.15 : 0.08)
                        )
                        attributes[.liteGeminiCopyText] = MarkdownProseCopyText("$\(run.text)$")
                        segment = NSMutableAttributedString(string: MarkdownProseLayout.padded(run.text), attributes: attributes)
                    }
                }

                let fullRange = NSRange(location: 0, length: segment.length)
                if run.style.contains(.strikethrough) {
                    segment.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: fullRange)
                }
                if let linkURL = run.linkURL {
                    segment.addAttributes(
                        [
                            .link: linkURL,
                            .foregroundColor: style.accentBlue,
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                        ],
                        range: fullRange
                    )
                }
                result.append(segment)
            }
            return result
        }

        private func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
            NSFont.systemFont(ofSize: size, weight: weight)
        }

        private func proseFont(size: CGFloat, baseWeight: NSFont.Weight, style: MarkdownInlineStyle) -> NSFont {
            let weight: NSFont.Weight = style.contains(.bold) ? .semibold : baseWeight
            let font = NSFont.systemFont(ofSize: size, weight: weight)
            guard style.contains(.italic) else {
                return font
            }
            let descriptor = font.fontDescriptor.withSymbolicTraits(.italic)
            return NSFont(descriptor: descriptor, size: size) ?? font
        }

        private func checkboxAttachment(checked: Bool) -> NSTextAttachment {
            let attachment = NSTextAttachment()
            let color = checked ? style.accentBlue : style.secondary
            let symbol = NSImage(
                systemSymbolName: checked ? "checkmark.square.fill" : "square",
                accessibilityDescription: checked ? "Checked" : "Unchecked"
            )?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium))
            guard let symbol else {
                return attachment
            }
            // Tint the monochrome template so the checkmark stays a cut-out, as SwiftUI renders it.
            let size = symbol.size
            attachment.image = NSImage(size: size, flipped: false) { rect in
                symbol.draw(in: rect)
                color.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            let capHeight = NSFont.systemFont(ofSize: style.baseFontSize).capHeight
            attachment.bounds = CGRect(
                x: 0,
                y: ((capHeight - size.height) / 2).rounded(),
                width: size.width,
                height: size.height
            )
            return attachment
        }
    }
}
