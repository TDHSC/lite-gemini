import AppKit
import SwiftUI

// MARK: - MarkdownProseTextView

/// Renders one prose `MarkdownProseSegment` in a read-only TextKit 1 `NSTextView`, so a drag can
/// select freely across the segment's paragraphs, headings, list items and quotes.
///
/// SwiftUI's `.textSelection(.enabled)` only selects inside a single `Text`, which made every
/// paragraph and list item its own selection island.
struct MarkdownProseTextView: NSViewRepresentable {

    let content: NSAttributedString

    func makeNSView(context: Context) -> MarkdownProseNSTextView {
        let textView = MarkdownProseNSTextView.make()
        textView.setProseContent(content)
        return textView
    }

    func updateNSView(_ nsView: MarkdownProseNSTextView, context: Context) {
        nsView.setProseContent(content)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MarkdownProseNSTextView, context: Context) -> CGSize? {
        nsView.fittingSize(forProposedWidth: proposal.width)
    }
}

// MARK: - MarkdownProseNSTextView

/// Non-editable, transparent `NSTextView` that sizes to its content, draws blockquote bars and
/// thematic breaks, and copies Markdown-flavoured plain text instead of rich text.
final class MarkdownProseNSTextView: NSTextView {

    /// Called after a mouse-down tracking loop in any prose view ends, with the event that ended it.
    /// The text view's tracking loop swallows the drag and mouse-up events, so local event monitors
    /// (the Quote/Btw selection pill) never see them; these handlers stand in for that mouse-up.
    private static var mouseTrackingHandlers: [UUID: (MarkdownProseNSTextView, NSEvent) -> Void] = [:]

    static func addMouseTrackingHandler(_ handler: @escaping (MarkdownProseNSTextView, NSEvent) -> Void) -> UUID {
        let token = UUID()
        mouseTrackingHandlers[token] = handler
        return token
    }

    static func removeMouseTrackingHandler(_ token: UUID) {
        mouseTrackingHandlers[token] = nil
    }

    private var proseContent: NSAttributedString?
    private var cachedHeights: [CGFloat: CGFloat] = [:]

    static func make() -> MarkdownProseNSTextView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)

        let textView = MarkdownProseNSTextView(frame: .zero, textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.usesFontPanel = false
        textView.usesFindBar = false
        // Link runs carry their own color and underline (see `MarkdownProseLayout`).
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        textView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return textView
    }

    // MARK: Content

    func setProseContent(_ content: NSAttributedString) {
        if let proseContent, proseContent === content || proseContent.isEqual(to: content) {
            return
        }
        proseContent = content
        cachedHeights.removeAll()

        // Keep the selection while a streaming segment grows, as long as it still fits.
        let previousSelection = selectedRanges
        textStorage?.setAttributedString(content)
        let length = content.length
        let stillValid = previousSelection
            .map(\.rangeValue)
            .filter { $0.length > 0 && NSMaxRange($0) <= length }
        if !stillValid.isEmpty {
            selectedRanges = stillValid.map { NSValue(range: $0) }
        }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    // MARK: Sizing

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    func fittingSize(forProposedWidth proposedWidth: CGFloat?) -> CGSize {
        guard let proposedWidth, proposedWidth.isFinite, proposedWidth > 0 else {
            // Ideal size: lay out unconstrained and report the longest line.
            let natural = measure(containerWidth: 100_000)
            return CGSize(width: ceil(natural.width), height: ceil(natural.height))
        }
        let width = proposedWidth
        if let cached = cachedHeights[width] {
            return CGSize(width: width, height: cached)
        }
        let height = ceil(measure(containerWidth: width).height)
        if cachedHeights.count > 8 {
            cachedHeights.removeAll()
        }
        cachedHeights[width] = height
        return CGSize(width: width, height: height)
    }

    /// Measures with a second layout manager on the same text storage. The text view owns and
    /// resizes its own container, so resizing that container to probe a proposed width does not stick.
    private func measure(containerWidth: CGFloat) -> CGSize {
        guard let textStorage else {
            return .zero
        }
        let (layoutManager, container) = measuringStack(for: textStorage)
        container.size = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        return layoutManager.usedRect(for: container).size
    }

    private var measuringLayoutManager: NSLayoutManager?

    private func measuringStack(for storage: NSTextStorage) -> (NSLayoutManager, NSTextContainer) {
        if let measuringLayoutManager, let container = measuringLayoutManager.textContainers.first {
            return (measuringLayoutManager, container)
        }
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        measuringLayoutManager = layoutManager
        return (layoutManager, container)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let textContainer, textContainer.size.width != newSize.width {
            textContainer.size = NSSize(width: newSize.width, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    // MARK: Decorations

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else {
            return
        }
        let fullRange = NSRange(location: 0, length: textStorage.length)
        let origin = textContainerOrigin

        drawInlineBackgrounds(in: fullRange, layoutManager: layoutManager, textStorage: textStorage, origin: origin)

        var quoteBounds: [Int: (bar: MarkdownProseQuoteBar, rect: CGRect)] = [:]
        textStorage.enumerateAttribute(.liteGeminiQuoteBars, in: fullRange) { value, range, _ in
            guard let bars = value as? [MarkdownProseQuoteBar], !bars.isEmpty else {
                return
            }
            let lineRect = usedLineRect(for: range, layoutManager: layoutManager, container: textContainer)
            guard !lineRect.isNull else {
                return
            }
            for bar in bars {
                if let existing = quoteBounds[bar.id] {
                    quoteBounds[bar.id] = (bar, existing.rect.union(lineRect))
                } else {
                    quoteBounds[bar.id] = (bar, lineRect)
                }
            }
        }

        let padding = MarkdownProseLayout.quoteVerticalPadding
        for (_, entry) in quoteBounds.sorted(by: { $0.key < $1.key }) {
            let minY = entry.rect.minY + origin.y - padding
            let maxY = entry.rect.maxY + origin.y + padding
            let x = entry.bar.x + origin.x

            let border = NSRect(x: x, y: minY, width: max(0, textContainer.size.width - entry.bar.x), height: maxY - minY)
            let borderPath = NSBezierPath(roundedRect: border.insetBy(dx: 0.25, dy: 0.25), xRadius: 10, yRadius: 10)
            entry.bar.borderColor.setStroke()
            borderPath.lineWidth = LiquidGlassMetrics.hairlineWidth
            borderPath.stroke()

            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: border, xRadius: 10, yRadius: 10).addClip()
            entry.bar.color.setFill()
            let barRect = NSRect(x: x, y: minY, width: MarkdownProseLayout.quoteBarWidth, height: maxY - minY)
            NSBezierPath(roundedRect: barRect, xRadius: barRect.width / 2, yRadius: barRect.width / 2).fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        textStorage.enumerateAttribute(.liteGeminiRule, in: fullRange) { value, range, _ in
            guard let rule = value as? MarkdownProseRule else {
                return
            }
            let lineRect = usedLineRect(for: range, layoutManager: layoutManager, container: textContainer)
            guard !lineRect.isNull else {
                return
            }
            rule.color.setFill()
            NSRect(
                x: rule.x + origin.x,
                y: (lineRect.midY + origin.y).rounded(.down),
                width: max(0, textContainer.size.width - rule.x),
                height: 1
            ).fill()
        }
    }

    /// Draws one rounded pill per line for each `.liteGeminiInlineBackground` run, sized to the run's
    /// font rather than the whole line fragment. A span that wraps gets a pill on each line covering
    /// only its own glyphs; ordinary spaces at the wrap point are left out.
    private func drawInlineBackgrounds(
        in fullRange: NSRange,
        layoutManager: NSLayoutManager,
        textStorage: NSTextStorage,
        origin: NSPoint
    ) {
        let string = textStorage.string as NSString
        textStorage.enumerateAttribute(.liteGeminiInlineBackground, in: fullRange) { value, range, _ in
            guard let background = value as? MarkdownProseInlineBackground else {
                return
            }
            let font = textStorage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
                ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let runGlyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            background.color.setFill()

            layoutManager.enumerateLineFragments(forGlyphRange: runGlyphs) { lineRect, _, container, lineGlyphs, _ in
                let pieceGlyphs = NSIntersectionRange(runGlyphs, lineGlyphs)
                var piece = layoutManager.characterRange(forGlyphRange: pieceGlyphs, actualGlyphRange: nil)
                while piece.length > 0, Self.isWrapSpace(string.character(at: piece.location)) {
                    piece = NSRange(location: piece.location + 1, length: piece.length - 1)
                }
                while piece.length > 0, Self.isWrapSpace(string.character(at: NSMaxRange(piece) - 1)) {
                    piece.length -= 1
                }
                guard piece.length > 0 else {
                    return
                }
                let glyphs = layoutManager.glyphRange(forCharacterRange: piece, actualCharacterRange: nil)
                let bounds = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
                let baseline = lineRect.minY + layoutManager.location(forGlyphAt: glyphs.location).y
                let top = baseline - font.ascender - 2
                let bottom = baseline - font.descender + 2
                let pill = NSRect(
                    x: bounds.minX + origin.x,
                    y: top + origin.y,
                    width: bounds.width,
                    height: bottom - top
                )
                NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
            }
        }
    }

    /// Breakable whitespace a line can wrap at inside a span. The no-break padding is not included.
    private static func isWrapSpace(_ character: unichar) -> Bool {
        character == 0x20 || character == 0x09 || character == 0x0A || character == 0x2028
    }

    private func usedLineRect(for characterRange: NSRange, layoutManager: NSLayoutManager, container: NSTextContainer) -> CGRect {
        let glyphRange = layoutManager.glyphRange(forCharacterRange: characterRange, actualCharacterRange: nil)
        var union = CGRect.null
        layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
            union = union.union(usedRect)
        }
        return union
    }

    // MARK: Selection & Copy

    /// The current selection as pasteboard text (list markers as `- `/`1. `, formulas as `$…$`).
    var selectedCopyText: String {
        guard let textStorage else {
            return ""
        }
        return selectedRanges
            .map(\.rangeValue)
            .filter { $0.length > 0 }
            .map { MarkdownProseLayout.copyText(in: textStorage, range: $0) }
            .joined(separator: "\n")
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.string]
    }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else {
            return false
        }
        let text = selectedCopyText
        guard !text.isEmpty else {
            return false
        }
        return pboard.setString(text, forType: .string)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        // `super` returns once its tracking loop has consumed the mouse-up.
        let endEvent = NSApp.currentEvent ?? event
        for handler in Self.mouseTrackingHandlers.values {
            handler(self, endEvent)
        }
    }

    /// Only one response selection is visible at a time: leaving this view clears its highlight.
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, selectedRange().length > 0 {
            setSelectedRange(NSRange(location: selectedRange().location, length: 0))
        }
        return resigned
    }
}

// MARK: - MarkdownProseSegmentCache

/// Memoizes `MarkdownProseSegment`s per `(turnId, partIndex)` slot, keyed by the parsed content
/// hash and style, so scrolling and hover re-renders reuse the same attributed strings (which also
/// lets `MarkdownProseNSTextView` skip re-layout by identity).
final class MarkdownProseSegmentCache {

    static let shared = MarkdownProseSegmentCache()

    private struct SlotKey: Hashable {
        let turnId: String
        let partIndex: Int
    }

    private struct Entry {
        let contentHash: UInt64
        let source: String
        let style: MarkdownProseStyle
        let segments: [MarkdownProseSegment]
        var lastAccessTick: UInt64
    }

    private let maxEntries: Int
    private var entries: [SlotKey: Entry] = [:]
    private var accessClock: UInt64 = 0

    init(maxEntries: Int = 256) {
        self.maxEntries = max(1, maxEntries)
    }

    func segments(
        for markdown: String,
        turnId: String,
        partIndex: Int,
        style: MarkdownProseStyle,
        blockCache: MarkdownRenderCache
    ) -> [MarkdownProseSegment] {
        let blocks = blockCache.blocks(for: markdown, turnId: turnId, partIndex: partIndex)
        guard !blocks.isEmpty else {
            return []
        }
        let slot = SlotKey(turnId: turnId, partIndex: partIndex)
        let contentHash = blockCache.cachedKey(forTurnId: turnId, partIndex: partIndex)?.contentHash
            ?? IncrementalMarkdownParser.contentHash(for: markdown)
        accessClock &+= 1

        if var entry = entries[slot], entry.contentHash == contentHash, entry.style == style, entry.source == markdown {
            entry.lastAccessTick = accessClock
            entries[slot] = entry
            return entry.segments
        }

        let isDark = style.isDark
        let segments = MarkdownProseLayout.segments(for: blocks, style: style) { latex, fontSize in
            guard let entry = MathRenderCache.shared.renderInline(latex: latex, fontSize: fontSize, isDark: isDark) else {
                return nil
            }
            return MarkdownProseInlineMathImage(image: entry.image, size: entry.size, descent: entry.descent)
        }
        entries[slot] = Entry(contentHash: contentHash, source: markdown, style: style, segments: segments, lastAccessTick: accessClock)
        if entries.count > maxEntries,
           let oldest = entries.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick })?.key {
            entries.removeValue(forKey: oldest)
        }
        return segments
    }
}
