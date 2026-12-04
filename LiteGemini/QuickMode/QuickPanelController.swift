import AppKit
import Combine
import Foundation
import QuartzCore
import SwiftUI

// MARK: - QuickPanelResizeEdge

/// Perimeter edge or corner handle supporting interactive resizing on Quick Mode's `.expanded` borderless panel.
nonisolated enum QuickPanelResizeEdge: String, CaseIterable, Equatable, Sendable {
    case top
    case bottom
    case left
    case right
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    var adjustsLeft: Bool {
        self == .left || self == .topLeft || self == .bottomLeft
    }

    var adjustsRight: Bool {
        self == .right || self == .topRight || self == .bottomRight
    }

    var adjustsTop: Bool {
        self == .top || self == .topLeft || self == .topRight
    }

    var adjustsBottom: Bool {
        self == .bottom || self == .bottomLeft || self == .bottomRight
    }
}

// MARK: - QuickPanelLayout

/// Pure frame geometry calculator for Quick Mode's floating bar, bottom-anchored upward expansion,
/// and interactive 8-direction mini-window resizing.
nonisolated struct QuickPanelLayout: Equatable, Sendable {

    /// Default width of the initial `.expanded` mini-window and the signed-out gate.
    static let panelWidth: CGFloat = 548
    /// Transparent margin around the `.barOnly` glass pill, on every side. The native glass draws its
    /// own shadow into this margin, and the window clips anything past it, so it must be wide enough
    /// for that shadow to fade out completely; a thinner margin cut the shadow off in a hard-edged,
    /// square-cornered box.
    static let barShadowInset: CGFloat = 32
    /// Width of the `.barOnly` glass pill itself.
    static let barPillWidth: CGFloat = 532
    /// Height of the single-row `.barOnly` glass pill.
    static let minBarPillHeight: CGFloat = 52
    /// Height cap of the `.barOnly` glass pill (multi-line text + attachment tiles).
    static let maxBarPillHeight: CGFloat = 214
    /// Width of the `.barOnly` panel: the pill plus its shadow margin.
    static let barPanelWidth: CGFloat = barPillWidth + barShadowInset * 2
    /// Default compact height of the single-row `.barOnly` panel, shadow margin included.
    static let defaultBarHeight: CGFloat = minBarPillHeight + barShadowInset * 2
    /// Minimum `.barOnly` panel height.
    static let minBarHeight: CGFloat = defaultBarHeight
    /// Maximum `.barOnly` panel height.
    static let maxBarHeight: CGFloat = maxBarPillHeight + barShadowInset * 2

    /// Distance from a phase's frame bottom to the edge that stays put across phase changes: the
    /// composer's bottom. In `.barOnly` that is the pill's shadow margin; in `.expanded` it is the
    /// composer's bottom padding inside the mini-window, so the composer stays in place while the
    /// window grows up around it. The signed-out gate has no composer and anchors on its frame.
    static func anchorInset(for phase: QuickPhase, authState: AuthState) -> CGFloat {
        guard authState != .signedOut else {
            return 0
        }
        switch phase {
        case .barOnly:
            return barShadowInset
        case .expanded:
            return LiquidGlassMetrics.expandedComposerBottomInset
        }
    }
    /// Standard default height of the `.expanded` Quick Mode mini-window.
    static let expandedHeight: CGFloat = 500
    /// Minimum interactive width of the `.expanded` Quick Mode mini-window.
    static let minExpandedWidth: CGFloat = 380
    /// Minimum interactive height of the `.expanded` Quick Mode mini-window.
    static let minExpandedHeight: CGFloat = 320
    /// Compact height used when presenting the signed-out welcome gate inside Quick Mode.
    static let signedOutHeight: CGFloat = 390
    /// Taller height toggled by the green Zoom traffic light in `.expanded` phase.
    static let zoomedHeight: CGFloat = 760
    /// Minimum inset kept between the floating panel and visible screen edges during automatic layout.
    static let screenEdgeMargin: CGFloat = 16
    /// Perimeter hit-test thickness along the four border edges of the `.expanded` panel.
    static let resizeEdgeHitThickness: CGFloat = 5
    /// Corner square hit-test dimension along the four rounded corners of the `.expanded` panel.
    static let resizeCornerHitSize: CGFloat = 12

    /// Default initial size of the `.expanded` Quick Mode mini-window (`548 × 500pt`).
    static var defaultExpandedSize: CGSize {
        CGSize(width: panelWidth, height: expandedHeight)
    }

    /// Clamps an intrinsic composer measurement (pill plus shadow margin) to the `.barOnly` height range.
    static func clampBarHeight(_ rawHeight: CGFloat) -> CGFloat {
        guard rawHeight.isFinite else {
            return defaultBarHeight
        }
        return min(max(ceil(rawHeight), minBarHeight), maxBarHeight)
    }

    /// Clamps a candidate `.expanded` window size to supported bounds inside `visibleFrame`.
    static func clampedExpandedSize(_ size: CGSize, in visibleFrame: CGRect) -> CGSize {
        let maxAvailableWidth = max(360, visibleFrame.width - screenEdgeMargin * 2)
        let minWidth = min(minExpandedWidth, maxAvailableWidth)
        let rawWidth = size.width.isFinite ? size.width : panelWidth
        let resolvedWidth = round(min(max(rawWidth, minWidth), maxAvailableWidth))

        let maxAvailableHeight = max(minBarHeight, visibleFrame.height - screenEdgeMargin * 2)
        let minHeight = min(minExpandedHeight, maxAvailableHeight)
        let rawHeight = size.height.isFinite ? size.height : expandedHeight
        let resolvedHeight = round(min(max(rawHeight, minHeight), maxAvailableHeight))

        return CGSize(width: resolvedWidth, height: resolvedHeight)
    }

    /// Computes the initial centered frame on `visibleFrame`, bottom-anchored so that upward expansion
    /// lands centered comfortably in the active display.
    static func defaultFrame(
        for phase: QuickPhase,
        barHeight: CGFloat = defaultBarHeight,
        expandedSize: CGSize? = nil,
        authState: AuthState = .unknown,
        in visibleFrame: CGRect
    ) -> CGRect {
        let targetSize = resolvedSize(
            for: phase,
            barHeight: barHeight,
            expandedSize: expandedSize,
            authState: authState,
            in: visibleFrame
        )
        let referenceExpandedSize = clampedExpandedSize(expandedSize ?? defaultExpandedSize, in: visibleFrame)

        let originX = clampOriginX(
            round(visibleFrame.midX - targetSize.width / 2),
            width: targetSize.width,
            in: visibleFrame
        )
        // The composer's bottom edge sits at the same place for every phase.
        let idealBottomY = round(visibleFrame.midY - referenceExpandedSize.height / 2)
            - anchorInset(for: phase, authState: authState)
        let originY = clampOriginY(idealBottomY, height: targetSize.height, in: visibleFrame)

        return CGRect(x: originX, y: originY, width: targetSize.width, height: targetSize.height)
    }

    /// Computes the updated frame when transitioning between `.barOnly` and `.expanded` (or resizing
    /// the pre-send composer), preserving both the bottom origin and horizontal center (`midX`) so a
    /// compact `548pt` bar expands symmetrically into any custom `.expanded` width and back without drift.
    ///
    /// `sourceInset` is `anchorInset(for:authState:)` of `currentFrame`'s phase; it defaults to the
    /// target's, so same-phase resizes leave the bottom edge exactly in place. Across phases the
    /// composer's bottom edge is what stays put, so the composer does not jump when the bar expands
    /// into the mini-window and back.
    static func bottomAnchoredFrame(
        from currentFrame: CGRect,
        sourceInset: CGFloat? = nil,
        targetPhase: QuickPhase,
        barHeight: CGFloat,
        expandedSize: CGSize? = nil,
        authState: AuthState = .unknown,
        in visibleFrame: CGRect
    ) -> CGRect {
        let targetSize = resolvedSize(
            for: targetPhase,
            barHeight: barHeight,
            expandedSize: expandedSize,
            authState: authState,
            in: visibleFrame
        )
        let targetInset = anchorInset(for: targetPhase, authState: authState)
        let visibleBottom = currentFrame.origin.y + (sourceInset ?? targetInset)

        let desiredOriginX = round(currentFrame.midX - targetSize.width / 2)
        let originX = clampOriginX(desiredOriginX, width: targetSize.width, in: visibleFrame)
        let originY = clampOriginY(visibleBottom - targetInset, height: targetSize.height, in: visibleFrame)

        return CGRect(x: round(originX), y: round(originY), width: targetSize.width, height: round(targetSize.height))
    }

    /// Restores a previously positioned `.expanded` frame on reopen (`⌥⇧Space`), keeping exact user-dragged
    /// edge placement when the size already matches and the titlebar remains reachable inside `visibleFrame`.
    static func reopenedExpandedFrame(
        from currentFrame: CGRect,
        expandedSize: CGSize?,
        in visibleFrame: CGRect
    ) -> CGRect {
        let targetSize = clampedExpandedSize(expandedSize ?? defaultExpandedSize, in: visibleFrame)
        let sizeMatches = abs(currentFrame.width - targetSize.width) < 1
            && abs(currentFrame.height - targetSize.height) < 1

        guard sizeMatches else {
            return bottomAnchoredFrame(
                from: currentFrame,
                targetPhase: .expanded,
                barHeight: defaultBarHeight,
                expandedSize: targetSize,
                authState: .unknown,
                in: visibleFrame
            )
        }

        let minReachableWidth = min(120, targetSize.width)
        let minOriginX = visibleFrame.minX - targetSize.width + minReachableWidth
        let maxOriginX = visibleFrame.maxX - minReachableWidth
        let originX = round(min(max(currentFrame.origin.x, minOriginX), maxOriginX))

        let maxOriginY = visibleFrame.maxY - targetSize.height
        let minOriginY = min(maxOriginY, visibleFrame.minY - targetSize.height + LiquidGlassMetrics.topBarHeight)
        let originY = round(min(max(currentFrame.origin.y, minOriginY), maxOriginY))

        return CGRect(x: originX, y: originY, width: targetSize.width, height: targetSize.height)
    }

    /// Computes the toggled zoom frame for `.expanded` mode while keeping the bottom edge and horizontal
    /// center anchored inside `visibleFrame`, preserving any custom user width.
    static func zoomedFrame(
        from currentFrame: CGRect,
        isZoomed: Bool,
        expandedSize: CGSize? = nil,
        in visibleFrame: CGRect
    ) -> CGRect {
        let baseSize = clampedExpandedSize(expandedSize ?? defaultExpandedSize, in: visibleFrame)
        let maxAvailableHeight = max(minBarHeight, visibleFrame.height - screenEdgeMargin * 2)
        let standardZoomHeight = min(zoomedHeight, maxAvailableHeight)

        let targetWidth = baseSize.width
        let targetHeight: CGFloat
        if isZoomed {
            targetHeight = (baseSize.height >= standardZoomHeight - 8) ? maxAvailableHeight : standardZoomHeight
        } else {
            targetHeight = baseSize.height
        }

        let desiredOriginX = round(currentFrame.midX - targetWidth / 2)
        let originX = clampOriginX(desiredOriginX, width: targetWidth, in: visibleFrame)
        let originY = clampOriginY(currentFrame.origin.y, height: targetHeight, in: visibleFrame)

        return CGRect(x: round(originX), y: round(originY), width: targetWidth, height: round(targetHeight))
    }

    /// Hit-tests `point` (in non-flipped view coordinates where `minY` is bottom and `maxY` is top)
    /// against the 4 corners and 4 edges of `bounds`.
    static func hitTestResizeEdge(
        at point: CGPoint,
        in bounds: CGRect,
        edgeThickness: CGFloat = resizeEdgeHitThickness,
        cornerSize: CGFloat = resizeCornerHitSize
    ) -> QuickPanelResizeEdge? {
        guard bounds.width > cornerSize * 2,
              bounds.height > cornerSize * 2,
              bounds.contains(point) else {
            return nil
        }

        let leftDist = point.x - bounds.minX
        let rightDist = bounds.maxX - point.x
        let bottomDist = point.y - bounds.minY
        let topDist = bounds.maxY - point.y

        if leftDist <= cornerSize && topDist <= cornerSize {
            return .topLeft
        }
        if rightDist <= cornerSize && topDist <= cornerSize {
            return .topRight
        }
        if leftDist <= cornerSize && bottomDist <= cornerSize {
            return .bottomLeft
        }
        if rightDist <= cornerSize && bottomDist <= cornerSize {
            return .bottomRight
        }
        if leftDist <= edgeThickness {
            return .left
        }
        if rightDist <= edgeThickness {
            return .right
        }
        if topDist <= edgeThickness {
            return .top
        }
        if bottomDist <= edgeThickness {
            return .bottom
        }
        return nil
    }

    /// Computes a live-resized window frame from `initialFrame` and screen-space `delta`, keeping the
    /// opposite edge/corner strictly anchored while clamping minimum size and active screen boundaries.
    static func resizedFrame(
        from initialFrame: CGRect,
        edge: QuickPanelResizeEdge,
        delta: CGVector,
        in visibleFrame: CGRect?
    ) -> CGRect {
        let effectiveMinWidth: CGFloat
        let effectiveMinHeight: CGFloat
        if let visibleFrame {
            effectiveMinWidth = min(minExpandedWidth, max(240, visibleFrame.width))
            effectiveMinHeight = min(minExpandedHeight, max(minBarHeight, visibleFrame.height))
        } else {
            effectiveMinWidth = minExpandedWidth
            effectiveMinHeight = minExpandedHeight
        }

        var originX = round(initialFrame.origin.x)
        var width = round(initialFrame.size.width)

        if edge.adjustsRight {
            var candidateMaxX = initialFrame.maxX + delta.dx
            if let visibleFrame {
                candidateMaxX = min(candidateMaxX, visibleFrame.maxX)
            }
            width = max(effectiveMinWidth, round(candidateMaxX - initialFrame.minX))
            originX = round(initialFrame.minX)
        } else if edge.adjustsLeft {
            var candidateMinX = initialFrame.minX + delta.dx
            if let visibleFrame {
                candidateMinX = max(candidateMinX, visibleFrame.minX)
            }
            width = max(effectiveMinWidth, round(initialFrame.maxX - candidateMinX))
            originX = round(initialFrame.maxX - width)
        }

        var originY = round(initialFrame.origin.y)
        var height = round(initialFrame.size.height)

        if edge.adjustsTop {
            var candidateMaxY = initialFrame.maxY + delta.dy
            if let visibleFrame {
                candidateMaxY = min(candidateMaxY, visibleFrame.maxY)
            }
            height = max(effectiveMinHeight, round(candidateMaxY - initialFrame.minY))
            originY = round(initialFrame.minY)
        } else if edge.adjustsBottom {
            var candidateMinY = initialFrame.minY + delta.dy
            if let visibleFrame {
                candidateMinY = max(candidateMinY, visibleFrame.minY)
            }
            height = max(effectiveMinHeight, round(initialFrame.maxY - candidateMinY))
            originY = round(initialFrame.maxY - height)
        }

        return CGRect(x: originX, y: originY, width: width, height: height)
    }

    // MARK: - Private Geometry Helpers

    private static func resolvedCompactWidth(in visibleFrame: CGRect) -> CGFloat {
        min(panelWidth, max(360, visibleFrame.width - screenEdgeMargin * 2))
    }

    /// The bar's margin is transparent, so it may reach into the screen-edge margin; only the pill
    /// itself is held to the compact width bounds.
    private static func resolvedBarWidth(in visibleFrame: CGRect) -> CGFloat {
        let pillWidth = min(barPillWidth, max(360 - barShadowInset * 2, visibleFrame.width - screenEdgeMargin * 2))
        return pillWidth + barShadowInset * 2
    }

    private static func resolvedSize(
        for phase: QuickPhase,
        barHeight: CGFloat,
        expandedSize: CGSize?,
        authState: AuthState,
        in visibleFrame: CGRect
    ) -> CGSize {
        let maxAvailableHeight = max(minBarHeight, visibleFrame.height - screenEdgeMargin * 2)
        if authState == .signedOut {
            return CGSize(
                width: resolvedCompactWidth(in: visibleFrame),
                height: min(signedOutHeight, maxAvailableHeight)
            )
        }
        switch phase {
        case .barOnly:
            return CGSize(
                width: resolvedBarWidth(in: visibleFrame),
                height: min(clampBarHeight(barHeight), maxAvailableHeight)
            )
        case .expanded:
            return clampedExpandedSize(expandedSize ?? defaultExpandedSize, in: visibleFrame)
        }
    }

    private static func clampOriginX(_ rawX: CGFloat, width: CGFloat, in visibleFrame: CGRect) -> CGFloat {
        let minX = visibleFrame.minX + screenEdgeMargin
        let maxX = max(minX, visibleFrame.maxX - width - screenEdgeMargin)
        return min(max(rawX, minX), maxX)
    }

    private static func clampOriginY(_ rawY: CGFloat, height: CGFloat, in visibleFrame: CGRect) -> CGFloat {
        let minY = visibleFrame.minY + screenEdgeMargin
        let maxY = max(minY, visibleFrame.maxY - height - screenEdgeMargin)
        return min(max(rawY, minY), maxY)
    }
}

// MARK: - QuickFloatingPanel

/// Borderless, transparent, floating non-activating `NSPanel` hosting Quick Mode across all Spaces
/// and fullscreen apps while accepting direct keyboard and CJK IME input.
@MainActor
final class QuickFloatingPanel: NSPanel {

    /// Invoked when the user triggers `Cmd+W` or `performClose(_:)`.
    var onCloseRequested: (@MainActor () -> Void)?

    /// Invoked on `Esc`; returns `true` when Quick Mode consumed the key to dismiss `.barOnly`.
    var onEscapeRequested: (@MainActor () -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Whether a sheet, popover, or open panel child window currently owns focus on behalf of this panel.
    var hasBlockingSheetOrChildWindow: Bool {
        if attachedSheet != nil || NSApp.modalWindow != nil {
            return true
        }
        if let childWindows, childWindows.contains(where: { $0.isVisible || $0.isKeyWindow }) {
            return true
        }
        if NSApp.windows.contains(where: { $0 !== self && ($0 is NSSavePanel) && $0.isVisible }) {
            return true
        }
        if let keyWindow = NSApp.keyWindow,
           keyWindow !== self,
           (keyWindow.parent === self || keyWindow is NSSavePanel) {
            return true
        }
        return false
    }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        animationBehavior = .none
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            onCloseRequested?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func performClose(_ sender: Any?) {
        onCloseRequested?()
    }

    override func close() {
        if let onCloseRequested {
            onCloseRequested()
        } else {
            super.close()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if let textClient = firstResponder as? any NSTextInputClient, textClient.hasMarkedText() {
            super.cancelOperation(sender)
            return
        }
        guard !hasBlockingSheetOrChildWindow else {
            super.cancelOperation(sender)
            return
        }
        if onEscapeRequested?() == true {
            return
        }
        super.cancelOperation(sender)
    }
}

// MARK: - QuickPanelResizeOverlayView

/// Transparent top-layer AppKit view intercepting pointer events strictly along the 4 edges and
/// 4 corners of Quick Mode's `.expanded` borderless panel to drive native macOS frame-resize cursors
/// and jitter-free screen-space window resizing without mutating `NSWindow.StyleMask`.
@MainActor
final class QuickPanelResizeOverlayView: NSView {

    private struct ActiveResizeSession {
        let edge: QuickPanelResizeEdge
        let initialScreenPoint: CGPoint
        let initialWindowFrame: CGRect
        let visibleFrame: CGRect?
    }

    var isResizeEnabled: Bool = false {
        didSet {
            if !isResizeEnabled {
                cancelActiveResizeAndResetCursor()
            }
        }
    }

    var onResizeFrame: (@MainActor (_ newFrame: CGRect, _ isFinished: Bool) -> Void)?

    private var trackingAreaRef: NSTrackingArea?
    private var activeSession: ActiveResizeSession?
    private var isShowingResizeCursor: Bool = false

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        isResizeEnabled
    }

    override func updateTrackingAreas() {
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
        super.updateTrackingAreas()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isResizeEnabled, !isHidden, alphaValue > 0 else {
            return nil
        }
        if activeSession != nil {
            return self
        }
        let localPoint = superview.map { convert(point, from: $0) } ?? point
        guard QuickPanelLayout.hitTestResizeEdge(at: localPoint, in: bounds) != nil else {
            return nil
        }
        return self
    }

    override func mouseEntered(with event: NSEvent) {
        updateHoverCursor(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoverCursor(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        guard activeSession == nil else {
            return
        }
        resetResizeCursorIfNeeded()
    }

    override func cursorUpdate(with event: NSEvent) {
        if let activeSession {
            applyResizeCursor(for: activeSession.edge)
            return
        }
        guard isResizeEnabled else {
            resetResizeCursorIfNeeded()
            super.cursorUpdate(with: event)
            return
        }
        let localPoint = convert(event.locationInWindow, from: nil)
        if let edge = QuickPanelLayout.hitTestResizeEdge(at: localPoint, in: bounds) {
            applyResizeCursor(for: edge)
        } else {
            resetResizeCursorIfNeeded()
            super.cursorUpdate(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isResizeEnabled, let window else {
            super.mouseDown(with: event)
            return
        }
        let localPoint = convert(event.locationInWindow, from: nil)
        guard let edge = QuickPanelLayout.hitTestResizeEdge(at: localPoint, in: bounds) else {
            super.mouseDown(with: event)
            return
        }

        if !window.isKeyWindow {
            window.orderFrontRegardless()
            window.makeKey()
        }

        let visibleFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        activeSession = ActiveResizeSession(
            edge: edge,
            initialScreenPoint: NSEvent.mouseLocation,
            initialWindowFrame: window.frame,
            visibleFrame: visibleFrame
        )
        applyResizeCursor(for: edge)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let session = activeSession else {
            super.mouseDragged(with: event)
            return
        }
        applyResizeCursor(for: session.edge)
        let currentPoint = NSEvent.mouseLocation
        let delta = CGVector(
            dx: currentPoint.x - session.initialScreenPoint.x,
            dy: currentPoint.y - session.initialScreenPoint.y
        )
        let nextFrame = QuickPanelLayout.resizedFrame(
            from: session.initialWindowFrame,
            edge: session.edge,
            delta: delta,
            in: session.visibleFrame
        )
        onResizeFrame?(nextFrame, false)
    }

    override func mouseUp(with event: NSEvent) {
        guard let session = activeSession else {
            super.mouseUp(with: event)
            return
        }
        let currentPoint = NSEvent.mouseLocation
        let delta = CGVector(
            dx: currentPoint.x - session.initialScreenPoint.x,
            dy: currentPoint.y - session.initialScreenPoint.y
        )
        let finalFrame = QuickPanelLayout.resizedFrame(
            from: session.initialWindowFrame,
            edge: session.edge,
            delta: delta,
            in: session.visibleFrame
        )
        activeSession = nil
        onResizeFrame?(finalFrame, true)
        updateHoverCursor(with: event)
    }

    private func updateHoverCursor(with event: NSEvent) {
        if let activeSession {
            applyResizeCursor(for: activeSession.edge)
            return
        }
        guard isResizeEnabled else {
            resetResizeCursorIfNeeded()
            return
        }
        let localPoint = convert(event.locationInWindow, from: nil)
        if let edge = QuickPanelLayout.hitTestResizeEdge(at: localPoint, in: bounds) {
            applyResizeCursor(for: edge)
        } else {
            resetResizeCursorIfNeeded()
        }
    }

    private func applyResizeCursor(for edge: QuickPanelResizeEdge) {
        isShowingResizeCursor = true
        Self.cursor(for: edge).set()
    }

    private func resetResizeCursorIfNeeded() {
        guard isShowingResizeCursor else {
            return
        }
        isShowingResizeCursor = false
        NSCursor.arrow.set()
        if let window, let contentView = window.contentView {
            window.invalidateCursorRects(for: contentView)
        }
    }

    private func cancelActiveResizeAndResetCursor() {
        activeSession = nil
        resetResizeCursorIfNeeded()
    }

    private static func cursor(for edge: QuickPanelResizeEdge) -> NSCursor {
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition = switch edge {
            case .top:
                .top
            case .bottom:
                .bottom
            case .left:
                .left
            case .right:
                .right
            case .topLeft:
                .topLeft
            case .topRight:
                .topRight
            case .bottomLeft:
                .bottomLeft
            case .bottomRight:
                .bottomRight
            }
            return NSCursor.frameResize(position: position, directions: .all)
        } else {
            switch edge {
            case .left, .right:
                return .resizeLeftRight
            case .top, .bottom, .topLeft, .topRight, .bottomLeft, .bottomRight:
                return .resizeUpDown
            }
        }
    }
}

// MARK: - QuickPanelPresenting

/// Window-presentation abstraction allowing `QuickPanelController` to drive a real `QuickFloatingPanel`
/// in production while running 100% headless with a mock presenter in automated harnesses.
@MainActor
protocol QuickPanelPresenting: AnyObject {

    /// Whether the underlying panel is currently visible on screen.
    var isPanelVisible: Bool { get }

    /// Current screen-coordinate frame of the floating panel.
    var panelFrame: CGRect { get }

    /// Visible frame of the display currently hosting the panel, or `nil` when unmounted/headless.
    var panelScreenVisibleFrame: CGRect? { get }

    /// Whether an attached sheet or child popover currently owns focus and should suppress resign-key auto-hide.
    var hasAttachedSheetOrChildPopover: Bool { get }

    /// Whether interactive 8-direction edge/corner resizing is active on the panel.
    var isResizeEnabled: Bool { get set }

    /// Whether clicking non-interactive window background areas can drag the panel.
    var allowsBackgroundWindowDrag: Bool { get set }

    /// Whether the window server draws a shadow around the panel's opaque content.
    var drawsWindowShadow: Bool { get set }

    /// Called when the panel loses key window focus outside any attached sheet or child popover.
    var onResignKey: (@MainActor () -> Void)? { get set }

    /// Called when `Cmd+W` or window close is requested on the panel.
    var onCloseRequested: (@MainActor () -> Void)? { get set }

    /// Called on `Esc`; returns `true` if handled.
    var onEscapeRequested: (@MainActor () -> Bool)? { get set }

    /// Called when the user interactively drags the panel to a new screen origin.
    var onUserMoveFrame: (@MainActor (CGRect) -> Void)? { get set }

    /// Called when the user interactively resizes the panel via an edge or corner handle.
    var onUserResizeFrame: (@MainActor (CGRect) -> Void)? { get set }

    /// Updates the panel's screen frame, optionally animating smoothly.
    func setFrame(_ frame: CGRect, animated: Bool)

    /// Moves the panel to `frame` in one step, then grows its visible area from `sourceRect` (screen
    /// coordinates, the bar's pill) to the whole frame with a Core Animation mask.
    func revealExpansion(
        to frame: CGRect,
        from sourceRect: CGRect,
        sourceCornerRadius: CGFloat,
        targetCornerRadius: CGFloat
    )

    /// Moves the panel to `frame` in one step and fades the new content in.
    func revealCollapse(to frame: CGRect)

    /// Orders the floating panel front and focuses it for keyboard input.
    func showAndFocus()

    /// Hides the floating panel without destroying its hosted SwiftUI view hierarchy.
    func hide()

    /// Miniaturizes the floating panel.
    func minimize()
}

extension QuickPanelPresenting {
    var panelScreenVisibleFrame: CGRect? { nil }
}

// MARK: - AppKitQuickPanelPresenter

/// Production `QuickPanelPresenting` implementation lazily creating and managing `QuickFloatingPanel`.
@MainActor
final class AppKitQuickPanelPresenter: QuickPanelPresenting {

    // MARK: - Properties

    var onResignKey: (@MainActor () -> Void)?
    var onCloseRequested: (@MainActor () -> Void)?
    var onEscapeRequested: (@MainActor () -> Bool)?
    var onUserMoveFrame: (@MainActor (CGRect) -> Void)?
    var onUserResizeFrame: (@MainActor (CGRect) -> Void)?

    var isResizeEnabled: Bool = false {
        didSet {
            resizeOverlayView?.isResizeEnabled = isResizeEnabled
        }
    }

    var allowsBackgroundWindowDrag: Bool = true {
        didSet {
            panel?.isMovableByWindowBackground = allowsBackgroundWindowDrag
        }
    }

    var drawsWindowShadow: Bool = false {
        didSet {
            // A running reveal turns the shadow off and applies this when it ends.
            guard !isRevealing, let panel, panel.hasShadow != drawsWindowShadow else {
                return
            }
            panel.hasShadow = drawsWindowShadow
            panel.invalidateShadow()
        }
    }

    var isPanelVisible: Bool {
        panel?.isVisible ?? false
    }

    var panelFrame: CGRect {
        panel?.frame ?? pendingFrame
    }

    var panelScreenVisibleFrame: CGRect? {
        panel?.screen?.visibleFrame
    }

    var hasAttachedSheetOrChildPopover: Bool {
        panel?.hasBlockingSheetOrChildWindow ?? false
    }

    private let contentViewBuilder: @MainActor () -> NSView
    private let notificationCenter: NotificationCenter
    private let animationDuration: TimeInterval

    private var panel: QuickFloatingPanel?
    private var resizeOverlayView: QuickPanelResizeOverlayView?
    private var pendingFrame: CGRect
    private var resignKeyObserver: (any NSObjectProtocol)?
    private var didMoveObserver: (any NSObjectProtocol)?
    private var programmaticFrameChangeDepth: Int = 0
    private var isInteractivelyResizing: Bool = false
    /// Bumped by every reveal and every frame change that cancels one; a reveal's completion only
    /// cleans up when it is still the latest.
    private var revealGeneration: Int = 0
    private var isRevealing: Bool = false

    private static let revealDuration: CFTimeInterval = 0.3
    /// Strong ease-out: the window is already in place, so the reveal opens fast and settles softly.
    private static let revealTiming = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    private static let collapseFadeDuration: CFTimeInterval = 0.16

    // MARK: - Initialization

    init<Content: View>(
        initialFrame: CGRect = CGRect(x: 0, y: 0, width: QuickPanelLayout.barPanelWidth, height: QuickPanelLayout.defaultBarHeight),
        notificationCenter: NotificationCenter = .default,
        animationDuration: TimeInterval = 0.20,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) {
        self.pendingFrame = initialFrame
        self.notificationCenter = notificationCenter
        self.animationDuration = animationDuration
        self.contentViewBuilder = {
            let hostingView = NSHostingView(rootView: content())
            hostingView.sizingOptions = []
            hostingView.wantsLayer = true
            hostingView.layer?.backgroundColor = NSColor.clear.cgColor
            return hostingView
        }
    }

    isolated deinit {
        if let resignKeyObserver {
            notificationCenter.removeObserver(resignKeyObserver)
        }
        if let didMoveObserver {
            notificationCenter.removeObserver(didMoveObserver)
        }
        panel?.orderOut(nil)
    }

    // MARK: - QuickPanelPresenting

    func setFrame(_ frame: CGRect, animated: Bool) {
        pendingFrame = frame
        guard let panel else {
            return
        }
        cancelReveal()

        if animated {
            programmaticFrameChangeDepth += 1
            NSAnimationContext.runAnimationGroup { context in
                context.duration = animationDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(frame, display: true)
            } completionHandler: { [weak self, weak panel] in
                Task { @MainActor in
                    if let self {
                        self.programmaticFrameChangeDepth = max(0, self.programmaticFrameChangeDepth - 1)
                    }
                    panel?.invalidateShadow()
                }
            }
        } else {
            programmaticFrameChangeDepth += 1
            defer {
                programmaticFrameChangeDepth = max(0, programmaticFrameChangeDepth - 1)
            }
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
        }
    }

    func showAndFocus() {
        // If the app was previously hidden (via `NSApp.hide` or `⌘H`), order out any main windows
        // first and unhide without activating the app so QuickFloatingPanel appears on screen
        // immediately without dragging the main window back up.
        if NSApp.isHidden {
            for mainWindow in WindowVisibility.shared.mainWindows {
                mainWindow.orderOut(nil)
            }
            NSApp.unhideWithoutActivation()
        }

        let panel = ensurePanel()
        if panel.isMiniaturized {
            panel.deminiaturize(nil)
        }
        if panel.frame != pendingFrame {
            programmaticFrameChangeDepth += 1
            panel.setFrame(pendingFrame, display: true)
            programmaticFrameChangeDepth = max(0, programmaticFrameChangeDepth - 1)
        }
        panel.invalidateShadow()
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func hide() {
        cancelReveal()
        panel?.orderOut(nil)
    }

    // MARK: - Phase Reveals

    // Animating the window frame itself (`animator().setFrame`) resized the window on the main thread
    // every frame, and every step re-laid out the whole SwiftUI tree: timeline, glass and composer.
    // It ran while the first send was also busy on the main thread, so frames dropped. The reveals
    // below resize once and lay out once; the motion is a layer animation the render server
    // interpolates on its own, so a busy main thread no longer stalls it. The only extra memory is one
    // `CAShapeLayer`, held only while it runs.

    func revealExpansion(
        to frame: CGRect,
        from sourceRect: CGRect,
        sourceCornerRadius: CGFloat,
        targetCornerRadius: CGFloat
    ) {
        guard let panel, let contentView = panel.contentView, let layer = contentView.layer else {
            setFrame(frame, animated: false)
            return
        }
        pendingFrame = frame
        cancelReveal()
        revealGeneration &+= 1
        let generation = revealGeneration
        isRevealing = true

        let bounds = CGRect(origin: .zero, size: frame.size)
        let startRect = CGRect(
            x: sourceRect.minX - frame.minX,
            y: sourceRect.minY - frame.minY,
            width: sourceRect.width,
            height: sourceRect.height
        ).intersection(bounds)
        let endPath = Self.roundedPath(bounds, cornerRadius: targetCornerRadius)
        let startPath = startRect.isEmpty ? endPath : Self.roundedPath(startRect, cornerRadius: sourceCornerRadius)

        let mask = CAShapeLayer()
        mask.frame = bounds
        mask.path = endPath

        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = startPath
        animation.toValue = endPath
        animation.duration = Self.revealDuration
        animation.timingFunction = Self.revealTiming

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                self?.finishReveal(generation: generation)
            }
        }
        // The window server traces a window shadow from the content's alpha once; it cannot follow
        // the mask, so it stays off until the window is fully revealed.
        panel.hasShadow = false
        layer.mask = mask
        mask.add(animation, forKey: "reveal")
        programmaticFrameChangeDepth += 1
        panel.setFrame(frame, display: false)
        programmaticFrameChangeDepth = max(0, programmaticFrameChangeDepth - 1)
        // Lay SwiftUI out at the final size now, inside this transaction, so the first revealed frame
        // already shows the mini-window's layout.
        contentView.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }

    func revealCollapse(to frame: CGRect) {
        setFrame(frame, animated: false)
        guard let layer = panel?.contentView?.layer else {
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = Self.collapseFadeDuration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "collapseFade")
    }

    private func finishReveal(generation: Int) {
        guard generation == revealGeneration else {
            return
        }
        cancelReveal()
    }

    /// Ends any running reveal at once: drops the mask and restores the window shadow.
    private func cancelReveal() {
        guard isRevealing else {
            return
        }
        isRevealing = false
        revealGeneration &+= 1
        guard let panel else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.contentView?.layer?.mask = nil
        CATransaction.commit()
        panel.hasShadow = drawsWindowShadow
        panel.invalidateShadow()
    }

    private static func roundedPath(_ rect: CGRect, cornerRadius: CGFloat) -> CGPath {
        // CGPath requires 2 * radius <= each side. Keeping the radius above zero keeps both paths'
        // element structure the same, so the path animation interpolates instead of jumping.
        let radius = max(0.5, min(cornerRadius, rect.width / 2, rect.height / 2) - 0.01)
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    func minimize() {
        panel?.miniaturize(nil)
    }

    // MARK: - Private Panel Construction

    private func ensurePanel() -> QuickFloatingPanel {
        if let panel {
            return panel
        }

        let created = QuickFloatingPanel(contentRect: pendingFrame)
        created.isMovableByWindowBackground = allowsBackgroundWindowDrag
        created.hasShadow = drawsWindowShadow

        let containerBounds = NSRect(origin: .zero, size: pendingFrame.size)
        let containerView = NSView(frame: containerBounds)
        containerView.wantsLayer = true
        containerView.layer?.backgroundColor = NSColor.clear.cgColor

        let hostedContent = contentViewBuilder()
        hostedContent.frame = containerBounds
        hostedContent.autoresizingMask = [.width, .height]

        let overlay = QuickPanelResizeOverlayView(frame: containerBounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.isResizeEnabled = isResizeEnabled
        overlay.onResizeFrame = { [weak self] newFrame, isFinished in
            self?.handleInteractiveResize(to: newFrame, isFinished: isFinished)
        }

        containerView.addSubview(hostedContent)
        containerView.addSubview(overlay)
        created.contentView = containerView
        self.resizeOverlayView = overlay

        created.onCloseRequested = { [weak self] in
            self?.onCloseRequested?()
        }
        created.onEscapeRequested = { [weak self] in
            self?.onEscapeRequested?() ?? false
        }

        resignKeyObserver = notificationCenter.addMainActorObserver(
            forName: NSWindow.didResignKeyNotification,
            object: created
        ) { [weak self] in
            self?.handleDidResignKey()
        }

        didMoveObserver = notificationCenter.addMainActorObserver(
            forName: NSWindow.didMoveNotification,
            object: created
        ) { [weak self] in
            self?.handleWindowDidMove()
        }

        self.panel = created
        return created
    }

    private func handleDidResignKey() {
        guard !hasAttachedSheetOrChildPopover else {
            return
        }
        onResignKey?()
    }

    private func handleWindowDidMove() {
        guard programmaticFrameChangeDepth == 0,
              !isInteractivelyResizing,
              let panel else {
            return
        }
        pendingFrame = panel.frame
        onUserMoveFrame?(panel.frame)
    }

    private func handleInteractiveResize(to newFrame: CGRect, isFinished: Bool) {
        isInteractivelyResizing = true
        pendingFrame = newFrame
        if let panel, panel.frame != newFrame {
            panel.setFrame(newFrame, display: true)
        }
        onUserResizeFrame?(newFrame)
        if isFinished {
            isInteractivelyResizing = false
            panel?.invalidateShadow()
        }
    }
}

// MARK: - QuickPanelPresentation

/// The phase the Quick panel's SwiftUI content lays out for.
///
/// `QuickPanelController` sets it in the same step as it resizes the panel. SwiftUI used to read
/// `QuickWorkspaceController.phase` directly, and that changes before the panel controller hears
/// about it (Combine delivers `@Published` changes in willSet), so for a frame or two the content
/// showed the new phase at the old window size.
@MainActor
final class QuickPanelPresentation: ObservableObject {
    @Published fileprivate(set) var isExpanded: Bool

    init(isExpanded: Bool) {
        self.isExpanded = isExpanded
    }
}

// MARK: - QuickPanelController

/// Coordinates `QuickWorkspaceController` state transitions with `QuickPanelPresenting` geometry,
/// session-scoped custom `.expanded` sizing/positioning, bottom-anchored upward expansion animations,
/// resign-key filtering, and `Cmd+W` / `Esc` actions.
@MainActor
final class QuickPanelController {

    // MARK: - Public Dependencies & State

    /// State machine driving Quick Mode's phase, visibility, and lazy session lifecycle.
    let controller: QuickWorkspaceController

    /// Underlying window presenter (`AppKitQuickPanelPresenter` in production, mock in headless tests).
    let presenter: any QuickPanelPresenting

    /// Phase the panel's SwiftUI content lays out for; follows `controller.phase` in step with resizes.
    let presentation: QuickPanelPresentation

    /// Most recent intrinsic height reported by the `.barOnly` composer, shadow margin included.
    private(set) var currentBarHeight: CGFloat = QuickPanelLayout.defaultBarHeight

    /// Session-scoped custom `.expanded` size chosen by interactive edge/corner resizing (`nil` until resized).
    private(set) var customExpandedSize: CGSize?

    /// Whether the `.expanded` mini-window is currently toggled to its taller zoomed height.
    private(set) var isZoomed: Bool = false

    // MARK: - Private Configuration & Reconciliation State

    private let activeScreenVisibleFrame: @MainActor () -> CGRect
    private let animationsEnabled: @MainActor () -> Bool

    private var cancellables: Set<AnyCancellable> = []
    private var hasPositionedPanel: Bool = false
    private var lastAppliedPhase: QuickPhase
    private var lastAppliedVisible: Bool
    private var lastAppliedFocusTrigger: Int
    private var lastAppliedAuthState: AuthState

    // MARK: - Initialization

    /// Creates a `QuickPanelController` with an injectable presenter (for headless test harnesses).
    init(
        controller: QuickWorkspaceController,
        presenter: any QuickPanelPresenting,
        activeScreenVisibleFrame: @escaping @MainActor () -> CGRect = QuickPanelController.defaultActiveScreenVisibleFrame,
        animationsEnabled: @escaping @MainActor () -> Bool = { SettingsManager.shared.windowAnimation }
    ) {
        self.controller = controller
        self.presenter = presenter
        self.presentation = QuickPanelPresentation(isExpanded: controller.phase == .expanded)
        self.activeScreenVisibleFrame = activeScreenVisibleFrame
        self.animationsEnabled = animationsEnabled

        self.lastAppliedPhase = controller.phase
        self.lastAppliedVisible = controller.isVisible
        self.lastAppliedFocusTrigger = controller.focusTrigger
        self.lastAppliedAuthState = controller.authState

        syncPresenterInteractionMode(phase: controller.phase, authState: controller.authState)
        wirePresenterCallbacks()
        observeControllerState()
    }

    /// Convenience production initializer mounting a SwiftUI root view lazily inside `QuickFloatingPanel`.
    convenience init<Content: View>(
        controller: QuickWorkspaceController,
        activeScreenVisibleFrame: @escaping @MainActor () -> CGRect = QuickPanelController.defaultActiveScreenVisibleFrame,
        animationsEnabled: @escaping @MainActor () -> Bool = { SettingsManager.shared.windowAnimation },
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) {
        let presenter = AppKitQuickPanelPresenter(content: content)
        self.init(
            controller: controller,
            presenter: presenter,
            activeScreenVisibleFrame: activeScreenVisibleFrame,
            animationsEnabled: animationsEnabled
        )
    }

    // MARK: - Intrinsic Bar Height & Window Chrome Actions

    /// Updates the compact `.barOnly` height as the adaptive composer grows or shrinks,
    /// keeping the bottom edge anchored cleanly.
    func updateIntrinsicBarHeight(_ rawHeight: CGFloat) {
        let clamped = QuickPanelLayout.clampBarHeight(rawHeight)
        guard abs(clamped - currentBarHeight) > 0.5 else {
            return
        }
        currentBarHeight = clamped

        guard lastAppliedPhase == .barOnly, lastAppliedAuthState != .signedOut else {
            return
        }

        let visibleFrame = resolvedVisibleFrame()
        let baseFrame = hasPositionedPanel
            ? presenter.panelFrame
            : QuickPanelLayout.defaultFrame(
                for: .barOnly,
                barHeight: currentBarHeight,
                expandedSize: customExpandedSize,
                authState: lastAppliedAuthState,
                in: visibleFrame
            )
        let targetFrame = QuickPanelLayout.bottomAnchoredFrame(
            from: baseFrame,
            targetPhase: .barOnly,
            barHeight: currentBarHeight,
            expandedSize: customExpandedSize,
            authState: lastAppliedAuthState,
            in: visibleFrame
        )
        presenter.setFrame(targetFrame, animated: false)
    }

    /// Handles the red Close traffic light button or `Cmd+W`.
    func handleCloseButton() {
        Task { @MainActor [weak self] in
            await self?.controller.closeQuickWindow()
        }
    }

    /// Handles the yellow Minimize traffic light button.
    func handleMinimizeButton() {
        presenter.minimize()
    }

    /// Handles the green Zoom traffic light button or titlebar double-click in `.expanded` phase.
    func handleZoomButton() {
        guard lastAppliedPhase == .expanded,
              lastAppliedAuthState != .signedOut,
              lastAppliedVisible else {
            return
        }
        isZoomed.toggle()
        let visibleFrame = resolvedVisibleFrame()
        let targetFrame = QuickPanelLayout.zoomedFrame(
            from: presenter.panelFrame,
            isZoomed: isZoomed,
            expandedSize: customExpandedSize,
            in: visibleFrame
        )
        presenter.setFrame(targetFrame, animated: animationsEnabled())
    }

    /// Handles the top-right `+` orb button in `.expanded` phase.
    func handleNewQuickChatButton() {
        Task { @MainActor [weak self] in
            await self?.controller.startFreshQuickChatFromPlusButton()
        }
    }

    // MARK: - Default Screen Resolution

    /// Resolves the visible frame of the screen under the user's pointer, falling back to `NSScreen.main`.
    static func defaultActiveScreenVisibleFrame() -> CGRect {
        let mouseLocation = NSEvent.mouseLocation
        if let pointerScreen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return pointerScreen.visibleFrame
        }
        if let mainScreen = NSScreen.main {
            return mainScreen.visibleFrame
        }
        return CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    // MARK: - Private Wiring & State Reconciliation

    private func resolvedVisibleFrame() -> CGRect {
        if hasPositionedPanel,
           let panelScreen = presenter.panelScreenVisibleFrame,
           panelScreen.intersects(presenter.panelFrame) {
            return panelScreen
        }
        return activeScreenVisibleFrame()
    }

    private func syncPresenterInteractionMode(phase: QuickPhase, authState: AuthState) {
        let isSignedOut = (authState == .signedOut)
        presenter.isResizeEnabled = (phase == .expanded && !isSignedOut)
        presenter.allowsBackgroundWindowDrag = (phase == .barOnly && !isSignedOut)
        // The bar's Liquid Glass draws its own shadow into the transparent padding around the pill.
        // A window shadow is traced from the content's alpha, so it outlined that soft shadow as a
        // dark ring offset from the glass, with misshapen corners once the bar grew past one line.
        // The expanded and signed-out windows fill their frame edge to edge, so they keep it.
        presenter.drawsWindowShadow = (phase == .expanded || isSignedOut)
    }

    private func wirePresenterCallbacks() {
        presenter.onResignKey = { [weak self] in
            guard let self, !self.presenter.hasAttachedSheetOrChildPopover else {
                return
            }
            self.controller.handleOutsideFocusLoss()
        }

        presenter.onCloseRequested = { [weak self] in
            self?.handleCloseButton()
        }

        presenter.onEscapeRequested = { [weak self] in
            self?.controller.handleEscapeKey() ?? false
        }

        presenter.onUserMoveFrame = { [weak self] _ in
            self?.hasPositionedPanel = true
        }

        presenter.onUserResizeFrame = { [weak self] newFrame in
            guard let self else {
                return
            }
            self.hasPositionedPanel = true
            if self.lastAppliedPhase == .expanded, self.lastAppliedAuthState != .signedOut {
                self.isZoomed = false
                self.customExpandedSize = newFrame.size
            }
        }
    }

    private func observeControllerState() {
        Publishers.CombineLatest4(
            controller.$phase,
            controller.$isVisible,
            controller.$focusTrigger,
            controller.$authState
        )
        .dropFirst()
        .sink { [weak self] phase, isVisible, focusTrigger, authState in
            self?.reconcile(
                phase: phase,
                isVisible: isVisible,
                focusTrigger: focusTrigger,
                authState: authState
            )
        }
        .store(in: &cancellables)
    }

    private func reconcile(
        phase: QuickPhase,
        isVisible: Bool,
        focusTrigger: Int,
        authState: AuthState
    ) {
        let phaseChanged = phase != lastAppliedPhase
        // Margin of the frame the panel has now, before this pass resizes it for `phase`.
        let previousPhase = lastAppliedPhase
        let previousAuthState = lastAppliedAuthState
        let previousInset = QuickPanelLayout.anchorInset(for: previousPhase, authState: previousAuthState)
        let visibilityChanged = isVisible != lastAppliedVisible
        let focusChanged = focusTrigger != lastAppliedFocusTrigger
        let signedOutChanged = (authState == .signedOut) != (lastAppliedAuthState == .signedOut)

        lastAppliedPhase = phase
        presentation.isExpanded = (phase == .expanded)
        lastAppliedVisible = isVisible
        lastAppliedFocusTrigger = focusTrigger
        lastAppliedAuthState = authState

        syncPresenterInteractionMode(phase: phase, authState: authState)

        if phaseChanged,
           phase == .barOnly,
           let activeSession = controller.activeSessionIfLoaded,
           !activeSession.draft.hasUnsentContent {
            currentBarHeight = QuickPanelLayout.defaultBarHeight
        }

        let visibleFrame = resolvedVisibleFrame()

        if !isVisible {
            if visibilityChanged {
                isZoomed = false
                presenter.hide()
            } else if (phaseChanged || signedOutChanged), hasPositionedPanel {
                isZoomed = false
                let targetFrame = QuickPanelLayout.bottomAnchoredFrame(
                    from: presenter.panelFrame,
                    sourceInset: previousInset,
                    targetPhase: phase,
                    barHeight: currentBarHeight,
                    expandedSize: customExpandedSize,
                    authState: authState,
                    in: visibleFrame
                )
                presenter.setFrame(targetFrame, animated: false)
            }
            return
        }

        // Panel is (or just became) visible.
        if visibilityChanged {
            isZoomed = false
            let targetFrame: CGRect
            if !hasPositionedPanel || !visibleFrame.intersects(presenter.panelFrame) {
                targetFrame = QuickPanelLayout.defaultFrame(
                    for: phase,
                    barHeight: currentBarHeight,
                    expandedSize: customExpandedSize,
                    authState: authState,
                    in: visibleFrame
                )
                hasPositionedPanel = true
            } else if phase == .expanded && authState != .signedOut && !phaseChanged && !signedOutChanged {
                targetFrame = QuickPanelLayout.reopenedExpandedFrame(
                    from: presenter.panelFrame,
                    expandedSize: customExpandedSize,
                    in: visibleFrame
                )
            } else {
                targetFrame = QuickPanelLayout.bottomAnchoredFrame(
                    from: presenter.panelFrame,
                    sourceInset: previousInset,
                    targetPhase: phase,
                    barHeight: currentBarHeight,
                    expandedSize: customExpandedSize,
                    authState: authState,
                    in: visibleFrame
                )
            }
            presenter.setFrame(targetFrame, animated: false)
            presenter.showAndFocus()
            return
        }

        if phaseChanged || signedOutChanged {
            isZoomed = false
            let wasPositioned = hasPositionedPanel
            let baseFrame = wasPositioned
                ? presenter.panelFrame
                : QuickPanelLayout.defaultFrame(
                    for: phase,
                    barHeight: currentBarHeight,
                    expandedSize: customExpandedSize,
                    authState: authState,
                    in: visibleFrame
                )
            hasPositionedPanel = true
            let targetFrame = QuickPanelLayout.bottomAnchoredFrame(
                from: baseFrame,
                sourceInset: wasPositioned ? previousInset : nil,
                targetPhase: phase,
                barHeight: currentBarHeight,
                expandedSize: customExpandedSize,
                authState: authState,
                in: visibleFrame
            )
            let isSignedIn = authState != .signedOut && previousAuthState != .signedOut
            if wasPositioned, isSignedIn, animationsEnabled(), previousPhase == .barOnly, phase == .expanded {
                let pill = baseFrame.insetBy(dx: QuickPanelLayout.barShadowInset, dy: QuickPanelLayout.barShadowInset)
                presenter.revealExpansion(
                    to: targetFrame,
                    from: pill,
                    sourceCornerRadius: min(LiquidGlassMetrics.composerOuterCornerRadius, pill.height / 2),
                    targetCornerRadius: LiquidGlassMetrics.quickExpandedCornerRadius
                )
            } else if wasPositioned, isSignedIn, animationsEnabled(), previousPhase == .expanded, phase == .barOnly {
                presenter.revealCollapse(to: targetFrame)
            } else {
                presenter.setFrame(targetFrame, animated: animationsEnabled())
            }
        }

        if focusChanged {
            presenter.showAndFocus()
        }
    }
}
