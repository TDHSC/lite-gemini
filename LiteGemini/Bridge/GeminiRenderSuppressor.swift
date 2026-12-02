import Foundation
import os
import WebKit

/// Manages a toggleable CSS stylesheet (`<style id="lg-native-render-suppressor">`) inside
/// hidden `GeminiSessionEngine` `WKWebView` instances to suppress offscreen paint, animation,
/// and syntax-highlight churn while Native Mode is active.
///
/// Design invariants:
/// - Disables CSS animations, transitions, smooth scrolling, backdrop blurs, and GPU layer
///   promotion hints globally while suppressed.
/// - Applies safe CSS containment (`contain: layout style paint;`) strictly to read-only prose,
///   code blocks, thinking traces, and spinner SVGs — never setting `display: none` or
///   `visibility: hidden` on interactive DOM nodes required by `GeminiActionDriver` or
///   `TemporaryChatController`.
/// - Disabling suppression immediately removes `#lg-native-render-suppressor` from the live
///   document and removes the `.atDocumentStart` user script so Classic Web Mode renders with
///   100% normal computed styles.
@MainActor
final class GeminiRenderSuppressor {

    // MARK: - Constants

    /// DOM `id` assigned to the injected suppression `<style>` element.
    nonisolated static let styleElementId = "lg-native-render-suppressor"

    /// Data attribute tagging `<style>` nodes owned by `GeminiRenderSuppressor`.
    nonisolated static let styleDataAttribute = "data-lg-render-suppressor"

    /// Unique comment marker embedded in the `.atDocumentStart` `WKUserScript` so it can be
    /// cleanly added or removed from `WKUserContentController` without disturbing other scripts.
    private nonisolated static let userScriptMarker = "/* lg-native-render-suppressor-user-script */"

    private static let logger = Logger(subsystem: "io.github.tdhsc.LiteGemini", category: "GeminiBridge")

    // MARK: - Suppression Stylesheet & Scripts

    /// Deduplicated selectors for heavy read-only markdown bodies, syntax-highlighted code blocks,
    /// reasoning traces, and progress-spinner SVGs isolated via CSS containment.
    nonisolated static let paintContainedSelectors: [String] = {
        var ordered: [String] = []
        var seen: Set<String> = []
        let candidates: [String] = [
            "message-content .markdown-main-panel"
        ]
        + GeminiBridgeSelectors.ConversationDOM.modelMessageContent.all
        + [
            "code-block",
            "code-block pre",
            "message-content pre"
        ]
        + GeminiBridgeSelectors.ConversationDOM.modelThoughts.all
        + [
            "mat-progress-spinner svg"
        ]

        for selector in candidates where seen.insert(selector).inserted {
            ordered.append(selector)
        }
        return ordered
    }()

    /// Stylesheet injected into `#lg-native-render-suppressor` when render suppression is active.
    ///
    /// Keeps every interactive composer, overlay, turn-action, temporary-chat, and upload-status
    /// element mounted, visible, focusable, and clickable while eliminating offscreen animation,
    /// transition, smooth-scroll, and syntax-highlight repaint churn.
    nonisolated static let suppressionCSS: String = {
        let containedSelectorList = paintContainedSelectors.joined(separator: ",\n")
        return """
        *, *::before, *::after {
            animation-duration: 0.01ms !important;
            animation-delay: 0s !important;
            animation-iteration-count: 1 !important;
            transition-duration: 0.01ms !important;
            transition-delay: 0s !important;
            scroll-behavior: auto !important;
            will-change: auto !important;
            backdrop-filter: none !important;
            -webkit-backdrop-filter: none !important;
        }

        mat-progress-spinner, mat-progress-spinner *,
        .mdc-circular-progress, .mdc-circular-progress *,
        .gem-shimmer-active, .luma-veil-active {
            animation: none !important;
            transition: none !important;
        }

        \(containedSelectorList) {
            contain: layout style paint !important;
            box-shadow: none !important;
            text-shadow: none !important;
            filter: none !important;
        }
        """
    }()

    /// Shared JS function reconciling `<style id="lg-native-render-suppressor">` across both
    /// `.atDocumentStart` injection and dynamic `setSuppressed(_:in:)` toggles.
    private nonisolated static let reconcileStyleFunctionSource = """
    function reconcileSuppressorStyle(suppressed, styleId, dataAttr, cssText, geminiHost) {
        var currentHost = (window.location && window.location.hostname ? window.location.hostname : '').toLowerCase();
        var currentProto = (window.location && window.location.protocol ? window.location.protocol : '').toLowerCase();
        if (window.opener || (currentHost && currentHost !== geminiHost && currentProto !== 'lgtest:')) {
            suppressed = false;
        }
        window.__lgRenderSuppressorActive = Boolean(suppressed);

        // Ensure `document.visibilityState` stays `'visible'` and `requestAnimationFrame` never stalls
        // when WebKit marks a hidden/occluded (`opacity: 0.001`) or background-Space native-bridge WKWebView
        // as occluded; otherwise WebKit throttles timers to 1Hz and Gemini's prose renderer pauses until
        // `visibilityState === 'visible'`, leaving `isStreaming = true` (`hasStopButton = true`,
        // `prompt-edit-button` disabled, and `<regenerate-button>` unmounted).
        if (suppressed && !window.__lgRAFShimInstalled) {
            window.__lgRAFShimInstalled = true;

            var docProto = typeof Document !== 'undefined' ? Document.prototype : null;
            var origVisibilityDesc = docProto ? Object.getOwnPropertyDescriptor(docProto, 'visibilityState') : null;
            var origHiddenDesc = docProto ? Object.getOwnPropertyDescriptor(docProto, 'hidden') : null;
            var readNativeHidden = function() {
                if (origHiddenDesc && typeof origHiddenDesc.get === 'function') {
                    try { return Boolean(origHiddenDesc.get.call(document)); } catch (_) {}
                }
                return false;
            };

            if (docProto && origVisibilityDesc && origVisibilityDesc.configurable) {
                try {
                    Object.defineProperty(docProto, 'visibilityState', {
                        configurable: true,
                        enumerable: origVisibilityDesc.enumerable,
                        get: function() {
                            if (window.__lgRenderSuppressorActive && this === document) {
                                return 'visible';
                            }
                            return origVisibilityDesc.get ? origVisibilityDesc.get.call(this) : 'visible';
                        }
                    });
                } catch (_) {}
            }
            if (docProto && origHiddenDesc && origHiddenDesc.configurable) {
                try {
                    Object.defineProperty(docProto, 'hidden', {
                        configurable: true,
                        enumerable: origHiddenDesc.enumerable,
                        get: function() {
                            if (window.__lgRenderSuppressorActive && this === document) {
                                return false;
                            }
                            return origHiddenDesc.get ? origHiddenDesc.get.call(this) : false;
                        }
                    });
                } catch (_) {}
            }
            if (typeof document !== 'undefined' && document.addEventListener) {
                document.addEventListener('visibilitychange', function(ev) {
                    if (window.__lgRenderSuppressorActive && readNativeHidden()) {
                        ev.stopImmediatePropagation();
                    }
                }, true);
            }

            var origRAF = typeof window.requestAnimationFrame === 'function'
                ? window.requestAnimationFrame.bind(window)
                : null;
            var origCAF = typeof window.cancelAnimationFrame === 'function'
                ? window.cancelAnimationFrame.bind(window)
                : null;
            var nextShimId = 1;
            var activeRAFHandles = new Map();
            var fastChannel = typeof MessageChannel === 'function' ? new MessageChannel() : null;
            var fastQueue = [];
            if (fastChannel) {
                fastChannel.port1.onmessage = function() {
                    var batch = fastQueue.splice(0, fastQueue.length);
                    var now = typeof performance !== 'undefined' && performance.now ? performance.now() : Date.now();
                    for (var i = 0; i < batch.length; i += 1) {
                        try { batch[i](now); } catch (_) {}
                    }
                };
            }

            window.requestAnimationFrame = function(callback) {
                if (!window.__lgRenderSuppressorActive) {
                    return origRAF
                        ? origRAF(callback)
                        : setTimeout(function() { callback(performance.now()); }, 16);
                }
                var handleId = nextShimId++;
                var settled = false;
                var entry = { rafId: null, timerId: null };
                activeRAFHandles.set(handleId, entry);

                function invoke(timestamp) {
                    if (settled) return;
                    settled = true;
                    activeRAFHandles.delete(handleId);
                    if (entry.rafId !== null && origCAF) {
                        try { origCAF(entry.rafId); } catch (_) {}
                    }
                    if (entry.timerId !== null) {
                        clearTimeout(entry.timerId);
                    }
                    callback(timestamp);
                }

                if (readNativeHidden() && fastChannel) {
                    fastQueue.push(invoke);
                    fastChannel.port2.postMessage(0);
                    return handleId;
                }

                if (origRAF) {
                    entry.rafId = origRAF(invoke);
                }
                entry.timerId = setTimeout(function() {
                    invoke(typeof performance !== 'undefined' && performance.now ? performance.now() : Date.now());
                }, 16);
                return handleId;
            };

            window.cancelAnimationFrame = function(id) {
                var entry = activeRAFHandles.get(id);
                if (entry) {
                    activeRAFHandles.delete(id);
                    if (entry.rafId !== null && origCAF) {
                        try { origCAF(entry.rafId); } catch (_) {}
                    }
                    if (entry.timerId !== null) {
                        clearTimeout(entry.timerId);
                    }
                    return;
                }
                if (origCAF) {
                    try { origCAF(id); } catch (_) {}
                }
            };
        }

        if (!suppressed) {
            var removedCount = 0;
            try {
                var nodes = document.querySelectorAll('#' + styleId + ', style[' + dataAttr + ']');
                for (var i = 0; i < nodes.length; i += 1) {
                    if (nodes[i] && nodes[i].parentNode) {
                        nodes[i].parentNode.removeChild(nodes[i]);
                        removedCount += 1;
                    }
                }
            } catch (_) {
                var fallback = document.getElementById(styleId);
                if (fallback && fallback.parentNode) {
                    fallback.parentNode.removeChild(fallback);
                    removedCount += 1;
                }
            }
            return { active: false, removedCount: removedCount };
        }

        if (!styleId || !cssText) {
            return { active: false, applied: false };
        }

        function ensureStyle() {
            if (!window.__lgRenderSuppressorActive) return false;
            var container = document.head || document.documentElement;
            if (!container) return false;

            var existing = document.getElementById(styleId);
            if (existing) {
                if (existing.textContent !== cssText) {
                    existing.textContent = cssText;
                }
                if (document.head && existing.parentNode !== document.head) {
                    document.head.appendChild(existing);
                }
                return true;
            }

            var style = document.createElement('style');
            style.id = styleId;
            style.setAttribute(dataAttr, 'true');
            style.textContent = cssText;
            container.appendChild(style);
            return true;
        }

        var applied = ensureStyle();
        if (!applied || !document.head) {
            document.addEventListener('DOMContentLoaded', function() {
                ensureStyle();
            }, { once: true });
        }
        return { active: true, applied: applied };
    }
    """

    /// Document-start JavaScript injected into the main frame when suppression is enabled.
    nonisolated static let documentStartScriptSource: String = {
        let config: [String: String] = [
            "styleId": styleElementId,
            "dataAttr": styleDataAttribute,
            "cssText": suppressionCSS,
            "geminiHost": GeminiBridgeSelectors.Endpoints.geminiHost
        ]
        let configJSON: String
        if let data = try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys]),
           let encoded = String(data: data, encoding: .utf8) {
            configJSON = encoded
        } else {
            configJSON = "{}"
        }

        return """
        \(userScriptMarker)
        (function() {
            var CFG = \(configJSON);
            \(reconcileStyleFunctionSource)
            reconcileSuppressorStyle(true, CFG.styleId, CFG.dataAttr, CFG.cssText, CFG.geminiHost);
        })();
        """
    }()

    /// Function body executed via `WKWebView.callAsyncJavaScript` to toggle `#lg-native-render-suppressor`
    /// dynamically without reloading the page.
    private nonisolated static let setSuppressedFunctionBody = """
    \(reconcileStyleFunctionSource)
    return reconcileSuppressorStyle(suppressed, styleId, dataAttr, cssText, geminiHost);
    """

    // MARK: - State

    /// Whether render suppression is currently active.
    private(set) var isSuppressed: Bool

    /// Monotonic counter preventing stale navigation reconciliation tasks from overriding newer toggles.
    private var stateGeneration: UInt64 = 0

    // MARK: - Initialization

    /// Creates a render suppressor controller.
    ///
    /// - Parameter suppressRenderByDefault: Whether suppression begins active (`true` by default
    ///   for hidden Native Mode `WKWebView` instances).
    init(suppressRenderByDefault: Bool = true) {
        self.isSuppressed = suppressRenderByDefault
    }

    // MARK: - WKUserScript Management

    /// Builds the `.atDocumentStart`, main-frame-only `WKUserScript` that installs
    /// `<style id="lg-native-render-suppressor">` prior to initial paint.
    static func makeUserScript() -> WKUserScript {
        WKUserScript(
            source: documentStartScriptSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
    }

    /// Configures `configuration.userContentController` with the initial `.atDocumentStart`
    /// suppressor script when `isSuppressed == true`.
    func configureInitialUserScript(on configuration: WKWebViewConfiguration) {
        syncUserScript(suppressed: isSuppressed, on: configuration.userContentController)
    }

    // MARK: - Dynamic Suppression Control

    /// Enables or disables paint suppression immediately in `webView` and updates its
    /// `WKUserContentController` so future navigations honor the requested state.
    func setSuppressed(_ suppressed: Bool, in webView: WKWebView) async {
        isSuppressed = suppressed
        stateGeneration &+= 1
        let targetGeneration = stateGeneration

        syncUserScript(suppressed: suppressed, on: webView.configuration.userContentController)
        await applyDocumentState(
            suppressed: suppressed,
            in: webView,
            expectedGeneration: targetGeneration
        )
    }

    /// Re-synchronizes the currently loaded document in `webView` with `isSuppressed` after a
    /// navigation commits or finishes.
    func reconcileNavigation(in webView: WKWebView) async {
        let targetState = isSuppressed
        let targetGeneration = stateGeneration

        syncUserScript(suppressed: targetState, on: webView.configuration.userContentController)
        await applyDocumentState(
            suppressed: targetState,
            in: webView,
            expectedGeneration: targetGeneration
        )
    }

    // MARK: - Private Helpers

    private func syncUserScript(
        suppressed: Bool,
        on contentController: WKUserContentController
    ) {
        let existing = contentController.userScripts
        let hasSuppressorScript = existing.contains(where: Self.isSuppressorScript)

        if suppressed {
            if !hasSuppressorScript {
                contentController.addUserScript(Self.makeUserScript())
            }
        } else if hasSuppressorScript {
            let preserved = existing.filter { !Self.isSuppressorScript($0) }
            contentController.removeAllUserScripts()
            for script in preserved {
                contentController.addUserScript(script)
            }
        }
    }

    private func applyDocumentState(
        suppressed: Bool,
        in webView: WKWebView,
        expectedGeneration: UInt64
    ) async {
        guard stateGeneration == expectedGeneration else { return }

        let arguments: [String: Any] = [
            "suppressed": suppressed,
            "styleId": Self.styleElementId,
            "dataAttr": Self.styleDataAttribute,
            "cssText": Self.suppressionCSS,
            "geminiHost": GeminiBridgeSelectors.Endpoints.geminiHost
        ]

        do {
            _ = try await webView.callAsyncJavaScript(
                Self.setSuppressedFunctionBody,
                arguments: arguments,
                in: nil,
                contentWorld: .page
            )
        } catch {
            Self.logger.debug(
                "GeminiRenderSuppressor sync deferred suppressed=\(suppressed, privacy: .public) code=\((error as NSError).code, privacy: .public)"
            )
        }
    }

    private static func isSuppressorScript(_ script: WKUserScript) -> Bool {
        script.source.contains(userScriptMarker)
    }
}
