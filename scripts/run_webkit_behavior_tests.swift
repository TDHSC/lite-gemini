import AppKit
import Foundation
import WebKit

// MARK: - Minimal Compile-Time Shims (Keeps swiftc Independent of SwiftUI Views & SPM Packages)

enum AppDelegate {
    static let geminiSurfaceNSColor = NSColor.windowBackgroundColor
}

@MainActor
final class SettingsManager {
    static let shared = SettingsManager()
    var userAgent: String = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
}

@MainActor
final class AuthenticatedImageLoader {
    static let shared = AuthenticatedImageLoader()

    func fetchData(
        from url: URL,
        cookieStore: WKHTTPCookieStore = WKWebsiteDataStore.default().httpCookieStore
    ) async throws -> Data {
        _ = (url, cookieStore)
        throw URLError(.unsupportedURL)
    }
}

nonisolated struct ComposerQuoteBannerItem: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    let quotedText: String
    let turnId: String?

    init(
        id: UUID = UUID(),
        quotedText: String,
        turnId: String? = nil
    ) {
        self.id = id
        self.quotedText = BtwPromptBuilder.normalizeQuoteText(quotedText)
        self.turnId = turnId
    }
}

@MainActor
enum ConversationDocumentExporter {
    nonisolated static func formatConversationMarkdown(
        title: String,
        conversationId: String?,
        turns: [ChatTurn]
    ) -> String {
        _ = (title, conversationId, turns)
        return ""
    }

    nonisolated static func formatTurnMarkdown(
        title: String,
        turn: ChatTurn
    ) -> String {
        _ = (title, turn)
        return ""
    }

    static func saveMarkdownPanel(defaultFilename: String, markdown: String) {
        _ = (defaultFilename, markdown)
    }

    static func exportTurnPDFPanel(title: String, turn: ChatTurn) async {
        _ = (title, turn)
    }

    static func exportPDFPanel(
        title: String,
        conversationId: String?,
        turns: [ChatTurn]
    ) async {
        _ = (title, conversationId, turns)
    }
}

@MainActor
final class TurnSpeechController {
    nonisolated static func stableTurnUUID(for turnId: String) -> UUID {
        _ = turnId
        return UUID()
    }

    func stop() {}

    func togglePlayback(
        turnId: UUID,
        markdown: String,
        localeHint: String?,
        synthesizeChunk: @escaping @MainActor (String, String) async -> Data?
    ) {
        _ = (turnId, markdown, localeHint, synthesizeChunk)
    }
}

// MARK: - Minimal Async Test Harness

private nonisolated struct TestFailure: Error, CustomStringConvertible, Sendable {
    let message: String
    var description: String { message }
}

private var passedTests = 0
private var failedTests = 0

private func expect(
    _ condition: @autoclosure () -> Bool,
    _ message: String,
    file: StaticString = #fileID,
    line: UInt = #line
) throws {
    if !condition() {
        throw TestFailure(message: "\(file):\(line) — \(message)")
    }
}

private func expectEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ message: String = "",
    file: StaticString = #fileID,
    line: UInt = #line
) throws {
    if actual != expected {
        let suffix = message.isEmpty ? "" : " (\(message))"
        throw TestFailure(message: "\(file):\(line) — expected \(expected), got \(actual)\(suffix)")
    }
}

private func unwrap<T>(
    _ value: T?,
    _ message: String,
    file: StaticString = #fileID,
    line: UInt = #line
) throws -> T {
    guard let value else {
        throw TestFailure(message: "\(file):\(line) — \(message)")
    }
    return value
}

private func runTest(_ name: String, _ body: () async throws -> Void) async {
    do {
        try await body()
        passedTests += 1
        print("  [PASS] \(name)")
    } catch {
        failedTests += 1
        fputs("  [FAIL] \(name): \(error)\n", stderr)
    }
}

// MARK: - Pure Binary Protobuf Encoder (WebChannel ProcessSession Fixture Builder)

private nonisolated enum ProtoEncoder {
    static func varint(_ value: UInt64) -> Data {
        var v = value
        var bytes: [UInt8] = []
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 {
                byte |= 0x80
            }
            bytes.append(byte)
        } while v != 0
        return Data(bytes)
    }

    static func tag(field: Int, wireType: Int) -> Data {
        varint(UInt64((field << 3) | wireType))
    }

    static func fieldVarint(_ field: Int, _ value: UInt64) -> Data {
        var out = tag(field: field, wireType: 0)
        out.append(varint(value))
        return out
    }

    static func fieldBool(_ field: Int, _ value: Bool) -> Data {
        fieldVarint(field, value ? 1 : 0)
    }

    static func fieldBytes(_ field: Int, _ payload: Data) -> Data {
        var out = tag(field: field, wireType: 2)
        out.append(varint(UInt64(payload.count)))
        out.append(payload)
        return out
    }

    static func fieldString(_ field: Int, _ text: String) -> Data {
        fieldBytes(field, Data(text.utf8))
    }

    static func message(_ parts: [Data]) -> Data {
        var out = Data()
        for part in parts {
            out.append(part)
        }
        return out
    }

    /// Encodes a length-prefixed WebChannel `ProcessSession` wire frame along `[2, 7, 1, 4, 4]`.
    static func makeProcessSessionWireFrame(
        sequence: Int,
        conversationId: String,
        responseId: String,
        choiceId: String,
        markdown: String,
        isFinal: Bool,
        isTemporaryChat: Bool = true
    ) -> String {
        let idsMsg = message([
            fieldString(1, conversationId),
            fieldString(2, responseId)
        ])
        let contentMsg = fieldString(1, markdown)
        let completionMsg = fieldVarint(1, isFinal ? 0 : 1)
        let candidateMsg = message([
            fieldString(1, choiceId),
            fieldBytes(2, contentMsg),
            fieldBytes(9, completionMsg)
        ])
        var streamParts: [Data] = [
            fieldBytes(2, idsMsg),
            fieldBytes(5, candidateMsg),
            fieldBool(15, isFinal)
        ]
        if isTemporaryChat {
            streamParts.append(fieldVarint(47, 2))
        }
        let streamResp = message(streamParts)

        let level4Inner = fieldBytes(4, streamResp)
        let level1TurnPayload = message([
            fieldVarint(1, isFinal ? 1 : 0),
            fieldBytes(4, level4Inner)
        ])
        let level7TurnUpdate = fieldBytes(1, level1TurnPayload)
        let level2SessionEvent = fieldBytes(7, level7TurnUpdate)
        let rootProcessSession = fieldBytes(2, level2SessionEvent)

        let b64 = rootProcessSession.base64EncodedString()
        let frameJSON = "[[\(sequence),[\"\(b64)\"]]]"
        return "\(frameJSON.utf16.count)\n\(frameJSON)\n"
    }
}

// MARK: - Offscreen / Occluded Real WKWebView Host

/// Hosts a real `WKWebView` at `1280×800` inside an offscreen, non-key, `alphaValue = 0` window
/// (`webView.alphaValue = 0.001`), reproducing Lite Gemini's occluded hidden-WebView environment.
@MainActor
private final class OccludedWebViewHost {

    static let viewportRect = NSRect(x: 0, y: 0, width: 1280, height: 800)

    let window: NSWindow
    let webView: WKWebView
    private let navDelegate: HTMLNavigationWaiter?

    init(existingWebView: WKWebView? = nil) {
        let offscreenRect = NSRect(x: -20000, y: -20000, width: 1280, height: 800)
        let win = NSWindow(
            contentRect: offscreenRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.alphaValue = 0
        win.ignoresMouseEvents = true
        win.isReleasedWhenClosed = false
        win.hasShadow = false
        self.window = win

        if let existingWebView {
            self.webView = existingWebView
            self.navDelegate = nil
        } else {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.defaultWebpagePreferences.allowsContentJavaScript = true
            let wv = WKWebView(frame: Self.viewportRect, configuration: config)
            let delegate = HTMLNavigationWaiter()
            wv.navigationDelegate = delegate
            self.webView = wv
            self.navDelegate = delegate
        }

        let container = NSView(frame: Self.viewportRect)
        webView.frame = Self.viewportRect
        webView.alphaValue = 0.001
        container.addSubview(webView)
        win.contentView = container
    }

    func loadHTML(
        _ html: String,
        baseURL: URL? = URL(string: "https://gemini.google.com/app")
    ) async throws {
        guard let navDelegate else {
            throw TestFailure(message: "loadHTML(delegate) called on external-delegate host; use loadHTMLAndWaitForMarker instead.")
        }
        try await navDelegate.loadHTML(html, baseURL: baseURL, in: webView)
    }

    /// Loads HTML into a `WKWebView` whose `navigationDelegate` is owned by `GeminiSessionEngine`,
    /// polling for `window.__fixtureReady === true` without overwriting the engine's delegate.
    func loadHTMLAndWaitForMarker(
        _ html: String,
        baseURL: URL? = URL(string: "https://gemini.google.com/app"),
        timeout: Duration = .seconds(5)
    ) async throws {
        webView.loadHTMLString(html, baseURL: baseURL)
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let ready = try? await webView.callAsyncJavaScript(
                "return document.readyState === 'complete' && window.__fixtureReady === true;",
                arguments: [:],
                in: nil,
                contentWorld: .page
            ) as? Bool, ready {
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw TestFailure(message: "Timed out waiting for fixture document to finish loading in GeminiSessionEngine.")
    }

    func evalDict(_ script: String, arguments: [String: Any] = [:]) async throws -> [String: Any] {
        let raw = try await webView.callAsyncJavaScript(
            script,
            arguments: arguments,
            in: nil,
            contentWorld: .page
        )
        return try unwrap(raw as? [String: Any], "Expected JS dictionary result from fixture inspection")
    }

    func tearDown() {
        webView.stopLoading()
        if navDelegate != nil {
            webView.navigationDelegate = nil
        }
        webView.removeFromSuperview()
        window.contentView = nil
        window.orderOut(nil)
    }
}

@MainActor
private final class HTMLNavigationWaiter: NSObject, WKNavigationDelegate {

    private var continuation: CheckedContinuation<Void, Error>?

    func loadHTML(_ html: String, baseURL: URL?, in webView: WKWebView) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.continuation = cont
            webView.loadHTMLString(html, baseURL: baseURL)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        resumeOnce(with: .success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        resumeOnce(with: .failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        resumeOnce(with: .failure(error))
    }

    private func resumeOnce(with result: Result<Void, Error>) {
        guard let pending = continuation else { return }
        continuation = nil
        pending.resume(with: result)
    }
}

/// Shared zero-network CSP header preventing outbound image/CSS/fetch connections in CI.
private let offlineCSPHeader = """
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline';">
"""

private func boolField(_ dict: [String: Any], _ key: String) -> Bool {
    if let b = dict[key] as? Bool { return b }
    if let n = dict[key] as? NSNumber { return n.boolValue }
    return false
}

private func intField(_ dict: [String: Any], _ key: String) -> Int {
    if let i = dict[key] as? Int { return i }
    if let n = dict[key] as? NSNumber { return n.intValue }
    return -1
}

private func stringArrayField(_ dict: [String: Any], _ key: String) -> [String] {
    (dict[key] as? [String]) ?? []
}

// MARK: - Behavioral Regression Tests

private func runAllTests() async -> Int32 {
    print("Running Lite Gemini Real-WKWebView Behavioral Regression Tests...")

    let host = OccludedWebViewHost()
    defer { host.tearDown() }

    // Sanity check: host window stays strictly non-key and occluded.
    if host.window.isKeyWindow {
        fputs("  [FAIL] Precondition: offscreen host window must never become key.\n", stderr)
        return 1
    }

    // 1. Occluded Luminous `.cdk-overlay-popover` (`[popover="manual"]` without `:popover-open`)
    //    Regenerate + Consecutive 2nd Regenerate
    await runTest("1. Occluded Luminous .cdk-overlay-popover regenerate & consecutive 2nd regenerate") {
        let html = """
        <!doctype html>
        <html>
        <head>\(offlineCSPHeader)</head>
        <body>
          <model-response>
            <message-actions>
              <regenerate-button>
                <button
                  type="button"
                  data-test-id="regenerate-button"
                  gemmenutrigger
                  aria-haspopup="menu"
                  aria-label="Redo">
                  <mat-icon fonticon="refresh"></mat-icon>
                </button>
              </regenerate-button>
            </message-actions>
          </model-response>
          <script>
            window.__state = {
              triggerClicks: 0,
              picked: [],
              popoverWasClosedUAStyle: false,
              popoverMatchedOpenPseudo: true
            };

            const regenHost = document.querySelector('regenerate-button');
            const triggerBtn = document.querySelector('[data-test-id="regenerate-button"]');

            window.__mountPopoverWithoutShow = function() {
              const existing = document.querySelector('.cdk-overlay-popover');
              if (existing) existing.remove();

              const pop = document.createElement('div');
              pop.setAttribute('popover', 'manual');
              pop.className = 'cdk-overlay-popover';
              pop.innerHTML = `
                <gem-menu role="menu">
                  <gem-menu-item role="menuitem" data-test-id="regenerate-option" leadingicon="person_off">
                    <button type="button" data-pick="without-personalization">
                      <mat-icon fonticon="person_off"></mat-icon>
                      <span class="label">Without personalization</span>
                    </button>
                  </gem-menu-item>
                  <gem-menu-item role="menuitem" data-test-id="regenerate-option" leadingicon="compress" jslog="302980;track:click">
                    <button type="button" data-pick="shorter">
                      <mat-icon fonticon="compress"></mat-icon>
                      <span class="label">Shorter</span>
                    </button>
                  </gem-menu-item>
                  <gem-menu-item role="menuitem" data-test-id="regenerate-option" leadingicon="refresh" jslog="302978;track:click">
                    <button type="button" data-pick="try-again">
                      <mat-icon fonticon="refresh"></mat-icon>
                      <span class="label">Try again</span>
                    </button>
                  </gem-menu-item>
                </gem-menu>
              `;

              // Intentionally omit `pop.showPopover()` so WebKit's UA `[popover]:not(:popover-open) { display: none }` is active.
              regenHost.after(pop);

              const cs = window.getComputedStyle(pop);
              window.__state.popoverWasClosedUAStyle = (cs && cs.display === 'none');
              window.__state.popoverMatchedOpenPseudo = typeof pop.matches === 'function' ? pop.matches(':popover-open') : false;

              pop.querySelectorAll('button[data-pick]').forEach((btn) => {
                btn.addEventListener('click', () => {
                  window.__state.picked.push(btn.getAttribute('data-pick'));
                  pop.remove();
                });
              });
              return {
                display: cs ? cs.display : '',
                matchesPopoverOpen: window.__state.popoverMatchedOpenPseudo
              };
            };

            triggerBtn.addEventListener('click', () => {
              window.__state.triggerClicks += 1;
              const existing = document.querySelector('.cdk-overlay-popover');
              if (existing) {
                existing.remove();
                return;
              }
              window.__mountPopoverWithoutShow();
            });
          </script>
        </body>
        </html>
        """

        try await host.loadHTML(html)
        let driver = GeminiActionDriver(timeout: .seconds(3), pollInterval: .milliseconds(25))

        // 1st regenerate: clicks trigger, opens occluded popover without showPopover(), picks Try again.
        try await driver.regenerateLatestTurn(in: host.webView)
        let afterFirst = try await host.evalDict("return window.__state;")
        try expectEqual(intField(afterFirst, "triggerClicks"), 1, "1st regenerate must click trigger once")
        try expectEqual(stringArrayField(afterFirst, "picked"), ["try-again"], "1st regenerate must pick Try again")
        try expectEqual(boolField(afterFirst, "popoverWasClosedUAStyle"), true, "WebKit UA must compute display:none for [popover]:not(:popover-open)")
        try expectEqual(boolField(afterFirst, "popoverMatchedOpenPseudo"), false, "Occluded popover must not match :popover-open")

        // 2nd regenerate: pre-mount popover as already open (without showPopover()), must pick Try again directly without toggling trigger closed.
        let premountInfo = try await host.evalDict("return window.__mountPopoverWithoutShow();")
        try expectEqual(premountInfo["display"] as? String, "none", "Pre-mounted occluded popover must still compute display:none")
        try expectEqual(boolField(premountInfo, "matchesPopoverOpen"), false)

        try await driver.regenerateLatestTurn(in: host.webView)
        let afterSecond = try await host.evalDict("return window.__state;")
        try expectEqual(intField(afterSecond, "triggerClicks"), 1, "2nd regenerate must NOT click trigger again and toggle popover closed")
        try expectEqual(stringArrayField(afterSecond, "picked"), ["try-again", "try-again"], "2nd regenerate must pick Try again directly")
    }

    // 2. Regenerate Variants (`.shorter`, `.longer`, `.retryWithoutTools`)
    await runTest("2. Regenerate variants (.shorter, .longer, .retryWithoutTools)") {
        let html = """
        <!doctype html>
        <html>
        <head>\(offlineCSPHeader)</head>
        <body>
          <model-response>
            <message-actions>
              <regenerate-button>
                <button
                  type="button"
                  data-test-id="regenerate-button"
                  gemmenutrigger
                  aria-haspopup="menu">
                  <mat-icon fonticon="refresh"></mat-icon>
                </button>
              </regenerate-button>
              <button type="button" data-test-id="retry-without-tool-button">Retry without tools</button>
            </message-actions>
          </model-response>
          <script>
            window.__state = { picked: [] };
            const regenHost = document.querySelector('regenerate-button');
            const triggerBtn = document.querySelector('[data-test-id="regenerate-button"]');
            const retryNoToolsBtn = document.querySelector('[data-test-id="retry-without-tool-button"]');

            retryNoToolsBtn.addEventListener('click', () => {
              window.__state.picked.push('retry-without-tools');
            });

            triggerBtn.addEventListener('click', () => {
              const existing = document.querySelector('.cdk-overlay-popover');
              if (existing) {
                existing.remove();
                return;
              }
              const pop = document.createElement('div');
              pop.setAttribute('popover', 'manual');
              pop.className = 'cdk-overlay-popover';
              pop.innerHTML = `
                <gem-menu role="menu">
                  <gem-menu-item role="menuitem" data-test-id="regenerate-option" leadingicon="refresh" jslog="302978;track:click">
                    <button type="button" data-pick="try-again">
                      <mat-icon fonticon="refresh"></mat-icon>
                      <span class="label">Try again</span>
                    </button>
                  </gem-menu-item>
                  <gem-menu-item role="menuitem" data-test-id="regenerate-option" leadingicon="compress" jslog="302980;track:click">
                    <button type="button" data-pick="shorter">
                      <mat-icon fonticon="compress"></mat-icon>
                      <span class="label">Shorter</span>
                    </button>
                  </gem-menu-item>
                  <gem-menu-item role="menuitem" data-test-id="regenerate-option" leadingicon="expand" jslog="302979;track:click">
                    <button type="button" data-pick="longer">
                      <mat-icon fonticon="expand"></mat-icon>
                      <span class="label">Longer</span>
                    </button>
                  </gem-menu-item>
                </gem-menu>
              `;
              regenHost.after(pop);
              pop.querySelectorAll('button[data-pick]').forEach((btn) => {
                btn.addEventListener('click', () => {
                  window.__state.picked.push(btn.getAttribute('data-pick'));
                  pop.remove();
                });
              });
            });
          </script>
        </body>
        </html>
        """

        try await host.loadHTML(html)
        let driver = GeminiActionDriver(timeout: .seconds(3), pollInterval: .milliseconds(25))

        try await driver.regenerateLatestResponse(variant: .shorter, modelId: nil, in: host.webView)
        try await driver.regenerateLatestResponse(variant: .longer, modelId: nil, in: host.webView)
        try await driver.regenerateLatestResponse(variant: .retryWithoutTools, modelId: nil, in: host.webView)

        let state = try await host.evalDict("return window.__state;")
        try expectEqual(
            stringArrayField(state, "picked"),
            ["shorter", "longer", "retry-without-tools"],
            "Each variant must dispatch its exact corresponding Luminous option/control"
        )
    }

    // 3. Islands React Turn & Compact Overflow Regenerate
    await runTest("3. Islands React turn direct regenerate & compact overflow regenerate") {
        // 3A: Direct sibling `[data-testid="chat-response-action-bar"]` with `[data-testid="response-regenerate-button"]`
        let directHTML = """
        <!doctype html>
        <html>
        <head>\(offlineCSPHeader)</head>
        <body>
          <div class="islands-turn">
            <div data-model-response-turn-id="turn-1">Older response</div>
            <div data-testid="chat-response-action-bar">
              <button type="button" data-testid="response-regenerate-button" data-turn="turn-1">Redo 1</button>
            </div>
          </div>
          <div class="islands-turn">
            <div data-model-response-turn-id="turn-2">Latest response</div>
            <div data-testid="chat-response-action-bar">
              <button type="button" data-testid="response-regenerate-button" data-turn="turn-2">Redo 2</button>
            </div>
          </div>
          <script>
            window.__directClicks = [];
            document.querySelectorAll('[data-testid="response-regenerate-button"]').forEach((btn) => {
              btn.addEventListener('click', () => {
                window.__directClicks.push(btn.getAttribute('data-turn'));
              });
            });
          </script>
        </body>
        </html>
        """

        try await host.loadHTML(directHTML)
        let fastDriver = GeminiActionDriver(
            timeout: .seconds(3),
            pollInterval: .milliseconds(25),
            regenerateMenuWait: .milliseconds(80)
        )
        try await fastDriver.regenerateLatestTurn(in: host.webView)
        let directState = try await host.evalDict("return { clicks: window.__directClicks };")
        try expectEqual(
            stringArrayField(directState, "clicks"),
            ["turn-2"],
            "Islands direct regenerate must click the latest turn's sibling action bar button"
        )

        // 3B: Compact overflow mode (no inline regenerate button -> opens `[data-testid="response-more-button"]`)
        let overflowHTML = """
        <!doctype html>
        <html>
        <head>\(offlineCSPHeader)</head>
        <body>
          <div class="islands-turn">
            <div data-model-response-turn-id="turn-compact">Compact latest response</div>
            <div data-testid="chat-response-action-bar">
              <button type="button" data-testid="response-more-button" aria-haspopup="menu">More</button>
            </div>
          </div>
          <div class="cdk-overlay-container"></div>
          <script>
            window.__overflowState = { moreClicks: 0, copyClicks: 0, regenClicks: 0 };
            const moreBtn = document.querySelector('[data-testid="response-more-button"]');
            const overlay = document.querySelector('.cdk-overlay-container');

            moreBtn.addEventListener('click', () => {
              window.__overflowState.moreClicks += 1;
              overlay.innerHTML = `
                <div role="menu" class="islands-overflow-menu">
                  <button type="button" role="menuitem" data-testid="response-copy-button">Copy</button>
                  <button type="button" role="menuitem" data-testid="response-regenerate-button">Redo</button>
                </div>
              `;
              overlay.querySelector('[data-testid="response-copy-button"]').addEventListener('click', () => {
                window.__overflowState.copyClicks += 1;
                overlay.innerHTML = '';
              });
              overlay.querySelector('[data-testid="response-regenerate-button"]').addEventListener('click', () => {
                window.__overflowState.regenClicks += 1;
                overlay.innerHTML = '';
              });
            });
          </script>
        </body>
        </html>
        """

        try await host.loadHTML(overflowHTML)
        try await fastDriver.regenerateLatestTurn(in: host.webView)
        let overflowState = try await host.evalDict("return window.__overflowState;")
        try expectEqual(intField(overflowState, "moreClicks"), 1, "Compact Islands turn must open response-more-button")
        try expectEqual(intField(overflowState, "regenClicks"), 1, "Compact Islands overflow must click response-regenerate-button")
        try expectEqual(intField(overflowState, "copyClicks"), 0, "Overflow must never click Copy")
    }

    // 4. Offscreen Unfocused `<rich-textarea>` Inline Edit (`QMl` FormControl) & Failure Auto-Cancel
    await runTest("4. Offscreen unfocused <rich-textarea> inline edit (QMl) & timeout auto-cancel") {
        let html = """
        <!doctype html>
        <html>
        <head>\(offlineCSPHeader)</head>
        <body>
          <user-query>
            <div class="query-content" id="qc">
              <div class="query-text">
                <p class="query-text-line">Original question</p>
              </div>
              <div data-test-id="prompt-edit-button">
                <button type="button" jslog="173924;track:click">
                  <mat-icon fonticon="edit"></mat-icon>
                </button>
              </div>
            </div>
          </user-query>
          <script>
            const ORIGINAL_TEXT = 'Original question';
            window.__editState = {
              openClicks: 0,
              setterCalls: 0,
              updateClicks: 0,
              cancelClicks: 0,
              submittedText: '',
              isEditModeOpen: false
            };

            const qc = document.getElementById('qc');

            function renderReadMode() {
              window.__editState.isEditModeOpen = false;
              qc.className = 'query-content';
              qc.innerHTML = `
                <div class="query-text">
                  <p class="query-text-line">${ORIGINAL_TEXT}</p>
                </div>
                <div data-test-id="prompt-edit-button">
                  <button type="button" jslog="173924;track:click">
                    <mat-icon fonticon="edit"></mat-icon>
                  </button>
                </div>
              `;
              qc.querySelector('[data-test-id="prompt-edit-button"] button').addEventListener('click', () => {
                window.__editState.openClicks += 1;
                renderEditMode();
              });
            }

            function renderEditMode() {
              window.__editState.isEditModeOpen = true;
              qc.className = 'query-content edit-mode';
              qc.innerHTML = `
                <rich-textarea class="edit-rich-textarea">
                  <div class="ql-editor" contenteditable="true">${ORIGINAL_TEXT}</div>
                </rich-textarea>
                <div class="edit-button-area">
                  <div class="cancel-button"><button type="button">Cancel</button></div>
                  <div class="update-button"><button type="button" disabled>Update</button></div>
                </div>
              `;

              const richEl = qc.querySelector('rich-textarea.edit-rich-textarea');
              const qlEditor = richEl.querySelector('.ql-editor');
              const cancelBtn = qc.querySelector('.edit-button-area .cancel-button button');
              const updateBtn = qc.querySelector('.edit-button-area .update-button button');

              let formControlValue = ORIGINAL_TEXT;
              Object.defineProperty(richEl, 'value', {
                configurable: true,
                get() {
                  return formControlValue;
                },
                set(nextVal) {
                  window.__editState.setterCalls += 1;
                  formControlValue = String(nextVal ?? '');
                  qlEditor.textContent = formControlValue;
                  // Match Google's QMl FormControl: Update activates strictly when non-empty and modified.
                  updateBtn.disabled = !(formControlValue.trim().length > 0 && formControlValue !== ORIGINAL_TEXT);
                }
              });

              cancelBtn.addEventListener('click', () => {
                window.__editState.cancelClicks += 1;
                renderReadMode();
              });

              updateBtn.addEventListener('click', () => {
                if (updateBtn.disabled) return;
                window.__editState.updateClicks += 1;
                window.__editState.submittedText = formControlValue;
                renderReadMode();
              });
            }

            renderReadMode();
          </script>
        </body>
        </html>
        """

        try await host.loadHTML(html)
        let focusCheck = try await host.evalDict("return { hasFocus: document.hasFocus() };")
        try expectEqual(boolField(focusCheck, "hasFocus"), false, "Offscreen non-key WKWebView must not have window focus")

        let driver = GeminiActionDriver(timeout: .seconds(3), pollInterval: .milliseconds(25))
        try await driver.editLatestTurn(newText: "Updated question", in: host.webView)

        let afterSuccess = try await host.evalDict("return window.__editState;")
        try expectEqual(intField(afterSuccess, "openClicks"), 1)
        try expect(intField(afterSuccess, "setterCalls") >= 1, "Expected rich-textarea.value setter to be invoked")
        try expectEqual(intField(afterSuccess, "updateClicks"), 1, "Unfocused edit must enable and click .update-button")
        try expectEqual(afterSuccess["submittedText"] as? String, "Updated question")
        try expectEqual(intField(afterSuccess, "cancelClicks"), 0)
        try expectEqual(boolField(afterSuccess, "isEditModeOpen"), false)

        // Failure case: submitting unchanged original text keeps `.update-button` disabled until timeout;
        // `editLatestTurn` must automatically click `.cancel-button` before throwing so `edit-mode` never leaks.
        let shortTimeoutDriver = GeminiActionDriver(timeout: .milliseconds(350), pollInterval: .milliseconds(25))
        var threwExpectedError = false
        do {
            try await shortTimeoutDriver.editLatestTurn(newText: "Original question", in: host.webView)
        } catch is ChatTransportError {
            threwExpectedError = true
        }
        try expect(threwExpectedError, "Disabled .update-button timeout must throw ChatTransportError")

        let afterFailure = try await host.evalDict("return window.__editState;")
        try expectEqual(intField(afterFailure, "updateClicks"), 1, "Disabled .update-button must not be clicked")
        try expectEqual(intField(afterFailure, "cancelClicks"), 1, "Timeout failure must auto-click .cancel-button")
        try expectEqual(boolField(afterFailure, "isEditModeOpen"), false, "edit-mode must never leak after failed edit")
    }

    // 5. Pre-Action Stale UI Sanitization (Stale `edit-mode` + Stale Popover)
    await runTest("5. Pre-action stale UI sanitization (stale edit-mode + stale popover)") {
        let html = """
        <!doctype html>
        <html>
        <head>\(offlineCSPHeader)</head>
        <body>
          <user-query>
            <div class="query-content" id="qc"></div>
          </user-query>
          <model-response>
            <message-actions>
              <regenerate-button>
                <button
                  type="button"
                  data-test-id="regenerate-button"
                  gemmenutrigger
                  aria-haspopup="menu">
                  <mat-icon fonticon="refresh"></mat-icon>
                </button>
              </regenerate-button>
            </message-actions>
          </model-response>
          <input-area-v2>
            <rich-textarea id="composer-rich">
              <div class="ql-editor" contenteditable="true"></div>
            </rich-textarea>
            <button type="button" jslog="173899;track:click" id="send-btn" disabled>
              <mat-icon fonticon="arrow_upward"></mat-icon>
            </button>
          </input-area-v2>
          <script>
            window.__state = {
              editCancelClicks: 0,
              stalePopoverDismissals: 0,
              stalePopoverEscapeDismissals: 0,
              pickedRegen: [],
              submittedPrompts: []
            };

            const qc = document.getElementById('qc');
            const regenHost = document.querySelector('regenerate-button');
            const regenTrigger = document.querySelector('[data-test-id="regenerate-button"]');
            const composerRich = document.getElementById('composer-rich');
            const composerEditor = composerRich.querySelector('.ql-editor');
            const sendBtn = document.getElementById('send-btn');

            let composerValue = '';
            Object.defineProperty(composerRich, 'value', {
              configurable: true,
              get() { return composerValue; },
              set(v) {
                composerValue = String(v ?? '');
                composerEditor.textContent = composerValue;
                sendBtn.disabled = composerValue.trim().length === 0;
              }
            });

            sendBtn.addEventListener('click', () => {
              if (sendBtn.disabled) return;
              window.__state.submittedPrompts.push(composerValue);
              composerRich.value = '';
            });

            function removeStalePopover(viaEscape) {
              const stale = document.querySelector('[data-stale-popover="true"]');
              if (stale) {
                stale.remove();
                window.__state.stalePopoverDismissals += 1;
                if (viaEscape) {
                  window.__state.stalePopoverEscapeDismissals += 1;
                }
              }
            }

            document.addEventListener('keydown', (e) => {
              if (e.key === 'Escape') {
                removeStalePopover(true);
              }
            });

            window.__plantStaleState = function() {
              qc.className = 'query-content edit-mode';
              qc.innerHTML = `
                <rich-textarea class="edit-rich-textarea">
                  <div class="ql-editor" contenteditable="true">Stale abandoned edit</div>
                </rich-textarea>
                <div class="edit-button-area">
                  <div class="cancel-button"><button type="button">Cancel</button></div>
                  <div class="update-button"><button type="button" disabled>Update</button></div>
                </div>
              `;
              qc.querySelector('.edit-button-area .cancel-button button').addEventListener('click', () => {
                window.__state.editCancelClicks += 1;
                qc.className = 'query-content';
                qc.innerHTML = '<div class="query-text"><p class="query-text-line">Clean query</p></div>';
              });

              document.querySelectorAll('.cdk-overlay-popover').forEach((el) => el.remove());
              const stalePop = document.createElement('div');
              stalePop.setAttribute('popover', 'manual');
              stalePop.setAttribute('data-stale-popover', 'true');
              stalePop.className = 'cdk-overlay-popover';
              stalePop.innerHTML = `
                <gem-menu role="menu">
                  <gem-menu-item role="menuitem">
                    <button type="button">Unrelated stale item</button>
                  </gem-menu-item>
                </gem-menu>
              `;
              document.body.appendChild(stalePop);
            };

            window.__inspect = function() {
              return {
                editCancelClicks: window.__state.editCancelClicks,
                stalePopoverDismissals: window.__state.stalePopoverDismissals,
                stalePopoverEscapeDismissals: window.__state.stalePopoverEscapeDismissals,
                pickedRegen: window.__state.pickedRegen,
                submittedPrompts: window.__state.submittedPrompts,
                hasStaleEditMode: Boolean(document.querySelector('.edit-button-area .cancel-button')),
                hasStalePopover: Boolean(document.querySelector('[data-stale-popover="true"]'))
              };
            };

            regenTrigger.addEventListener('click', () => {
              removeStalePopover(false);
              const existing = document.querySelector('.cdk-overlay-popover');
              if (existing) {
                existing.remove();
                return;
              }
              const pop = document.createElement('div');
              pop.setAttribute('popover', 'manual');
              pop.className = 'cdk-overlay-popover';
              pop.innerHTML = `
                <gem-menu role="menu">
                  <gem-menu-item role="menuitem" data-test-id="regenerate-option" leadingicon="refresh" jslog="302978;track:click">
                    <button type="button" data-pick="try-again">
                      <mat-icon fonticon="refresh"></mat-icon>
                      <span class="label">Try again</span>
                    </button>
                  </gem-menu-item>
                </gem-menu>
              `;
              regenHost.after(pop);
              pop.querySelector('[data-pick="try-again"]').addEventListener('click', () => {
                window.__state.pickedRegen.push('try-again');
                pop.remove();
              });
            });
          </script>
        </body>
        </html>
        """

        try await host.loadHTML(html)
        let driver = GeminiActionDriver(timeout: .seconds(3), pollInterval: .milliseconds(25))

        // 5A: Plant stale edit-mode + stale popover, then run regenerateLatestTurn.
        _ = try await host.evalDict("window.__plantStaleState(); return window.__inspect();")
        try await driver.regenerateLatestTurn(in: host.webView)
        let afterRegen = try await host.evalDict("return window.__inspect();")
        try expectEqual(intField(afterRegen, "editCancelClicks"), 1, "regenerateLatestTurn must close stale edit-mode")
        try expectEqual(boolField(afterRegen, "hasStaleEditMode"), false)
        try expectEqual(boolField(afterRegen, "hasStalePopover"), false)
        try expectEqual(stringArrayField(afterRegen, "pickedRegen"), ["try-again"])

        // 5B: Re-plant stale edit-mode + stale popover, then run submitPrompt.
        _ = try await host.evalDict("window.__plantStaleState(); return window.__inspect();")
        try await driver.submitPrompt(text: "Fresh prompt after stale UI", attachments: [], in: host.webView)
        let afterSubmit = try await host.evalDict("return window.__inspect();")
        try expectEqual(intField(afterSubmit, "editCancelClicks"), 2, "submitPrompt must close stale edit-mode")
        try expectEqual(boolField(afterSubmit, "hasStaleEditMode"), false)
        try expectEqual(boolField(afterSubmit, "hasStalePopover"), false, "submitPrompt must dismiss stale popover")
        try expect(intField(afterSubmit, "stalePopoverEscapeDismissals") >= 1, "submitPrompt must actively dismiss stale popover via Escape")
        try expectEqual(stringArrayField(afterSubmit, "submittedPrompts"), ["Fresh prompt after stale UI"])
    }

    // 6. `TemporaryChatController` Multi-DOM Detection & Toggle
    await runTest("6. TemporaryChatController multi-DOM detection & toggle (mat-icon & Luminous .tintable-icon mask-image)") {
        let controller = TemporaryChatController(webView: host.webView)

        // 6A: `mat-icon[data-mat-icon-name="close"]`
        let matIconHTML = """
        <!doctype html>
        <html>
        <head>\(offlineCSPHeader)</head>
        <body>
          <temp-chat-button>
            <gem-icon-button class="temp-chat-button">
              <button type="button" id="toggle-btn">
                <mat-icon data-mat-icon-name="gemini_chat_temp" id="icon"></mat-icon>
              </button>
            </gem-icon-button>
          </temp-chat-button>
          <script>
            window.__tempState = { isOn: false, clicks: 0 };
            const btn = document.getElementById('toggle-btn');
            const icon = document.getElementById('icon');
            btn.addEventListener('click', () => {
              window.__tempState.clicks += 1;
              setTimeout(() => {
                window.__tempState.isOn = !window.__tempState.isOn;
                icon.setAttribute('data-mat-icon-name', window.__tempState.isOn ? 'close' : 'gemini_chat_temp');
              }, 20);
            });
          </script>
        </body>
        </html>
        """

        try await host.loadHTML(matIconHTML)
        try expectEqual(await controller.readState(), false, "Initial mat-icon temp chat must read false")

        let enabledMat = try await controller.setTemporaryChat(true, reason: "test-mat-on", timeout: .seconds(3))
        try expectEqual(enabledMat, true)
        try expectEqual(await controller.readState(), true, "After toggle ON, mat-icon must read true")
        let matAfterOn = try await host.evalDict("return window.__tempState;")
        try expectEqual(intField(matAfterOn, "clicks"), 1, "setTemporaryChat(true) must click strictly once")

        // Idempotent ON call must not click again.
        let idempotentMat = try await controller.setTemporaryChat(true, reason: "test-mat-idempotent", timeout: .seconds(3))
        try expectEqual(idempotentMat, true)
        let matAfterIdempotent = try await host.evalDict("return window.__tempState;")
        try expectEqual(intField(matAfterIdempotent, "clicks"), 1, "Idempotent setTemporaryChat(true) must not double-click")

        let disabledMat = try await controller.setTemporaryChat(false, reason: "test-mat-off", timeout: .seconds(3))
        try expectEqual(disabledMat, false)
        try expectEqual(await controller.readState(), false, "After toggle OFF, mat-icon must read false")
        let matAfterOff = try await host.evalDict("return window.__tempState;")
        try expectEqual(intField(matAfterOff, "clicks"), 2)

        // 6B: Luminous `.tintable-icon` `style="mask-image: url('https://fonts.gstatic.com/.../close.svg')"`
        let luminousMaskHTML = """
        <!doctype html>
        <html>
        <head>\(offlineCSPHeader)</head>
        <body>
          <temp-chat-button>
            <gem-icon-button class="temp-chat-button">
              <button type="button" id="toggle-btn">
                <gem-icon>
                  <span
                    class="tintable-icon"
                    id="mask-icon"
                    style="mask-image: url('https://fonts.gstatic.com/s/i/short-term/release/googlesymbols/gemini_chat_temp/default/gemini_chat_temp.svg')">
                  </span>
                </gem-icon>
              </button>
            </gem-icon-button>
          </temp-chat-button>
          <script>
            const OFF_MASK = "url('https://fonts.gstatic.com/s/i/short-term/release/googlesymbols/gemini_chat_temp/default/gemini_chat_temp.svg')";
            const ON_MASK = "url('https://fonts.gstatic.com/s/i/short-term/release/googlesymbols/close/default/close.svg')";
            window.__tempState = { isOn: false, clicks: 0 };
            const btn = document.getElementById('toggle-btn');
            const icon = document.getElementById('mask-icon');
            btn.addEventListener('click', () => {
              window.__tempState.clicks += 1;
              setTimeout(() => {
                window.__tempState.isOn = !window.__tempState.isOn;
                icon.style.maskImage = window.__tempState.isOn ? ON_MASK : OFF_MASK;
              }, 20);
            });
          </script>
        </body>
        </html>
        """

        try await host.loadHTML(luminousMaskHTML)
        try expectEqual(await controller.readState(), false, "Initial Luminous .tintable-icon must read false")

        let enabledMask = try await controller.setTemporaryChat(true, reason: "test-mask-on", timeout: .seconds(3))
        try expectEqual(enabledMask, true)
        try expectEqual(await controller.readState(), true, "After toggle ON, Luminous .tintable-icon close.svg must read true")
        let maskAfterOn = try await host.evalDict("return window.__tempState;")
        try expectEqual(intField(maskAfterOn, "clicks"), 1)

        let disabledMask = try await controller.setTemporaryChat(false, reason: "test-mask-off", timeout: .seconds(3))
        try expectEqual(disabledMask, false)
        try expectEqual(await controller.readState(), false, "After toggle OFF, Luminous .tintable-icon must read false")
        let maskAfterOff = try await host.evalDict("return window.__tempState;")
        try expectEqual(intField(maskAfterOff, "clicks"), 2)
    }

    // 7. `GeminiSessionEngine` + `ChatSessionStore` WebChannel `xhr.abort()` & Unchanged-Edit Auto-Regenerate
    await runTest("7. GeminiSessionEngine + ChatSessionStore WebChannel xhr.abort(), socket rotation & unchanged-edit auto-regenerate") {
        let engine = GeminiSessionEngine(websiteDataStore: .nonPersistent(), suppressRender: false)
        let engineHost = OccludedWebViewHost(existingWebView: engine.webView)
        defer { engineHost.tearDown() }

        let store = ChatSessionStore(
            transport: engine,
            initialTemporaryChat: true,
            streamStartTimeout: .seconds(5),
            streamCoalesceInterval: .zero
        )

        // Pre-encode real WebChannel ProcessSession protobuf frames ([2, 7, 1, 4, 4]).
        let frame7A = ProtoEncoder.makeProcessSessionWireFrame(
            sequence: 1,
            conversationId: "c_wc_test",
            responseId: "r_turn_1",
            choiceId: "rc_1",
            markdown: "Answer preserved across post-final abort",
            isFinal: true
        )
        let frame7BPart1 = ProtoEncoder.makeProcessSessionWireFrame(
            sequence: 1,
            conversationId: "c_wc_test",
            responseId: "r_turn_2",
            choiceId: "rc_2",
            markdown: "Part 1 from xhr-1",
            isFinal: false
        )
        let frame7BPart2 = ProtoEncoder.makeProcessSessionWireFrame(
            sequence: 2,
            conversationId: "c_wc_test",
            responseId: "r_turn_2",
            choiceId: "rc_2",
            markdown: "Part 1 from xhr-1 + Part 2 from xhr-2",
            isFinal: true
        )
        let frame7CRegen = ProtoEncoder.makeProcessSessionWireFrame(
            sequence: 1,
            conversationId: "c_wc_test",
            responseId: "r_turn_2_regen",
            choiceId: "rc_2_regen",
            markdown: "Regenerated seamlessly from unchanged edit",
            isFinal: true
        )

        let framesJSONData = try JSONSerialization.data(withJSONObject: [
            "frame7A": frame7A,
            "frame7BPart1": frame7BPart1,
            "frame7BPart2": frame7BPart2,
            "frame7CRegen": frame7CRegen
        ])
        let framesJSON = try unwrap(String(data: framesJSONData, encoding: .utf8), "Failed to serialize wire frames")

        let engineHTML = """
        <!doctype html>
        <html>
        <head>\(offlineCSPHeader)</head>
        <body>
          <user-query>
            <div class="query-content">
              <div class="query-text"><p class="query-text-line">Socket rotation prompt</p></div>
              <div data-test-id="prompt-edit-button">
                <button type="button" id="edit-btn">Edit</button>
              </div>
            </div>
          </user-query>
          <model-response>
            <message-actions>
              <regenerate-button>
                <button
                  type="button"
                  data-test-id="regenerate-button"
                  gemmenutrigger
                  aria-haspopup="menu">
                  <mat-icon fonticon="refresh"></mat-icon>
                </button>
              </regenerate-button>
            </message-actions>
          </model-response>
          <input-area-v2>
            <rich-textarea id="composer-rich">
              <div class="ql-editor" contenteditable="true"></div>
            </rich-textarea>
            <button type="button" jslog="173899;track:click" id="send-btn" disabled>
              <mat-icon fonticon="arrow_upward"></mat-icon>
            </button>
          </input-area-v2>
          <script>
            const FRAMES = \(framesJSON);
            const PROCESS_URL = 'https://geminiweb-pa.clients6.google.com/v1/processSession';
            window.__scenario = 'post-final-abort';
            window.__actionLog = [];
            window.__postFinalAbortEmitted = false;
            window.__rotationCompleted = false;

            function emitBridge(payload) {
              window.webkit.messageHandlers.geminiBridge.postMessage(payload);
            }

            const composerRich = document.getElementById('composer-rich');
            const composerEditor = composerRich.querySelector('.ql-editor');
            const sendBtn = document.getElementById('send-btn');
            const editBtn = document.getElementById('edit-btn');
            const regenHost = document.querySelector('regenerate-button');
            const regenTrigger = document.querySelector('[data-test-id="regenerate-button"]');

            let composerValue = '';
            Object.defineProperty(composerRich, 'value', {
              configurable: true,
              get() { return composerValue; },
              set(v) {
                composerValue = String(v ?? '');
                composerEditor.textContent = composerValue;
                sendBtn.disabled = composerValue.trim().length === 0;
              }
            });

            editBtn.addEventListener('click', () => {
              window.__actionLog.push('edit:open');
            });

            sendBtn.addEventListener('click', () => {
              if (sendBtn.disabled) return;
              const scenario = window.__scenario;
              window.__actionLog.push('send:' + scenario);
              composerRich.value = '';

              if (scenario === 'post-final-abort') {
                setTimeout(() => {
                  emitBridge({ type: 'streamStart', requestId: 'xhr-post-final', transport: 'processSession', url: PROCESS_URL, status: 200 });
                  emitBridge({ type: 'streamChunk', requestId: 'xhr-post-final', transport: 'processSession', url: PROCESS_URL, chunk: FRAMES.frame7A });
                  // Emit xhr.abort() strictly inside the 80ms DOM artifact enrichment window.
                  setTimeout(() => {
                    window.__postFinalAbortEmitted = true;
                    emitBridge({ type: 'streamError', requestId: 'xhr-post-final', transport: 'processSession', url: PROCESS_URL, status: 200, message: 'abort' });
                    emitBridge({ type: 'streamEnd', requestId: 'xhr-post-final', transport: 'processSession', url: PROCESS_URL, status: 200 });
                  }, 20);
                }, 15);
              } else if (scenario === 'socket-rotation') {
                setTimeout(() => {
                  emitBridge({ type: 'streamStart', requestId: 'xhr-1', transport: 'processSession', url: PROCESS_URL, status: 200 });
                  emitBridge({ type: 'streamChunk', requestId: 'xhr-1', transport: 'processSession', url: PROCESS_URL, chunk: FRAMES.frame7BPart1 });
                  setTimeout(() => {
                    emitBridge({ type: 'streamError', requestId: 'xhr-1', transport: 'processSession', url: PROCESS_URL, status: 200, message: 'abort' });
                    emitBridge({ type: 'streamEnd', requestId: 'xhr-1', transport: 'processSession', url: PROCESS_URL, status: 200 });
                  }, 25);
                  setTimeout(() => {
                    window.__rotationCompleted = true;
                    emitBridge({ type: 'streamStart', requestId: 'xhr-2', transport: 'processSession', url: PROCESS_URL, status: 200 });
                    emitBridge({ type: 'streamChunk', requestId: 'xhr-2', transport: 'processSession', url: PROCESS_URL, chunk: FRAMES.frame7BPart2 });
                    emitBridge({ type: 'streamEnd', requestId: 'xhr-2', transport: 'processSession', url: PROCESS_URL, status: 200 });
                  }, 65);
                }, 15);
              }
            });

            regenTrigger.addEventListener('click', () => {
              window.__actionLog.push('regenerate:trigger');
              const existing = document.querySelector('.cdk-overlay-popover');
              if (existing) existing.remove();
              const pop = document.createElement('div');
              pop.setAttribute('popover', 'manual');
              pop.className = 'cdk-overlay-popover';
              pop.innerHTML = `
                <gem-menu role="menu">
                  <gem-menu-item role="menuitem" data-test-id="regenerate-option" leadingicon="refresh" jslog="302978;track:click">
                    <button type="button" data-pick="try-again">
                      <mat-icon fonticon="refresh"></mat-icon>
                      <span class="label">Try again</span>
                    </button>
                  </gem-menu-item>
                </gem-menu>
              `;
              regenHost.after(pop);
              pop.querySelector('[data-pick="try-again"]').addEventListener('click', () => {
                window.__actionLog.push('regenerate:tryAgain');
                pop.remove();
                setTimeout(() => {
                  emitBridge({ type: 'streamStart', requestId: 'xhr-regen', transport: 'processSession', url: PROCESS_URL, status: 200 });
                  emitBridge({ type: 'streamChunk', requestId: 'xhr-regen', transport: 'processSession', url: PROCESS_URL, chunk: FRAMES.frame7CRegen });
                  emitBridge({ type: 'streamEnd', requestId: 'xhr-regen', transport: 'processSession', url: PROCESS_URL, status: 200 });
                }, 15);
              });
            });

            window.__fixtureReady = true;
          </script>
        </body>
        </html>
        """

        try await engineHost.loadHTMLAndWaitForMarker(engineHTML)

        // Confirm real GeminiBridgeScript installed inside engine.webView.
        let bridgeCheck = try await engineHost.evalDict("return { installed: Boolean(window.__lgGeminiBridgeInstalled) };")
        try expectEqual(boolField(bridgeCheck, "installed"), true, "GeminiBridgeScript must be installed on engine.webView")

        // 7A: Post-isFinal `streamError(message: "abort")` inside the 80ms DOM enrichment window.
        store.draft.text = "Post-final abort test"
        await store.send()
        let state7A = try await engineHost.evalDict("return { emitted: window.__postFinalAbortEmitted };")
        try expectEqual(boolField(state7A, "emitted"), true, "Post-isFinal abort must have fired inside the 80ms enrichment window")
        try expectEqual(store.lastErrorMessage, nil, "Post-isFinal xhr.abort() must never surface an error")
        try expectEqual(store.challengeBanner, nil)
        try expectEqual(store.streamingState, .idle)
        try expectEqual(store.turns.count, 1)
        try expectEqual(store.turns[0].assistantMarkdown, "Answer preserved across post-final abort")

        // 7B: Mid-stream WebChannel socket rotation (`xhr-1` -> `abort` + `streamEnd` -> `xhr-2` final).
        _ = try await engineHost.evalDict("window.__scenario = 'socket-rotation'; return { ok: true };")
        store.draft.text = "Socket rotation prompt"
        await store.send()
        let state7B = try await engineHost.evalDict("return { rotated: window.__rotationCompleted };")
        try expectEqual(boolField(state7B, "rotated"), true, "xhr-2 must have arrived after xhr-1 rotation")
        try expectEqual(store.lastErrorMessage, nil, "Mid-stream WebChannel socket rotation must complete without error")
        try expectEqual(store.challengeBanner, nil)
        try expectEqual(store.streamingState, .idle)
        try expectEqual(store.turns.count, 2)
        try expectEqual(store.turns[1].assistantMarkdown, "Part 1 from xhr-1 + Part 2 from xhr-2")

        // 7C: Unchanged-edit auto-routes to `regenerateLastTurn` instead of `editLastTurn`.
        store.beginEditingLastTurn()
        try expectEqual(store.draft.isEditing, true)
        try expectEqual(store.draft.text, "Socket rotation prompt")

        // Submit WITHOUT changing `store.draft.text`.
        await store.send()
        try expectEqual(store.draft.isEditing, false)
        try expectEqual(store.lastErrorMessage, nil, "Unchanged-edit auto-regenerate must succeed without error")
        try expectEqual(store.turns.count, 2)
        try expectEqual(store.turns[1].assistantMarkdown, "Regenerated seamlessly from unchanged edit")

        let logResult = try await engineHost.evalDict("return { log: window.__actionLog };")
        let actionLog = stringArrayField(logResult, "log")
        try expect(actionLog.contains("regenerate:tryAgain"), "Unchanged edit must trigger regenerateLastTurn (log: \(actionLog))")
        try expect(!actionLog.contains("edit:open"), "Unchanged edit must NOT invoke editLastTurn (log: \(actionLog))")
    }

    // -------------------------------------------------------------------------
    // Test 8: GeminiRenderSuppressor preserves animationend, visibilityState & occluded rAF
    // -------------------------------------------------------------------------
    await runTest("8. GeminiRenderSuppressor preserves animationend, visibilityState & occluded rAF") {
        let suppressedEngine = GeminiSessionEngine(
            websiteDataStore: .nonPersistent(),
            requestTimeout: .seconds(5),
            suppressRender: true
        )
        let suppressedHost = OccludedWebViewHost(existingWebView: suppressedEngine.webView)
        defer { suppressedHost.tearDown() }

        let suppressorHTML = """
        <!DOCTYPE html>
        <html>
        <head>
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline';">
          <style>
            @keyframes lgRevealBlock {
              from { opacity: 0; }
              to { opacity: 1; }
            }
            .streaming-reveal {
              animation: lgRevealBlock 300ms ease-out forwards;
            }
            .spinner-test {
              animation: lgRevealBlock 300ms infinite;
            }
          </style>
        </head>
        <body>
          <div id="reveal-target"></div>
          <mat-progress-spinner><div class="spinner-test"></div></mat-progress-spinner>
          <script>
            window.__animationEnded = false;
            window.__rafTickCount = 0;
            const target = document.getElementById('reveal-target');
            target.addEventListener('animationend', () => {
              window.__animationEnded = true;
            });
            target.classList.add('streaming-reveal');

            requestAnimationFrame(() => {
              window.__rafTickCount += 1;
              requestAnimationFrame(() => {
                window.__rafTickCount += 1;
              });
            });
            window.__fixtureReady = true;
          </script>
        </body>
        </html>
        """

        try await suppressedHost.loadHTMLAndWaitForMarker(suppressorHTML)
        try await Task.sleep(for: .milliseconds(120))

        let state = try await suppressedHost.evalDict("""
        const target = document.getElementById('reveal-target');
        const targetAnimName = target && window.getComputedStyle ? window.getComputedStyle(target).animationName : '';
        const targetAnimDur = target && window.getComputedStyle ? window.getComputedStyle(target).animationDuration : '';
        const spinner = document.querySelector('mat-progress-spinner .spinner-test');
        const spinnerAnim = spinner && window.getComputedStyle ? window.getComputedStyle(spinner).animationName : '';
        return {
            suppressorActive: Boolean(window.__lgRenderSuppressorActive),
            rafShimInstalled: Boolean(window.__lgRAFShimInstalled),
            visibilityState: String(document.visibilityState),
            docHidden: Boolean(document.hidden),
            targetAnimationName: String(targetAnimName || ''),
            targetAnimationDuration: String(targetAnimDur || ''),
            rafTickCount: Number(window.__rafTickCount || 0),
            spinnerAnimationName: String(spinnerAnim || '')
        };
        """)

        try expectEqual(boolField(state, "suppressorActive"), true, "Render suppressor must be active on lgtest:// origin")
        try expectEqual(boolField(state, "rafShimInstalled"), true, "Occluded rAF shim must be installed")
        try expectEqual(state["visibilityState"] as? String, "visible", "Suppressed hidden WKWebView must report visibilityState === 'visible'")
        try expectEqual(boolField(state, "docHidden"), false, "Suppressed hidden WKWebView must report document.hidden === false")
        try expectEqual(state["targetAnimationName"] as? String, "lgRevealBlock", "One-shot reveal animationName must NOT be clobbered to none")
        try expect(state["targetAnimationDuration"] as? String != "0s", "One-shot reveal animationDuration must remain non-zero (0.01ms) so animationend fires when unoccluded")
        try expect(intField(state, "rafTickCount") >= 2, "Occluded requestAnimationFrame callbacks must advance promptly")
        try expectEqual(state["spinnerAnimationName"] as? String, "none", "Infinite mat-progress-spinner animations must still be suppressed to none")
    }

    print("WebKit Behavioral Regression Summary: \(passedTests) passed, \(failedTests) failed.")
    return failedTests == 0 ? 0 : 1
}

// MARK: - Entry Point

@main
struct WebKitBehaviorTestRunner {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        var finished = false
        var exitCode: Int32 = 1

        let runnerTask = Task { @MainActor in
            exitCode = await runAllTests()
            finished = true
        }

        let overallDeadline = Date().addingTimeInterval(30.0)
        while !finished && Date() < overallDeadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }

        if !finished {
            runnerTask.cancel()
            fputs("FATAL: WebKit behavioral regression suite timed out after 30s.\n", stderr)
            exit(1)
        }

        exit(exitCode)
    }
}
