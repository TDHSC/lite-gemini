import AppKit
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - PasteboardClassificationResult

/// Outcome of inspecting clipboard, drag-and-drop, or file-panel items for composer staging.
nonisolated struct PasteboardClassificationResult: Equatable, Sendable {

    /// Parsed files and images ready to append to `ComposerDraftState.stagedAttachments`.
    let attachments: [StagedAttachment]

    /// `true` when at least one dropped or pasted item is a directory, requiring Classic Web Mode.
    let containsDirectory: Bool

    /// `true` when any attachment or directory payload was matched and plain-text paste should be bypassed.
    var hasAttachmentPayload: Bool {
        !attachments.isEmpty || containsDirectory
    }

    init(attachments: [StagedAttachment] = [], containsDirectory: Bool = false) {
        self.attachments = attachments
        self.containsDirectory = containsDirectory
    }
}

// MARK: - PasteboardAttachmentClassifier

/// Pure, testable classifier converting `NSPasteboard` payloads and file URLs into
/// `StagedAttachment` values or folder-fallback signals.
nonisolated enum PasteboardAttachmentClassifier {

    /// Pasteboard types treated as raw clipboard image payloads (e.g., macOS screenshots).
    private static let rawImagePasteboardTypes: [NSPasteboard.PasteboardType] = [
        .png,
        .tiff,
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.gif.identifier),
        NSPasteboard.PasteboardType(UTType.webP.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier)
    ]

    /// Returns `true` when `pasteboard` carries file URLs or raw image data supported by the composer.
    static func canReadSupportedAttachment(from pasteboard: NSPasteboard) -> Bool {
        if !extractFileURLs(from: pasteboard).isEmpty {
            return true
        }
        guard let types = pasteboard.types else {
            return false
        }
        return rawImagePasteboardTypes.contains { types.contains($0) }
    }

    /// Classifies the contents of an `NSPasteboard`, prioritizing file URLs before raw clipboard
    /// image data so Finder file copies never duplicate icon TIFFs as screenshots.
    static func classifyPasteboard(_ pasteboard: NSPasteboard) -> PasteboardClassificationResult {
        let fileURLs = extractFileURLs(from: pasteboard)
        if !fileURLs.isEmpty {
            return classifyFileURLs(fileURLs)
        }

        let imageAttachments = extractRawClipboardImages(from: pasteboard)
        return PasteboardClassificationResult(
            attachments: imageAttachments,
            containsDirectory: false
        )
    }

    /// Classifies an array of local file URLs into staged attachments and directory detections.
    static func classifyFileURLs(_ urls: [URL]) -> PasteboardClassificationResult {
        var attachments: [StagedAttachment] = []
        var containsDirectory = false

        for url in urls where url.isFileURL {
            if isDirectoryURL(url) {
                if let folderAttachment = FolderAttachmentScanner.scanDirectory(url) {
                    attachments.append(folderAttachment)
                } else {
                    containsDirectory = true
                }
                continue
            }

            if let attachment = buildAttachment(fromFileURL: url) {
                attachments.append(attachment)
            }
        }

        return PasteboardClassificationResult(
            attachments: attachments,
            containsDirectory: containsDirectory
        )
    }

    /// Reads image pixel dimensions using `ImageIO`, accounting for EXIF orientation transforms.
    static func imagePixelDimensions(from data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = properties[kCGImagePropertyPixelWidth] as? Int,
              let rawHeight = properties[kCGImagePropertyPixelHeight] as? Int,
              rawWidth > 0,
              rawHeight > 0 else {
            return nil
        }

        // EXIF orientations 5–8 rotate 90°/270°, swapping display width and height.
        if let orientation = properties[kCGImagePropertyOrientation] as? Int,
           (5...8).contains(orientation) {
            return (width: rawHeight, height: rawWidth)
        }
        return (width: rawWidth, height: rawHeight)
    }

    /// Transcodes raw image bytes (such as macOS clipboard `.tiff`) into lossless PNG `Data`.
    static func convertImageDataToPNG(_ data: Data) -> Data? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            let output = NSMutableData()
            if let destination = CGImageDestinationCreateWithData(
                output as CFMutableData,
                UTType.png.identifier as CFString,
                1,
                nil
            ) {
                CGImageDestinationAddImage(destination, cgImage, nil)
                if CGImageDestinationFinalize(destination) {
                    return output as Data
                }
            }
        }

        if let bitmap = NSBitmapImageRep(data: data),
           let pngData = bitmap.representation(using: .png, properties: [:]) {
            return pngData
        }

        return nil
    }

    /// Returns `true` when `url` represents a filesystem directory rather than a regular file.
    static func isDirectoryURL(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        if let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey]),
           let isDirectory = values.isDirectory {
            return isDirectory
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir) {
            return isDir.boolValue
        }
        return url.hasDirectoryPath
    }

    // MARK: - Private Helpers

    private static func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        var collected: [URL] = []

        if let objects = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            for url in objects where url.isFileURL {
                collected.append(url)
            }
        }

        if collected.isEmpty, let items = pasteboard.pasteboardItems {
            for item in items {
                if let urlString = item.string(forType: .fileURL),
                   let url = URL(string: urlString),
                   url.isFileURL {
                    collected.append(url)
                }
            }
        }

        return collected
    }

    private static func extractRawClipboardImages(from pasteboard: NSPasteboard) -> [StagedAttachment] {
        var attachments: [StagedAttachment] = []
        var imageIndex = 0

        let items = pasteboard.pasteboardItems ?? []
        if !items.isEmpty {
            for item in items {
                if let attachment = buildRawImageAttachment(from: item, index: imageIndex) {
                    attachments.append(attachment)
                    imageIndex += 1
                }
            }
        }

        if attachments.isEmpty {
            if let pngData = pasteboard.data(forType: .png), !pngData.isEmpty {
                let dimensions = imagePixelDimensions(from: pngData)
                attachments.append(
                    StagedAttachment(
                        filename: screenshotFilename(forIndex: 0),
                        mimeType: UTType.png.preferredMIMEType ?? "image/png",
                        data: pngData,
                        fileURL: nil,
                        isImage: true,
                        pixelWidth: dimensions?.width,
                        pixelHeight: dimensions?.height
                    )
                )
            } else if let tiffData = pasteboard.data(forType: .tiff),
                      !tiffData.isEmpty,
                      let pngData = convertImageDataToPNG(tiffData) {
                let dimensions = imagePixelDimensions(from: pngData)
                attachments.append(
                    StagedAttachment(
                        filename: screenshotFilename(forIndex: 0),
                        mimeType: UTType.png.preferredMIMEType ?? "image/png",
                        data: pngData,
                        fileURL: nil,
                        isImage: true,
                        pixelWidth: dimensions?.width,
                        pixelHeight: dimensions?.height
                    )
                )
            }
        }

        return attachments
    }

    private static func buildRawImageAttachment(from item: NSPasteboardItem, index: Int) -> StagedAttachment? {
        if let pngData = item.data(forType: .png), !pngData.isEmpty {
            let dimensions = imagePixelDimensions(from: pngData)
            return StagedAttachment(
                filename: screenshotFilename(forIndex: index),
                mimeType: UTType.png.preferredMIMEType ?? "image/png",
                data: pngData,
                fileURL: nil,
                isImage: true,
                pixelWidth: dimensions?.width,
                pixelHeight: dimensions?.height
            )
        }

        if let tiffData = item.data(forType: .tiff),
           !tiffData.isEmpty,
           let pngData = convertImageDataToPNG(tiffData) {
            let dimensions = imagePixelDimensions(from: pngData)
            return StagedAttachment(
                filename: screenshotFilename(forIndex: index),
                mimeType: UTType.png.preferredMIMEType ?? "image/png",
                data: pngData,
                fileURL: nil,
                isImage: true,
                pixelWidth: dimensions?.width,
                pixelHeight: dimensions?.height
            )
        }

        let extraTypes: [(UTType, String)] = [
            (.jpeg, "jpg"),
            (.gif, "gif"),
            (.webP, "webp"),
            (.heic, "heic")
        ]
        for (utType, ext) in extraTypes {
            let pbType = NSPasteboard.PasteboardType(utType.identifier)
            if let rawData = item.data(forType: pbType), !rawData.isEmpty {
                let dimensions = imagePixelDimensions(from: rawData)
                let filename = index == 0 ? "Image.\(ext)" : "Image \(index + 1).\(ext)"
                return StagedAttachment(
                    filename: filename,
                    mimeType: utType.preferredMIMEType ?? "image/\(ext)",
                    data: rawData,
                    fileURL: nil,
                    isImage: true,
                    pixelWidth: dimensions?.width,
                    pixelHeight: dimensions?.height
                )
            }
        }

        return nil
    }

    private static func buildAttachment(fromFileURL url: URL) -> StagedAttachment? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return nil
        }

        let resolvedType: UTType = {
            if let contentType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
                return contentType
            }
            if !url.pathExtension.isEmpty, let byExt = UTType(filenameExtension: url.pathExtension) {
                return byExt
            }
            return .data
        }()

        let isImage = resolvedType.conforms(to: .image)
        let mimeType: String = {
            if let preferred = resolvedType.preferredMIMEType, !preferred.isEmpty {
                return preferred
            }
            if resolvedType.conforms(to: .text) || resolvedType.conforms(to: .sourceCode) {
                return "text/plain"
            }
            return "application/octet-stream"
        }()

        let dimensions = isImage ? imagePixelDimensions(from: data) : nil
        let filename = url.lastPathComponent.isEmpty ? "Attachment" : url.lastPathComponent

        return StagedAttachment(
            filename: filename,
            mimeType: mimeType,
            data: data,
            fileURL: url,
            isImage: isImage,
            pixelWidth: dimensions?.width,
            pixelHeight: dimensions?.height
        )
    }

    private static func screenshotFilename(forIndex index: Int) -> String {
        index == 0 ? "Screenshot.png" : "Screenshot \(index + 1).png"
    }
}

// MARK: - ComposerWrapCalculator

/// Pure hysteresis evaluator deciding whether single-line composer text should expand to a
/// multi-row card without oscillating around the narrow single-row slot width.
nonisolated struct ComposerWrapCalculator: Equatable, Sendable {

    /// Margin subtracted from `singleRowAvailableWidth` before expanding out of `.compactPill`.
    let expandMargin: CGFloat

    /// Larger margin subtracted from `singleRowAvailableWidth` before collapsing back to `.compactPill`.
    let collapseMargin: CGFloat

    /// Default composer hysteresis configuration (`16pt` deadband).
    static let `default` = ComposerWrapCalculator(expandMargin: 4, collapseMargin: 20)

    init(expandMargin: CGFloat = 4, collapseMargin: CGFloat = 20) {
        self.expandMargin = max(0, expandMargin)
        self.collapseMargin = max(collapseMargin, self.expandMargin + 1)
    }

    /// Computes the next wrapped state using an invariant single-row slot width and hysteresis deadband.
    func shouldWrap(
        currentlyWrapped: Bool,
        text: String,
        measuredSingleLineWidth: CGFloat,
        singleRowAvailableWidth: CGFloat
    ) -> Bool {
        if text.isEmpty {
            return false
        }
        if text.contains("\n") || text.contains("\r") {
            return true
        }
        guard singleRowAvailableWidth > 0 else {
            return currentlyWrapped
        }

        let expandThreshold = max(0, singleRowAvailableWidth - expandMargin)
        let collapseThreshold = max(0, singleRowAvailableWidth - collapseMargin)

        if currentlyWrapped {
            return measuredSingleLineWidth >= collapseThreshold
        }
        return measuredSingleLineWidth > expandThreshold
    }

    /// Measures the natural single-line width of `text` rendered in `font` and applies hysteresis.
    func evaluate(
        currentlyWrapped: Bool,
        text: String,
        font: NSFont,
        singleRowAvailableWidth: CGFloat
    ) -> Bool {
        if text.isEmpty {
            return false
        }
        if text.contains("\n") || text.contains("\r") {
            return true
        }
        let width = Self.measureSingleLineWidth(for: text, font: font)
        return shouldWrap(
            currentlyWrapped: currentlyWrapped,
            text: text,
            measuredSingleLineWidth: width,
            singleRowAvailableWidth: singleRowAvailableWidth
        )
    }

    /// Computes the unconstrained single-line rendered width of `text` for a given `NSFont`.
    static func measureSingleLineWidth(for text: String, font: NSFont) -> CGFloat {
        guard !text.isEmpty else {
            return 0
        }
        let size = (text as NSString).size(withAttributes: [.font: font])
        return ceil(size.width)
    }
}

// MARK: - PromptEditorConfiguration

/// Visual and behavioral configuration shared across `ComposerTextView` hosts
/// (Main/Quick `AdaptiveComposerView` and compact `BtwPopoverPanelView`).
@MainActor
struct PromptEditorConfiguration: Equatable {

    let font: NSFont
    let lineSpacing: CGFloat
    let singleLineHeight: CGFloat
    let maxVisibleHeight: CGFloat
    let verticalTextInset: CGFloat
    let tracksScrollFade: Bool
    let tracksSingleRowWrap: Bool
    let supportsAttachmentPasteAndDrop: Bool

    /// Standard 1-to-7 line native composer configuration (`14pt` body, scroll-fade & wrap tracking, attachments).
    static let composer = PromptEditorConfiguration(
        font: .systemFont(ofSize: 14, weight: .regular),
        lineSpacing: 4,
        singleLineHeight: 22,
        maxVisibleHeight: 154,
        verticalTextInset: 2,
        tracksScrollFade: true,
        tracksSingleRowWrap: true,
        supportsAttachmentPasteAndDrop: true
    )

    /// Compact side-question editor configuration used inside `BtwPopoverPanelView`.
    static let btwCompact = PromptEditorConfiguration(
        font: .systemFont(ofSize: 13, weight: .regular),
        lineSpacing: 3,
        singleLineHeight: 20,
        maxVisibleHeight: 80,
        verticalTextInset: 2,
        tracksScrollFade: false,
        tracksSingleRowWrap: false,
        supportsAttachmentPasteAndDrop: false
    )
}

// MARK: - ComposerFocusPolicy

/// Evaluates whether a composer `NSTextView` should claim first responder in its hosting `NSWindow`
/// without stealing focus from modal sheets, child popovers, or other editable text inputs.
enum ComposerFocusPolicy {

    /// Returns `true` when `responder` is an editable text control other than `targetTextView`
    /// (such as `BtwPopoverPanelView`'s editor or `ConversationSearchModalView`'s field editor).
    static func isAnotherEditableTextInput(
        _ responder: NSResponder?,
        excluding targetTextView: NSTextView
    ) -> Bool {
        guard let responder, responder !== targetTextView else {
            return false
        }
        if let textView = responder as? NSTextView {
            return textView.isEditable
        }
        if let textField = responder as? NSTextField {
            return textField.isEditable
        }
        return false
    }

    /// Returns `true` when `window` currently has an active sheet, modal panel, or key child popover
    /// that must retain keyboard focus.
    static func hasBlockingModalOrChildWindow(
        in window: NSWindow,
        modalWindow: NSWindow? = NSApp?.modalWindow
    ) -> Bool {
        if window.attachedSheet != nil {
            return true
        }
        if let modalWindow, modalWindow !== window {
            return true
        }
        if let childWindows = window.childWindows,
           childWindows.contains(where: { $0.isVisible && $0.isKeyWindow }) {
            return true
        }
        return false
    }

    /// Pure, window-server-free focus evaluator shared by runtime focus checks and headless tests.
    nonisolated static func shouldFocus(
        isEditable: Bool,
        isHidden: Bool,
        isWindowMiniaturized: Bool,
        hasBlockingModalOrChild: Bool,
        hasDifferentActiveKeyWindow: Bool,
        forced: Bool,
        allowsAutoFocus: Bool,
        isWindowVisible: Bool,
        isWindowKey: Bool,
        firstResponderIsAnotherEditableInput: Bool
    ) -> Bool {
        guard isEditable, !isHidden else {
            return false
        }
        guard !isWindowMiniaturized else {
            return false
        }
        guard !hasBlockingModalOrChild else {
            return false
        }
        guard !hasDifferentActiveKeyWindow else {
            return false
        }

        if forced {
            return true
        }

        guard allowsAutoFocus, isWindowVisible, isWindowKey else {
            return false
        }
        guard !firstResponderIsAnotherEditableInput else {
            return false
        }
        return true
    }

    /// Evaluates whether `textView` should become first responder in `window`.
    static func shouldFocus(
        textView: NSTextView,
        in window: NSWindow,
        forced: Bool,
        allowsAutoFocus: Bool,
        activeKeyWindow: NSWindow? = NSApp?.keyWindow,
        modalWindow: NSWindow? = NSApp?.modalWindow
    ) -> Bool {
        shouldFocus(
            isEditable: textView.isEditable,
            isHidden: textView.isHiddenOrHasHiddenAncestor,
            isWindowMiniaturized: window.isMiniaturized,
            hasBlockingModalOrChild: hasBlockingModalOrChildWindow(in: window, modalWindow: modalWindow),
            hasDifferentActiveKeyWindow: activeKeyWindow != nil && activeKeyWindow !== window,
            forced: forced,
            allowsAutoFocus: allowsAutoFocus,
            isWindowVisible: window.isVisible,
            isWindowKey: window.isKeyWindow,
            firstResponderIsAnotherEditableInput: isAnotherEditableTextInput(
                window.firstResponder,
                excluding: textView
            )
        )
    }
}

// MARK: - ComposerNSTextView

/// AppKit `NSTextView` subclass powering Lite Gemini's native composer with synchronous CJK IME
/// `hasMarkedText()` routing, `Shift+Return` newlines, empty-composer `↑` edit, `Esc` context
/// cancellation, and clipboard/drag-and-drop attachment interception.
class ComposerNSTextView: NSTextView {

    // MARK: - Callbacks

    /// Invoked when the user presses plain `Return` while no IME composition is active.
    var onSubmit: (() -> Void)?

    /// Invoked when the user presses `↑` in an empty composer while no IME composition is active.
    var onEditLastTurn: (() -> Void)?

    /// Invoked when the user presses `Esc` while no IME composition is active.
    var onCancelContext: (() -> Void)?

    /// Invoked when pasted or dropped files/images are classified into `StagedAttachment` items.
    var onAttachmentsAdded: (([StagedAttachment]) -> Void)?

    /// Invoked when a directory is pasted or dropped onto the composer.
    var onDirectoryDropped: (() -> Void)?

    /// Invoked as a supported attachment drag enters or leaves the text view.
    var onDragTargetingChanged: ((Bool) -> Void)?

    /// Invoked when the text view gains or resigns first-responder focus.
    var onFocusChanged: ((Bool) -> Void)?

    /// Invoked when IME marked-text composition starts, updates, or ends.
    var onMarkedTextChanged: ((Bool) -> Void)?

    /// Invoked when the text view attaches to or detaches from a hosting `NSWindow`.
    var onWindowChanged: ((NSWindow?) -> Void)?

    /// Controls whether clipboard paste and drag-and-drop intercept file/image attachments.
    var allowsAttachmentPasteAndDrop: Bool = true {
        didSet {
            guard allowsAttachmentPasteAndDrop != oldValue else {
                return
            }
            if allowsAttachmentPasteAndDrop {
                registerForDraggedTypes([.fileURL, .png, .tiff, .string])
            } else {
                unregisterDraggedTypes()
            }
        }
    }

    /// Injectable modifier-flags provider allowing deterministic headless `Shift+Return` testing.
    var currentModifierFlagsProvider: () -> NSEvent.ModifierFlags = {
        NSApp?.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
    }

    // MARK: - IME State

    /// Guards nested `setMarkedText` / `insertText` invocations inside `unmarkText()` so intermediate
    /// empty-marked states never flicker before committed text is inserted.
    private var markedTextMutationDepth: Int = 0
    private var lastReportedHasMarkedText: Bool = false

    /// Whether the text view currently displays non-empty IME pre-edit (marked) text.
    var hasVisibleMarkedText: Bool {
        guard hasMarkedText() else {
            return false
        }
        let range = markedRange()
        return range.location != NSNotFound && range.length > 0
    }

    // MARK: - Initialization

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        configureComposerBehavior()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureComposerBehavior()
    }

    private func configureComposerBehavior() {
        isRichText = false
        importsGraphics = false
        allowsImageEditing = false
        allowsUndo = true
        drawsBackground = false
        backgroundColor = .clear
        isHorizontallyResizable = false
        isVerticallyResizable = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        textContainerInset = NSSize(width: 0, height: ComposerTextView.verticalTextInset)
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true

        registerForDraggedTypes([
            .fileURL,
            .png,
            .tiff,
            .string
        ])
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            onFocusChanged?(true)
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onFocusChanged?(false)
            syncMarkedTextStateIfChanged()
        }
        return resigned
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            onFocusChanged?(false)
            syncMarkedTextStateIfChanged()
        }
        onWindowChanged?(window)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedTextMutationDepth += 1
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        markedTextMutationDepth -= 1
        if markedTextMutationDepth == 0 {
            let hasMarked = hasVisibleMarkedText
            lastReportedHasMarkedText = hasMarked
            onMarkedTextChanged?(hasMarked)
        }
    }

    override func unmarkText() {
        markedTextMutationDepth += 1
        super.unmarkText()
        markedTextMutationDepth -= 1
        if markedTextMutationDepth == 0 {
            syncMarkedTextStateIfChanged()
        }
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        markedTextMutationDepth += 1
        super.insertText(string, replacementRange: replacementRange)
        markedTextMutationDepth -= 1
        if markedTextMutationDepth == 0 {
            syncMarkedTextStateIfChanged()
        }
    }

    /// Synchronizes `lastReportedHasMarkedText` and notifies `onMarkedTextChanged` only on transitions.
    func syncMarkedTextStateIfChanged() {
        let hasMarked = hasVisibleMarkedText
        guard hasMarked != lastReportedHasMarkedText else {
            return
        }
        lastReportedHasMarkedText = hasMarked
        onMarkedTextChanged?(hasMarked)
    }

    // MARK: - Key Command & IME Routing

    override func doCommand(by commandSelector: Selector) {
        let composing = hasMarkedText()

        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if composing {
                super.doCommand(by: commandSelector)
                return
            }

            let modifiers = currentModifierFlagsProvider().intersection(.deviceIndependentFlagsMask)
            if modifiers.contains(.shift) || modifiers.contains(.option) {
                insertNewlineIgnoringFieldEditor(nil)
                return
            }

            onSubmit?()
            return
        }

        if commandSelector == #selector(NSResponder.moveUp(_:)) {
            if !composing && string.isEmpty, let onEditLastTurn {
                onEditLastTurn()
                return
            }
            super.doCommand(by: commandSelector)
            return
        }

        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if composing {
                super.doCommand(by: commandSelector)
                return
            }

            onCancelContext?()
            return
        }

        super.doCommand(by: commandSelector)
    }

    // MARK: - Pasteboard Handling

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        // Ensure Cmd+V stays enabled when the clipboard carries only screenshot/image or file payloads.
        if item.action == #selector(paste(_:)),
           isEditable,
           allowsAttachmentPasteAndDrop,
           PasteboardAttachmentClassifier.canReadSupportedAttachment(from: .general) {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any?) {
        handlePaste(from: .general) {
            super.paste(sender)
        }
    }

    /// Processes pasteboard contents, intercepting files/images/directories and falling back to
    /// `fallbackToSuper` for plain text. Returns `true` when attachment payload was intercepted.
    @discardableResult
    func handlePaste(from pasteboard: NSPasteboard, fallbackToSuper: (() -> Void)? = nil) -> Bool {
        guard allowsAttachmentPasteAndDrop else {
            fallbackToSuper?()
            return false
        }
        let result = PasteboardAttachmentClassifier.classifyPasteboard(pasteboard)
        if result.hasAttachmentPayload {
            dispatchClassification(result)
            return true
        }
        fallbackToSuper?()
        return false
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if allowsAttachmentPasteAndDrop,
           PasteboardAttachmentClassifier.canReadSupportedAttachment(from: sender.draggingPasteboard) {
            onDragTargetingChanged?(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if allowsAttachmentPasteAndDrop,
           PasteboardAttachmentClassifier.canReadSupportedAttachment(from: sender.draggingPasteboard) {
            return .copy
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDragTargetingChanged?(false)
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if allowsAttachmentPasteAndDrop,
           PasteboardAttachmentClassifier.canReadSupportedAttachment(from: sender.draggingPasteboard) {
            return true
        }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onDragTargetingChanged?(false)
        if allowsAttachmentPasteAndDrop {
            let result = PasteboardAttachmentClassifier.classifyPasteboard(sender.draggingPasteboard)
            if result.hasAttachmentPayload {
                dispatchClassification(result)
                return true
            }
        }
        return super.performDragOperation(sender)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        onDragTargetingChanged?(false)
        super.concludeDragOperation(sender)
    }

    // MARK: - Private Dispatch

    private func dispatchClassification(_ result: PasteboardClassificationResult) {
        if result.containsDirectory {
            onDirectoryDropped?()
        }
        if !result.attachments.isEmpty {
            onAttachmentsAdded?(result.attachments)
        }
    }
}

// MARK: - ComposerTextView

/// SwiftUI `NSViewRepresentable` wrapping `ComposerNSTextView` inside a borderless `NSScrollView`
/// with configurable line metrics (`PromptEditorConfiguration`), auto-sizing, optional scroll-fade
/// and single-row wrap hysteresis tracking, and programmatic focus triggers.
struct ComposerTextView: NSViewRepresentable {

    // MARK: - Layout Constants

    /// Single-line text editor height for the standard composer (`~22pt`).
    static var singleLineHeight: CGFloat { PromptEditorConfiguration.composer.singleLineHeight }
    /// Maximum visible text editor height before internal vertical scrolling (`7 lines × 22pt`).
    static var maxVisibleHeight: CGFloat { PromptEditorConfiguration.composer.maxVisibleHeight }
    /// Top and bottom text container inset centering a single 14pt line inside `22pt`.
    static var verticalTextInset: CGFloat { PromptEditorConfiguration.composer.verticalTextInset }
    /// Inter-line spacing matching `22pt` vertical cadence across Latin and CJK glyphs.
    static var lineSpacing: CGFloat { PromptEditorConfiguration.composer.lineSpacing }
    /// Native composer body font shared with hysteresis width calculation.
    static var composerFont: NSFont { PromptEditorConfiguration.composer.font }

    // MARK: - Properties

    @Binding var text: String
    @Binding var hasMarkedText: Bool
    @Binding var measuredHeight: CGFloat
    @Binding var wrapsSingleRow: Bool
    @Binding var isScrolledDown: Bool

    let singleRowAvailableWidth: CGFloat
    let focusTrigger: Int
    let isEditable: Bool
    let configuration: PromptEditorConfiguration
    let shouldAutoFocusOnWindowKey: () -> Bool
    let onSubmit: () -> Void
    let onEditLastTurn: (() -> Void)?
    let onCancelContext: () -> Void
    let onAttachmentsAdded: (([StagedAttachment]) -> Void)?
    let onDirectoryDropped: (() -> Void)?
    let onDragTargetingChanged: ((Bool) -> Void)?
    let onFocusChanged: ((Bool) -> Void)?

    init(
        text: Binding<String>,
        hasMarkedText: Binding<Bool> = .constant(false),
        measuredHeight: Binding<CGFloat>,
        wrapsSingleRow: Binding<Bool> = .constant(false),
        isScrolledDown: Binding<Bool> = .constant(false),
        singleRowAvailableWidth: CGFloat = 0,
        focusTrigger: Int,
        isEditable: Bool = true,
        configuration: PromptEditorConfiguration = .composer,
        shouldAutoFocusOnWindowKey: @escaping () -> Bool = { true },
        onSubmit: @escaping () -> Void,
        onEditLastTurn: (() -> Void)? = nil,
        onCancelContext: @escaping () -> Void,
        onAttachmentsAdded: (([StagedAttachment]) -> Void)? = nil,
        onDirectoryDropped: (() -> Void)? = nil,
        onDragTargetingChanged: ((Bool) -> Void)? = nil,
        onFocusChanged: ((Bool) -> Void)? = nil
    ) {
        self._text = text
        self._hasMarkedText = hasMarkedText
        self._measuredHeight = measuredHeight
        self._wrapsSingleRow = wrapsSingleRow
        self._isScrolledDown = isScrolledDown
        self.singleRowAvailableWidth = singleRowAvailableWidth
        self.focusTrigger = focusTrigger
        self.isEditable = isEditable
        self.configuration = configuration
        self.shouldAutoFocusOnWindowKey = shouldAutoFocusOnWindowKey
        self.onSubmit = onSubmit
        self.onEditLastTurn = onEditLastTurn
        self.onCancelContext = onCancelContext
        self.onAttachmentsAdded = onAttachmentsAdded
        self.onDirectoryDropped = onDirectoryDropped
        self.onDragTargetingChanged = onDragTargetingChanged
        self.onFocusChanged = onFocusChanged
    }

    // MARK: - NSViewRepresentable

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.contentView.postsBoundsChangedNotifications = configuration.tracksScrollFade

        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)

        let textContainer = NSTextContainer(
            containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        )
        textContainer.widthTracksTextView = true
        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)

        let textView = ComposerNSTextView(frame: .zero, textContainer: textContainer)
        let coordinator = context.coordinator
        coordinator.isUpdatingFromSwiftUI = true
        defer { coordinator.isUpdatingFromSwiftUI = false }

        textView.delegate = coordinator
        textView.minSize = NSSize(width: 0, height: configuration.singleLineHeight)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 0, height: configuration.verticalTextInset)
        textView.allowsAttachmentPasteAndDrop = configuration.supportsAttachmentPasteAndDrop

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = configuration.lineSpacing

        textView.font = configuration.font
        textView.defaultParagraphStyle = paragraphStyle
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.typingAttributes = [
            .font: configuration.font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle
        ]
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.string = text

        scrollView.documentView = textView

        coordinator.scrollView = scrollView
        coordinator.textView = textView
        coordinator.bindCallbacks(on: textView)
        coordinator.registerScrollObserver(for: scrollView)
        coordinator.handleWindowChanged(textView.window)

        if focusTrigger > 0 {
            coordinator.lastHandledFocusTrigger = focusTrigger
            coordinator.requestFocus()
        }

        coordinator.scheduleMetricsSync()
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        guard let textView = coordinator.textView else {
            return
        }

        coordinator.isUpdatingFromSwiftUI = true
        defer { coordinator.isUpdatingFromSwiftUI = false }

        coordinator.bindCallbacks(on: textView)

        if textView.isEditable != isEditable {
            textView.isEditable = isEditable
        }
        if textView.allowsAttachmentPasteAndDrop != configuration.supportsAttachmentPasteAndDrop {
            textView.allowsAttachmentPasteAndDrop = configuration.supportsAttachmentPasteAndDrop
        }

        // Preserve active IME marked text unless the draft changed externally (send/cancel/edit/Btw).
        let isComposing = textView.hasMarkedText()
        if textView.string != text {
            if !isComposing {
                textView.string = text
                let endLocation = (text as NSString).length
                textView.setSelectedRange(NSRange(location: endLocation, length: 0))
                coordinator.lastReportedText = text
            } else if text != coordinator.lastReportedText {
                textView.unmarkText()
                textView.string = text
                let endLocation = (text as NSString).length
                textView.setSelectedRange(NSRange(location: endLocation, length: 0))
                coordinator.lastReportedText = text
            }
        }

        if focusTrigger != coordinator.lastHandledFocusTrigger {
            coordinator.lastHandledFocusTrigger = focusTrigger
            coordinator.requestFocus()
        }

        coordinator.scheduleMetricsSync()
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        if let textView = coordinator.textView {
            textView.onSubmit = nil
            textView.onEditLastTurn = nil
            textView.onCancelContext = nil
            textView.onAttachmentsAdded = nil
            textView.onDirectoryDropped = nil
            textView.onDragTargetingChanged = nil
            textView.onFocusChanged = nil
            textView.onMarkedTextChanged = nil
            textView.onWindowChanged = nil
        }
        coordinator.unregisterObservers()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {

        var parent: ComposerTextView
        weak var scrollView: NSScrollView?
        weak var textView: ComposerNSTextView?
        var lastHandledFocusTrigger: Int = 0
        var lastReportedText: String
        var isUpdatingFromSwiftUI: Bool = false
        private var pendingFocusRequest: Bool = false
        private var isFocusAttemptScheduled: Bool = false
        private var isMetricsSyncScheduled: Bool = false
        private weak var observedWindow: NSWindow?

        init(parent: ComposerTextView) {
            self.parent = parent
            self.lastReportedText = parent.text
        }

        func bindCallbacks(on textView: ComposerNSTextView) {
            textView.onSubmit = { [weak self] in
                self?.parent.onSubmit()
            }
            textView.onCancelContext = { [weak self] in
                self?.parent.onCancelContext()
            }
            textView.onEditLastTurn = parent.onEditLastTurn == nil ? nil : { [weak self] in
                self?.parent.onEditLastTurn?()
            }
            textView.onAttachmentsAdded = parent.onAttachmentsAdded == nil ? nil : { [weak self] attachments in
                self?.parent.onAttachmentsAdded?(attachments)
            }
            textView.onDirectoryDropped = parent.onDirectoryDropped == nil ? nil : { [weak self] in
                self?.parent.onDirectoryDropped?()
            }
            textView.onDragTargetingChanged = parent.onDragTargetingChanged == nil ? nil : { [weak self] targeted in
                self?.parent.onDragTargetingChanged?(targeted)
            }
            textView.onFocusChanged = parent.onFocusChanged == nil ? nil : { [weak self] focused in
                guard let self else {
                    return
                }
                if self.isUpdatingFromSwiftUI || self.textView?.window == nil {
                    DispatchQueue.main.async { [weak self] in
                        self?.parent.onFocusChanged?(focused)
                    }
                    return
                }
                self.parent.onFocusChanged?(focused)
            }
            textView.onMarkedTextChanged = { [weak self] hasMarked in
                guard let self else {
                    return
                }
                if self.isUpdatingFromSwiftUI || self.textView?.window == nil {
                    self.scheduleMetricsSync()
                    return
                }
                if self.parent.hasMarkedText != hasMarked {
                    self.parent.hasMarkedText = hasMarked
                }
                self.syncMetricsImmediately()
            }
            textView.onWindowChanged = { [weak self] window in
                self?.handleWindowChanged(window)
            }
        }

        func registerScrollObserver(for scrollView: NSScrollView) {
            if parent.configuration.tracksScrollFade {
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(clipViewBoundsDidChange(_:)),
                    name: NSView.boundsDidChangeNotification,
                    object: scrollView.contentView
                )
            }
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(scrollViewFrameDidChange(_:)),
                name: NSView.frameDidChangeNotification,
                object: scrollView
            )
            scrollView.postsFrameChangedNotifications = true
        }

        func unregisterObservers() {
            observedWindow = nil
            NotificationCenter.default.removeObserver(self)
        }

        func handleWindowChanged(_ window: NSWindow?) {
            if observedWindow !== window {
                if let previousWindow = observedWindow {
                    NotificationCenter.default.removeObserver(
                        self,
                        name: NSWindow.didBecomeKeyNotification,
                        object: previousWindow
                    )
                    NotificationCenter.default.removeObserver(
                        self,
                        name: NSWindow.didDeminiaturizeNotification,
                        object: previousWindow
                    )
                }
                observedWindow = window
                if let window {
                    NotificationCenter.default.addObserver(
                        self,
                        selector: #selector(windowDidBecomeKey(_:)),
                        name: NSWindow.didBecomeKeyNotification,
                        object: window
                    )
                    NotificationCenter.default.addObserver(
                        self,
                        selector: #selector(windowDidDeminiaturize(_:)),
                        name: NSWindow.didDeminiaturizeNotification,
                        object: window
                    )
                }
            }

            if window != nil {
                scheduleFocusAttempt()
            }
        }

        func requestFocus() {
            pendingFocusRequest = true
            scheduleFocusAttempt()
        }

        func scheduleFocusAttempt() {
            guard !isFocusAttemptScheduled else {
                return
            }
            isFocusAttemptScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    return
                }
                self.isFocusAttemptScheduled = false
                self.attemptFocusIfReady(forced: self.pendingFocusRequest)
            }
        }

        func attemptFocusIfReady(forced: Bool) {
            guard let textView, let window = textView.window else {
                return
            }

            let allowsAutoFocus = parent.shouldAutoFocusOnWindowKey()
            guard ComposerFocusPolicy.shouldFocus(
                textView: textView,
                in: window,
                forced: forced,
                allowsAutoFocus: allowsAutoFocus
            ) else {
                if forced && ComposerFocusPolicy.hasBlockingModalOrChildWindow(in: window) {
                    pendingFocusRequest = false
                }
                return
            }

            if window.firstResponder !== textView {
                window.makeFirstResponder(textView)
            }

            if window.firstResponder === textView && window.isKeyWindow {
                pendingFocusRequest = false
            }
        }

        // MARK: - NSTextViewDelegate

        func textDidChange(_ notification: Notification) {
            guard !isUpdatingFromSwiftUI, let textView else {
                return
            }

            let updatedText = textView.string
            lastReportedText = updatedText
            if parent.text != updatedText {
                parent.text = updatedText
            }
            let hasMarked = textView.hasVisibleMarkedText
            if parent.hasMarkedText != hasMarked {
                parent.hasMarkedText = hasMarked
            }

            syncMetricsImmediately()
        }

        // MARK: - Notifications

        @objc
        func windowDidBecomeKey(_ notification: Notification) {
            // Focus synchronously so any mouseDown that activated the window still dispatches
            // to its target control or text selection after default composer focus is set.
            attemptFocusIfReady(forced: pendingFocusRequest)
        }

        @objc
        func windowDidDeminiaturize(_ notification: Notification) {
            scheduleFocusAttempt()
        }

        @objc
        func clipViewBoundsDidChange(_ notification: Notification) {
            updateScrollFadeState()
        }

        @objc
        func scrollViewFrameDidChange(_ notification: Notification) {
            scheduleMetricsSync()
        }

        // MARK: - Layout & Scroll Measurement

        func scheduleMetricsSync() {
            guard !isMetricsSyncScheduled else {
                return
            }
            isMetricsSyncScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    return
                }
                self.isMetricsSyncScheduled = false
                self.syncMetricsImmediately()
            }
        }

        private func syncMetricsImmediately() {
            guard let textView, let scrollView else {
                return
            }
            let config = parent.configuration

            let hasMarked = textView.hasVisibleMarkedText
            if parent.hasMarkedText != hasMarked {
                parent.hasMarkedText = hasMarked
            }

            if config.tracksSingleRowWrap {
                let liveText = textView.string
                let nextWrapped = ComposerWrapCalculator.default.evaluate(
                    currentlyWrapped: parent.wrapsSingleRow,
                    text: liveText,
                    font: config.font,
                    singleRowAvailableWidth: parent.singleRowAvailableWidth
                )
                if parent.wrapsSingleRow != nextWrapped {
                    parent.wrapsSingleRow = nextWrapped
                }
            }

            let nextHeight = computeVisibleHeight(for: textView, config: config)
            if abs(parent.measuredHeight - nextHeight) > 0.5 {
                parent.measuredHeight = nextHeight
            }

            if config.tracksScrollFade {
                if nextHeight < config.maxVisibleHeight,
                   scrollView.contentView.bounds.origin.y > 0 {
                    scrollView.contentView.scroll(to: .zero)
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
                updateScrollFadeState()
            }
        }

        private func computeVisibleHeight(
            for textView: ComposerNSTextView,
            config: PromptEditorConfiguration
        ) -> CGFloat {
            guard let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer else {
                return config.singleLineHeight
            }

            let availableContainerWidth = scrollView?.contentSize.width ?? textView.bounds.width
            if availableContainerWidth > 1 {
                if abs(textView.frame.width - availableContainerWidth) > 0.5 {
                    textView.frame.size.width = availableContainerWidth
                }
                if abs(textContainer.containerSize.width - availableContainerWidth) > 0.5 {
                    textContainer.containerSize = NSSize(
                        width: availableContainerWidth,
                        height: CGFloat.greatestFiniteMagnitude
                    )
                }
            }

            layoutManager.ensureLayout(for: textContainer)
            var usedHeight = layoutManager.usedRect(for: textContainer).height
            if usedHeight < 1 {
                usedHeight = layoutManager.defaultLineHeight(for: config.font)
            }

            let extraRect = layoutManager.extraLineFragmentRect
            if extraRect.height > 0 && extraRect.maxY > usedHeight {
                usedHeight = extraRect.maxY
            }

            let rawTotal = ceil(usedHeight + textView.textContainerInset.height * 2)
            return min(
                max(rawTotal, config.singleLineHeight),
                config.maxVisibleHeight
            )
        }

        private func updateScrollFadeState() {
            guard parent.configuration.tracksScrollFade, let scrollView else {
                return
            }
            let scrolledDown = scrollView.contentView.bounds.origin.y > 2
            if parent.isScrolledDown != scrolledDown {
                parent.isScrolledDown = scrolledDown
            }
        }
    }
}
