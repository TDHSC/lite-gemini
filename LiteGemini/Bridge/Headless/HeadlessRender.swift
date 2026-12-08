#if LG_HEADLESS_CLI
import AppKit
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - render

/// Draws `ConversationTimelineView` or `MainTopBarView`, bound to the live headless stores, into a
/// PNG. The view lives in an `NSHostingView` inside a borderless window that is never ordered
/// front, never made key and never shown, so nothing is activated and no focus moves. The bitmap
/// comes from `cacheDisplay(in:to:)`; the top bar uses SwiftUI's `ImageRenderer` instead because
/// `cacheDisplay` cannot see glass content. No screen capture is involved.
///
/// Limits: Liquid Glass (`glassEffect`) renders flat or empty in an unshown view, so a render
/// verifies layout, content, truncation and light/dark colors, not the glass look.
@MainActor
enum HeadlessRenderer {

    static let defaultSize = CGSize(width: 900, height: 700)
    static let topBarDefaultHeight: CGFloat = 80
    static let sizeRange = 40...4000

    /// Counter behind the default `render-<n>.png` names, so repeated renders in one run never
    /// overwrite each other.
    private static var renderCount = 0
    static func nextIndex() -> Int {
        renderCount += 1
        return renderCount
    }

    enum Technique: String {
        /// `NSHostingView` in a never-shown window, `cacheDisplay` into a bitmap. Captures real
        /// SwiftUI/AppKit content (scroll views, lazy stacks, text), but not glass layers.
        case hostingView = "nshostingview"
        /// SwiftUI `ImageRenderer`. Used for the top bar, whose every control sits inside a glass
        /// effect: `cacheDisplay` returns a fully transparent bitmap for it, while `ImageRenderer`
        /// draws the controls. `NSViewRepresentable` parts (the window drag area) appear as
        /// SwiftUI's yellow "prohibited" placeholder, which is expected.
        case imageRenderer = "imagerenderer"
    }

    static func render<Content: View>(
        _ content: Content,
        technique: Technique,
        size: CGSize,
        appearance: NSAppearance,
        background: NSColor,
        settle: Duration = .milliseconds(250)
    ) async throws -> Data {
        // Pin the root to the requested size so a view with a fixed intrinsic height (the top bar)
        // does not shrink the hosting view.
        let pinned = content.frame(width: size.width, height: size.height, alignment: .top)
        let source: CGImage
        switch technique {
        case .hostingView:
            source = try await captureHostingView(pinned, size: size, appearance: appearance, settle: settle)
        case .imageRenderer:
            let renderer = ImageRenderer(content: pinned)
            renderer.scale = 2
            guard let image = renderer.cgImage else {
                throw HeadlessError(.internalError, "ImageRenderer produced no image.")
            }
            source = image
        }

        // Both techniques leave everything SwiftUI did not draw transparent, and SwiftUI
        // backgrounds are not part of a cacheDisplay capture. Composite onto a solid page color so
        // light and dark renders are readable and comparable.
        guard let context = CGContext(
            data: nil, width: source.width, height: source.height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw HeadlessError(.internalError, "Could not allocate the page bitmap.")
        }
        let full = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        context.setFillColor(background.usingColorSpace(.sRGB)?.cgColor ?? background.cgColor)
        context.fill(full)
        context.draw(source, in: full)
        guard let flatImage = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: flatImage).representation(using: .png, properties: [:]) else {
            throw HeadlessError(.internalError, "Could not encode the rendered view as PNG.")
        }
        return png
    }

    private static func captureHostingView<Content: View>(
        _ content: Content,
        size: CGSize,
        appearance: NSAppearance,
        settle: Duration
    ) async throws -> CGImage {
        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance

        // A window is what gives SwiftUI a scale factor, colour space and appearance chain. It is
        // created but never ordered anywhere: no orderFront, no makeKey, no activation.
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.animationBehavior = .none
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }

        // Several layout passes with short waits let @State seeded from GeometryReader (viewport
        // size, scroll metrics) and lazy stacks settle before the bitmap is taken.
        for _ in 0..<3 {
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: settle)
        }
        hosting.displayIfNeeded()

        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            throw HeadlessError(.internalError, "Could not allocate a bitmap for the rendered view.")
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let image = bitmap.cgImage else {
            throw HeadlessError(.internalError, "Could not read the rendered bitmap.")
        }
        return image
    }
}

extension HeadlessCommandDispatcher {

    func render(_ args: HeadlessArgs) async throws -> SmokeJSON {
        let view = try args.requiredString("view")
        guard view == "timeline" || view == "topbar" else {
            throw HeadlessError(.invalidArgs, "'view' must be \"timeline\" or \"topbar\".")
        }
        let appearanceName = try args.string("appearance") ?? "light"
        let appearance: NSAppearance
        let scheme: ColorScheme
        switch appearanceName {
        case "light":
            appearance = NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()
            scheme = .light
        case "dark":
            appearance = NSAppearance(named: .darkAqua) ?? NSAppearance.currentDrawing()
            scheme = .dark
        default:
            throw HeadlessError(.invalidArgs, "'appearance' must be \"light\" or \"dark\".")
        }

        let defaultHeight = view == "topbar" ? HeadlessRenderer.topBarDefaultHeight : HeadlessRenderer.defaultSize.height
        let width = try args.int("width") ?? Int(HeadlessRenderer.defaultSize.width)
        let height = try args.int("height") ?? Int(defaultHeight)
        guard HeadlessRenderer.sizeRange.contains(width), HeadlessRenderer.sizeRange.contains(height) else {
            throw HeadlessError(.invalidArgs, "'width' and 'height' must be between \(HeadlessRenderer.sizeRange.lowerBound) and \(HeadlessRenderer.sizeRange.upperBound) points.")
        }

        // The state the view would draw must exist first; an empty store renders an empty chat.
        try requireBooted()
        // The demo run has no NSApplication and its MainActor jobs do not run on the process's
        // main thread (see HeadlessCLI.run), but NSWindow/NSHostingView must be created on the
        // real main thread under a running application. Hopping threads inside the demo host
        // would be fragile and could not work on a CI runner without a GUI session anyway.
        guard world.options.transport == .live else {
            throw HeadlessError(
                .unsupportedInDemo,
                "'render' needs the live transport: the demo run has no NSApplication (so SwiftUI cannot be hosted on the main thread). Use --transport live to render."
            )
        }

        // Fixed page colors: the hosting view is never composited by WindowServer, so system
        // dynamic colors would resolve against the process appearance.
        let background = scheme == .dark
            ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            : NSColor.white

        let size = CGSize(width: width, height: height)
        let png: Data
        let technique: HeadlessRenderer.Technique
        switch view {
        case "timeline":
            technique = .hostingView
            png = try await HeadlessRenderer.render(
                ConversationTimelineView(store: session)
                    .environment(\.colorScheme, scheme),
                technique: technique,
                size: size,
                appearance: appearance,
                background: background
            )
        default:
            technique = .imageRenderer
            png = try await HeadlessRenderer.render(
                MainTopBarView(workspace: workspace, onAddAccount: {})
                    .environment(\.colorScheme, scheme),
                technique: technique,
                size: size,
                appearance: appearance,
                background: background
            )
        }

        let path: URL
        if let requested = try args.string("path") {
            path = URL(fileURLWithPath: (requested as NSString).expandingTildeInPath)
        } else {
            path = world.runDirectory.appendingPathComponent("render-\(HeadlessRenderer.nextIndex()).png")
        }
        do {
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: path, options: .atomic)
        } catch {
            throw HeadlessError(.io, "Could not write \(path.path): \(error.localizedDescription)")
        }
        // Report the pixel size actually written (Retina backing doubles the point size).
        let rep = NSBitmapImageRep(data: png)
        return .object([
            "path": .string(path.path),
            "width": .int(rep?.pixelsWide ?? width),
            "height": .int(rep?.pixelsHigh ?? height),
            "bytes": .int(png.count),
            "view": .string(view),
            "appearance": .string(appearanceName),
            "technique": .string(technique.rawValue)
        ])
    }
}
#endif
