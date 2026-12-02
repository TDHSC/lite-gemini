import AppKit
import SwiftUI

/// Native NSView that enables dragging the window from the seamless top titlebar band
/// and supports standard macOS double-click to zoom.
struct WindowDragArea: NSViewRepresentable {

    /// When `true` (used by borderless non-activating panels such as Quick Mode), initiates
    /// WindowServer dragging explicitly via `NSWindow.performDrag(with:)` on mouse drag and
    /// accepts first-mouse events without requiring prior app activation.
    var usesExplicitWindowDrag: Bool = false

    /// Optional custom double-click action; falls back to `window?.performZoom(nil)` when `nil`.
    var onDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> DraggableTitleBarView {
        let view = DraggableTitleBarView()
        view.usesExplicitWindowDrag = usesExplicitWindowDrag
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: DraggableTitleBarView, context: Context) {
        nsView.usesExplicitWindowDrag = usesExplicitWindowDrag
        nsView.onDoubleClick = onDoubleClick
    }

    final class DraggableTitleBarView: NSView {
        var usesExplicitWindowDrag: Bool = false
        var onDoubleClick: (() -> Void)?
        private var pendingDragMouseDownEvent: NSEvent?

        override var mouseDownCanMoveWindow: Bool { true }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            usesExplicitWindowDrag
        }

        override func mouseDown(with event: NSEvent) {
            guard usesExplicitWindowDrag else {
                super.mouseDown(with: event)
                return
            }
            guard let window else {
                return
            }

            if !window.isKeyWindow {
                window.orderFrontRegardless()
                window.makeKey()
            }

            if event.clickCount == 2 {
                pendingDragMouseDownEvent = nil
                triggerDoubleClick(in: window)
                return
            }

            pendingDragMouseDownEvent = event
        }

        override func mouseDragged(with event: NSEvent) {
            guard usesExplicitWindowDrag else {
                super.mouseDragged(with: event)
                return
            }
            if let downEvent = pendingDragMouseDownEvent {
                pendingDragMouseDownEvent = nil
                window?.performDrag(with: downEvent)
            }
        }

        override func mouseUp(with event: NSEvent) {
            if usesExplicitWindowDrag {
                pendingDragMouseDownEvent = nil
                return
            }
            super.mouseUp(with: event)
            if event.clickCount == 2, let window {
                triggerDoubleClick(in: window)
            }
        }

        private func triggerDoubleClick(in window: NSWindow) {
            if let onDoubleClick {
                onDoubleClick()
            } else {
                window.performZoom(nil)
            }
        }
    }
}
