import AppKit
import SwiftUI
import WebKit

// MARK: - CanvasPaneTab

/// Active inspection tab inside `CanvasSplitPaneView`.
enum CanvasPaneTab: String, CaseIterable, Identifiable {
    case preview
    case reader
    case source

    var id: String { rawValue }
}

// MARK: - CanvasSplitPaneView

/// Liquid Glass side-by-side workspace pane (or compact narrow-window overlay) displaying
/// Gemini Canvas documents, syntax-highlighted code, sandboxed HTML/SVG live previews,
/// and completed Deep Research reports.
struct CanvasSplitPaneView: View {

    let artifact: ArtifactCardInfo
    var isCompactOverlay: Bool = false
    var onOpenInWebMode: (() -> Void)? = nil
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab: CanvasPaneTab = .reader
    @State private var didInitializeTabForId: String?
    @State private var copyFeedback = CopyFeedbackController(defaultResetDuration: .milliseconds(1500))
    @State private var isHoveringCopy = false

    private var availableTabs: [CanvasPaneTab] {
        if artifact.supportsLiveWebPreview {
            return [.preview, .source]
        }
        if artifact.isCodeWorkspace {
            return [.source]
        }
        return [.reader, .source]
    }

    private var defaultTab: CanvasPaneTab {
        if artifact.supportsLiveWebPreview {
            return .preview
        }
        if artifact.isCodeWorkspace {
            return .source
        }
        return .reader
    }

    private var rawSourceText: String {
        if let content = artifact.unwrappedContent, !content.isEmpty {
            return content
        }
        return artifact.resolvedPreviewMarkup ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            paneHeaderBar

            Rectangle()
                .fill(LiquidGlassColors.subtleHairline)
                .frame(height: LiquidGlassMetrics.hairlineWidth)

            paneBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(
            ZStack {
                WindowBackdropView()
                Color.primary.opacity(colorScheme == .dark ? 0.025 : 0.015)
            }
        )
        .overlay(alignment: .leading) {
            if !isCompactOverlay {
                Rectangle()
                    .fill(LiquidGlassColors.subtleHairline)
                    .frame(width: LiquidGlassMetrics.hairlineWidth)
            }
        }
        .onAppear {
            syncInitialTabIfNeeded()
        }
        .onChange(of: artifact.id) { _, _ in
            syncInitialTabIfNeeded()
        }
        .onDisappear {
            copyFeedback.cancel()
        }
    }

    // MARK: - Header Bar

    private var paneHeaderBar: some View {
        HStack(spacing: 10) {
            if isCompactOverlay {
                GlassIconOrbButton(
                    systemName: "chevron.left",
                    size: 28,
                    iconSize: 12,
                    iconWeight: .semibold,
                    idleOpacity: 0.88,
                    hoverOpacity: 1.0,
                    helpText: String(localized: "Close Canvas"),
                    action: onClose
                )
            }

            Image(systemName: artifact.kind == .deepResearch ? "text.magnifyingglass" : "doc.richtext")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LiquidGlassColors.sendButtonBlue)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(artifact.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let subtitle = artifact.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if availableTabs.count > 1 {
                tabSwitcherCapsule
            }

            LiquidGlassContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button(action: copySource) {
                        HStack(spacing: 4) {
                            Image(systemName: copyFeedback.didCopy ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11, weight: .semibold))
                                .contentTransition(.symbolEffect(.replace))
                                .foregroundStyle(
                                    copyFeedback.didCopy
                                        ? Color.green
                                        : Color.primary.opacity(isHoveringCopy ? 0.96 : 0.84)
                                )
                            if !isCompactOverlay {
                                Text(copyFeedback.didCopy ? "Copied" : "Copy")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color.primary.opacity(isHoveringCopy ? 0.96 : 0.86))
                                    .lineLimit(1)
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, isCompactOverlay ? 8 : 9)
                        .frame(height: 28)
                        .glassCapsule(
                            variant: .clear,
                            tint: isHoveringCopy ? LiquidGlassColors.hoverHighlight : nil,
                            interactive: true
                        )
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(.easeInOut(duration: 0.14)) {
                            isHoveringCopy = hovering
                        }
                    }
                    .help(String(localized: "Copy"))
                    .accessibilityLabel(copyFeedback.didCopy ? Text("Copied") : Text("Copy"))

                    GlassIconOrbButton(
                        systemName: "square.and.arrow.down",
                        size: 28,
                        iconSize: 11.5,
                        iconWeight: .medium,
                        idleOpacity: 0.84,
                        hoverOpacity: 0.98,
                        helpText: String(localized: "Export File…"),
                        action: exportArtifactToFile
                    )

                    if let onOpenInWebMode {
                        GlassIconOrbButton(
                            systemName: "arrow.up.right.square",
                            size: 28,
                            iconSize: 11.5,
                            iconWeight: .medium,
                            idleOpacity: 0.80,
                            hoverOpacity: 0.98,
                            helpText: String(localized: "Open in Web ↗"),
                            action: onOpenInWebMode
                        )
                    }

                    if !isCompactOverlay {
                        GlassIconOrbButton(
                            systemName: "xmark",
                            size: 28,
                            iconSize: 11,
                            iconWeight: .semibold,
                            idleOpacity: 0.68,
                            hoverOpacity: 0.96,
                            helpText: String(localized: "Close"),
                            accessibilityLabelText: String(localized: "Close Canvas"),
                            action: onClose
                        )
                    }
                }
            }
        }
        .padding(.leading, isCompactOverlay ? 80 : 14)
        .padding(.trailing, 14)
        .frame(height: LiquidGlassMetrics.topBarHeight)
        .background {
            if !isCompactOverlay {
                WindowDragArea()
            }
        }
    }

    private var tabSwitcherCapsule: some View {
        HStack(spacing: 2) {
            ForEach(availableTabs) { tab in
                let isSelected = selectedTab == tab
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        selectedTab = tab
                    }
                } label: {
                    Text(tabTitle(for: tab))
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10) : Color.clear)
                        )
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .glassCapsule(variant: .clear, interactive: true)
    }

    private func tabTitle(for tab: CanvasPaneTab) -> LocalizedStringKey {
        switch tab {
        case .preview:
            return "Preview"
        case .reader:
            return "Reader"
        case .source:
            return artifact.isCodeWorkspace || artifact.supportsLiveWebPreview ? "Code" : "Markdown"
        }
    }

    // MARK: - Pane Body

    @ViewBuilder
    private var paneBody: some View {
        switch selectedTab {
        case .preview:
            SandboxedHTMLPreviewView(
                htmlOrSVG: artifact.resolvedPreviewMarkup ?? rawSourceText,
                language: artifact.normalizedLanguage,
                isDark: colorScheme == .dark
            )

        case .reader:
            ScrollView(.vertical, showsIndicators: true) {
                MarkdownContentView(
                    markdown: rawSourceText,
                    turnId: "canvas-\(artifact.id)",
                    partIndex: 0,
                    baseFontSize: 14
                )
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

        case .source:
            ScrollView(.vertical, showsIndicators: true) {
                CodeBlockCardView(
                    language: artifact.normalizedLanguage ?? (artifact.isCodeWorkspace ? nil : "markdown"),
                    code: rawSourceText,
                    isClosed: true
                )
                .padding(16)
            }
        }
    }

    // MARK: - Actions

    private func syncInitialTabIfNeeded() {
        if didInitializeTabForId != artifact.id || !availableTabs.contains(selectedTab) {
            didInitializeTabForId = artifact.id
            selectedTab = defaultTab
        }
    }

    private func copySource() {
        copyFeedback.copy(rawSourceText)
    }

    private func exportArtifactToFile() {
        ConversationDocumentExporter.saveTextPanel(
            defaultFilename: artifact.title,
            fallbackFilename: "Canvas",
            fileExtension: artifact.suggestedFileExtension,
            text: rawSourceText
        )
    }
}

// MARK: - SandboxedHTMLPreviewView

/// Strictly isolated, cookie-free `WKWebView` (`WKWebsiteDataStore.nonPersistent()`) rendering
/// HTML, CSS, JavaScript, and raw SVG Canvas previews locally while blocking external navigations.
struct SandboxedHTMLPreviewView: NSViewRepresentable {

    let htmlOrSVG: String
    let language: String?
    let isDark: Bool
    var passthroughVerticalScroll: Bool = false
    var onContentHeightChange: ((CGFloat) -> Void)? = nil

    private static let sizeHandlerName = "lgSizeReporter"

    func makeCoordinator() -> Coordinator {
        Coordinator(onContentHeightChange: onContentHeightChange)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = SandboxedWebKitPolicy.makeConfiguration(allowsContentJavaScript: true)
        config.userContentController.add(
            WeakSizeScriptMessageHandler(target: context.coordinator),
            name: Self.sizeHandlerName
        )

        let webView: WKWebView = passthroughVerticalScroll
            ? ScrollPassthroughWKWebView(frame: .zero, configuration: config)
            : WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")

        let document = Self.wrapDocument(raw: htmlOrSVG, language: language, isDark: isDark)
        context.coordinator.lastRawContent = htmlOrSVG
        context.coordinator.lastLanguage = language
        context.coordinator.lastIsDark = isDark
        webView.loadHTMLString(document, baseURL: URL(string: "about:blank"))
        return webView
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: sizeHandlerName)
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onContentHeightChange = onContentHeightChange
        if context.coordinator.lastRawContent == htmlOrSVG,
           context.coordinator.lastLanguage == language {
            if context.coordinator.lastIsDark != isDark {
                context.coordinator.lastIsDark = isDark
                let themeToken = isDark ? "dark" : "light"
                webView.evaluateJavaScript(
                    "window.postMessage({ type: 'APPLY_THEME', theme: '\(themeToken)' }, '*');",
                    completionHandler: nil
                )
            }
            return
        }

        let document = Self.wrapDocument(raw: htmlOrSVG, language: language, isDark: isDark)
        context.coordinator.lastRawContent = htmlOrSVG
        context.coordinator.lastLanguage = language
        context.coordinator.lastIsDark = isDark
        webView.loadHTMLString(document, baseURL: URL(string: "about:blank"))
    }

    private static func themeBootstrapScript(isDark: Bool) -> String {
        let initialTheme = isDark ? "\"dark\"" : "\"light\""
        return """
        <style data-lg-surface-harmony="true">
          html, body {
            background: transparent !important;
          }
          :root[data-theme="dark"],
          :root[data-theme="dark"] body {
            --body-bg: transparent !important;
            --lumi-sys-color--surface: rgba(18, 19, 23, 0.56) !important;
            --lumi-sys-color--surface-dim: rgba(18, 19, 23, 0.52) !important;
            --lumi-sys-color--surface-bright: rgba(20, 22, 27, 0.58) !important;
            --lumi-sys-color--surface-container: rgba(18, 19, 23, 0.54) !important;
            --lumi-sys-color--surface-container-high: rgba(28, 30, 36, 0.68) !important;
            --lumi-sys-color--stroke-default: rgba(255, 255, 255, 0.08) !important;
            --surface-dim: rgba(18, 19, 23, 0.52) !important;
            --surface-bright: rgba(20, 22, 27, 0.58) !important;
            --surface-container: rgba(18, 19, 23, 0.54) !important;
            --surface-container-high: rgba(28, 30, 36, 0.68) !important;
            --stroke-default: rgba(255, 255, 255, 0.08) !important;
          }
          :root[data-theme="dark"] .metrics-deck,
          :root[data-theme="dark"] .chart-panel,
          :root[data-theme="dark"] .control-deck {
            border: 0.5px solid rgba(255, 255, 255, 0.08);
          }
          :root[data-theme="dark"] .control-deck button:not(.active):not(.is-active):not(.selected):not([aria-pressed="true"]) {
            background-color: rgba(255, 255, 255, 0.06) !important;
          }
          :root[data-theme="light"],
          :root[data-theme="light"] body {
            --body-bg: transparent !important;
            --lumi-sys-color--surface: rgba(246, 247, 250, 0.72) !important;
            --lumi-sys-color--surface-dim: rgba(243, 245, 249, 0.72) !important;
            --lumi-sys-color--surface-bright: rgba(255, 255, 255, 0.78) !important;
            --lumi-sys-color--surface-container: rgba(244, 246, 250, 0.74) !important;
            --surface-dim: rgba(243, 245, 249, 0.72) !important;
            --surface-bright: rgba(255, 255, 255, 0.78) !important;
          }
          :root[data-theme="light"] .metrics-deck,
          :root[data-theme="light"] .chart-panel,
          :root[data-theme="light"] .control-deck {
            border: 0.5px solid rgba(0, 0, 0, 0.07);
          }
        </style>
        <script data-lg-theme-bridge="true">
        (function() {
          function applyTheme(theme) {
            if (theme !== "dark" && theme !== "light") return;
            var root = document.documentElement;
            if (root) {
              root.dataset.theme = theme;
              root.style.colorScheme = theme;
              root.classList.toggle("dark-theme", theme === "dark");
              root.classList.toggle("light-theme", theme === "light");
            }
            if (document.body) {
              document.body.classList.toggle("dark-theme", theme === "dark");
              document.body.classList.toggle("light-theme", theme === "light");
            }
          }
          // Gemini's template widgets (`<TemplateWidget>`) style `html{height:100%}` and
          // `body{min-height:100%}`, so the body always measures at least the viewport. Feeding that
          // back into the frame height grows the frame on every resize, up to the native cap, and
          // leaves a large empty area under the widget. Those widgets post their own content height as
          // `{type: "widget-resize", height}` to `window.parent` (which is this window here); once one
          // arrives it is the only height reported.
          var widgetReportsOwnHeight = false;
          function postHeight(h) {
            if (h > 40 && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.lgSizeReporter) {
              window.webkit.messageHandlers.lgSizeReporter.postMessage(h);
            }
          }
          function reportHeight() {
            if (widgetReportsOwnHeight) return;
            try {
              var b = document.body;
              var d = document.documentElement;
              var h = Math.ceil(Math.max(
                b ? b.scrollHeight : 0,
                b ? b.offsetHeight : 0,
                d ? d.offsetHeight : 0
              ));
              postHeight(h);
            } catch (_) {}
          }
          applyTheme(\(initialTheme));
          window.addEventListener("DOMContentLoaded", function() {
            var current = (document.documentElement && document.documentElement.dataset.theme) || \(initialTheme);
            applyTheme(current);
            reportHeight();
            if (typeof ResizeObserver === "function" && document.body) {
              new ResizeObserver(reportHeight).observe(document.body);
            }
          }, { once: true });
          window.addEventListener("load", function() {
            reportHeight();
            setTimeout(reportHeight, 260);
            setTimeout(reportHeight, 820);
          });
          window.addEventListener("message", function(event) {
            var data = event.data;
            if (typeof data === "string" && (data === "dark" || data === "light")) {
              applyTheme(data);
              return;
            }
            if (data && typeof data === "object" && data.type === "widget-resize"
                && typeof data.height === "number" && isFinite(data.height)) {
              widgetReportsOwnHeight = true;
              postHeight(Math.ceil(data.height));
              return;
            }
            if (data && typeof data === "object" && (data.type === "APPLY_THEME" || data.type === "theme-change" || data.type === "theme")) {
              applyTheme(data.theme || data.mode || (data.dark === true ? "dark" : data.dark === false ? "light" : ""));
            }
          });
        })();
        </script>
        """
    }

    private static func wrapDocument(raw: String, language: String?, isDark: Bool) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let themeScript = themeBootstrapScript(isDark: isDark)

        if lower.hasPrefix("<!doctype html") || lower.hasPrefix("<html") {
            if let headRange = raw.range(of: #"<head(\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) {
                var injected = raw
                injected.insert(contentsOf: "\n\(themeScript)\n", at: headRange.upperBound)
                return injected
            }
            if let htmlRange = raw.range(of: #"<html(\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) {
                var injected = raw
                injected.insert(contentsOf: "\n<head>\(themeScript)</head>\n", at: htmlRange.upperBound)
                return injected
            }
            return "<head>\(themeScript)</head>\n\(raw)"
        }

        let bg = isDark ? "#16171a" : "#ffffff"
        let fg = isDark ? "#eceef2" : "#181a1f"
        let themeToken = isDark ? "dark" : "light"
        let isSVG = language == "svg" || lower.hasPrefix("<svg")

        if isSVG {
            return """
            <!DOCTYPE html>
            <html data-theme="\(themeToken)" style="color-scheme: \(themeToken);">
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            \(themeScript)
            <style>
              html, body {
                margin: 0; padding: 16px; min-height: 100%;
                background: \(bg); color: \(fg);
                display: flex; align-items: center; justify-content: center;
                box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, sans-serif;
              }
              svg { max-width: 100%; height: auto; }
            </style>
            </head>
            <body>\(raw)</body>
            </html>
            """
        }

        return """
        <!DOCTYPE html>
        <html data-theme="\(themeToken)" style="color-scheme: \(themeToken);">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        \(themeScript)
        <style>
          html, body {
            margin: 0; padding: 16px;
            background: \(bg); color: \(fg);
            font-family: -apple-system, BlinkMacSystemFont, sans-serif;
          }
        </style>
        </head>
        <body>\(raw)</body>
        </html>
        """
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {

        var lastRawContent: String = ""
        var lastLanguage: String?
        var lastIsDark: Bool = false
        var onContentHeightChange: ((CGFloat) -> Void)?

        init(onContentHeightChange: ((CGFloat) -> Void)?) {
            self.onContentHeightChange = onContentHeightChange
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            if let number = message.body as? NSNumber {
                let height = CGFloat(number.doubleValue)
                if height > 40 {
                    onContentHeightChange?(height)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(
                SandboxedWebKitPolicy.navigationPolicy(
                    for: navigationAction,
                    allowedSchemes: SandboxedWebKitPolicy.interactivePreviewAllowedSchemes,
                    openExternalLinksInBrowser: true
                )
            )
        }
    }
}

private final class WeakSizeScriptMessageHandler: NSObject, WKScriptMessageHandler {

    weak var target: SandboxedHTMLPreviewView.Coordinator?

    init(target: SandboxedHTMLPreviewView.Coordinator) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

private final class ScrollPassthroughWKWebView: WKWebView {

    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}
