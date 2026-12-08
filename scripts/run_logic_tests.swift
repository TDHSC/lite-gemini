import AppKit
import Foundation

// Logic tests for app modules that need no network and no live WebKit page:
// URL routing, the streaming Markdown parser and its render cache, the
// Markdown/HTML conversation exporter, and the ChatSessionStore streaming
// state machine driven through a scripted mock ChatTransport.
//
// Built by scripts/run_swift_tests.sh as a generated SwiftPM package, because
// IncrementalMarkdownParser imports swift-markdown and the plain swiftc suites
// cannot link package dependencies.

// Compile-time shim for `LiquidGlassColors.canvasBackground` (no AppKit windows or NSApp ever created).
enum AppDelegate {
    static let geminiSurfaceNSColor = NSColor.windowBackgroundColor
}

// Compile-time shim for the `SettingsManager.shared` defaults in `QuickWorkspaceController.init`;
// the tests always inject their own getters, setters and idle delay.
final class SettingsManager {
    struct BackgroundTimeout {
        var seconds: TimeInterval?
    }

    static let shared = SettingsManager()
    var quickModeTemporaryChat = false
    var backgroundTimeout = BackgroundTimeout()
}

// MARK: - Minimal Test Harness

private struct TestFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

private var passedTests = 0
private var failedTests = 0

private nonisolated func expect(
    _ condition: @autoclosure () -> Bool,
    _ message: String,
    file: StaticString = #fileID,
    line: UInt = #line
) throws {
    if !condition() {
        throw TestFailure(message: "\(file):\(line) — \(message)")
    }
}

private nonisolated func expectEqual<T: Equatable>(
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

private nonisolated func unwrap<T>(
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

/// Polls `condition` until it holds, yielding the main actor between checks so store tasks can run.
private func waitUntil(
    _ description: String,
    timeout: Duration = .seconds(2),
    file: StaticString = #fileID,
    line: UInt = #line,
    _ condition: () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        if clock.now >= deadline {
            throw TestFailure(message: "\(file):\(line) — timed out waiting for: \(description)")
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}

private func runTest(_ name: String, _ body: @MainActor () async throws -> Void) async {
    do {
        try await body()
        passedTests += 1
        print("  [PASS] \(name)")
    } catch {
        failedTests += 1
        fputs("  [FAIL] \(name): \(error)\n", stderr)
    }
}

// MARK: - Markdown Fixture Helpers

private nonisolated func paragraphRuns(_ block: MarkdownBlock?) throws -> [MarkdownInlineRun] {
    guard let block, case .paragraph(let runs) = block.kind else {
        throw TestFailure(message: "expected a paragraph block, got \(String(describing: block?.kind))")
    }
    return runs
}

private nonisolated func listItems(_ block: MarkdownBlock?) throws -> (ordered: Bool, startIndex: Int, items: [MarkdownListItem]) {
    guard let block, case .list(let ordered, let startIndex, let items) = block.kind else {
        throw TestFailure(message: "expected a list block, got \(String(describing: block?.kind))")
    }
    return (ordered, startIndex, items)
}

private nonisolated func codeBlock(_ block: MarkdownBlock?) throws -> (language: String?, code: String, isClosed: Bool) {
    guard let block, case .codeBlock(let language, let code, let isClosed) = block.kind else {
        throw TestFailure(message: "expected a code block, got \(String(describing: block?.kind))")
    }
    return (language, code, isClosed)
}

private nonisolated func mathBlock(_ block: MarkdownBlock?) throws -> (latex: String, isClosed: Bool) {
    guard let block, case .mathBlock(let latex, let isClosed) = block.kind else {
        throw TestFailure(message: "expected a math block, got \(String(describing: block?.kind))")
    }
    return (latex, isClosed)
}

// MARK: - Mock ChatTransport

/// Scripted transport: every stream-returning call opens a fresh stream whose continuation the
/// test drives, and every call is recorded so tests can assert which transport path a store took.
@MainActor
private final class MockChatTransport: ChatTransport {
    var onEvent: (@MainActor (ChatTransportEvent) -> Void)?

    private(set) var calls: [String] = []
    private(set) var openedStreamCount = 0
    private(set) var lastPromptText: String?
    /// Returned by `loadHome`; `nil` makes it throw `notSignedIn`.
    var homeResult: HomeLoadResult?
    private var continuation: AsyncThrowingStream<StreamingDelta, Error>.Continuation?

    var stopCount: Int { calls.filter { $0 == "stop" }.count }

    private func openStream(_ call: String) -> AsyncThrowingStream<StreamingDelta, Error> {
        calls.append(call)
        openedStreamCount += 1
        let (stream, continuation) = AsyncThrowingStream<StreamingDelta, Error>.makeStream()
        self.continuation = continuation
        return stream
    }

    func yield(_ delta: StreamingDelta) {
        continuation?.yield(delta)
    }

    func finish(throwing error: (any Error)? = nil) {
        continuation?.finish(throwing: error)
        continuation = nil
    }

    func loadHome(authUser: Int?, temporaryChat: Bool) async throws -> HomeLoadResult {
        calls.append("loadHome")
        guard let homeResult else {
            throw ChatTransportError.notSignedIn
        }
        return homeResult
    }

    func loadConversation(id: String, authUser: Int?) async throws -> ConversationSnapshot {
        throw ChatTransportError.conversationNotFound(id: id)
    }

    func refreshRecentConversations() async throws -> [ConversationSummary] {
        []
    }

    func sendPrompt(
        text: String,
        attachments: [StagedAttachment],
        modelId: String?,
        isTemporaryChat: Bool
    ) -> AsyncThrowingStream<StreamingDelta, Error> {
        lastPromptText = text
        return openStream("send")
    }

    func stopStreaming() async {
        calls.append("stop")
    }

    func editLastTurn(newText: String) -> AsyncThrowingStream<StreamingDelta, Error> {
        lastPromptText = newText
        return openStream("edit")
    }

    func regenerateLastTurn() -> AsyncThrowingStream<StreamingDelta, Error> {
        openStream("regenerate")
    }

    func selectModel(id: String) async throws {
        calls.append("selectModel")
    }

    func setTemporaryChat(_ enabled: Bool) async throws {}

    func switchAccount(authUserIndex: Int) async throws -> HomeLoadResult {
        throw ChatTransportError.notSignedIn
    }

    func cancelPendingEdit() async {
        calls.append("cancelPendingEdit")
    }
}

private func makeStore(
    temporary: Bool = false,
    streamStartTimeout: Duration = .seconds(5)
) -> (ChatSessionStore, MockChatTransport) {
    let transport = MockChatTransport()
    let store = ChatSessionStore(
        transport: transport,
        initialTemporaryChat: temporary,
        accountScopeId: "acct-test",
        streamStartTimeout: streamStartTimeout,
        streamCoalesceInterval: .zero
    )
    return (store, transport)
}

/// Records every transport a lazily allocating surface creates and every one it releases.
@MainActor
private final class TransportLedger {
    private(set) var created: [MockChatTransport] = []
    private(set) var released: [MockChatTransport] = []
    /// Call log of each released transport at the moment it was released.
    private(set) var callsAtRelease: [[String]] = []
    var homeResult: HomeLoadResult?

    func make() -> any ChatTransport {
        let transport = MockChatTransport()
        transport.homeResult = homeResult
        created.append(transport)
        return transport
    }

    func release(_ transport: any ChatTransport) {
        guard let mock = transport as? MockChatTransport else {
            return
        }
        released.append(mock)
        callsAtRelease.append(mock.calls)
    }
}

private let signedInHome = HomeLoadResult(
    authState: .signedIn(
        active: AccountScope(email: "test@example.com", displayName: "Test"),
        available: []
    ),
    isTemporaryChat: true
)

/// Sends `prompt` and streams `reply` to completion, leaving one finished turn in the store.
private func sendCompletedTurn(
    _ store: ChatSessionStore,
    _ transport: MockChatTransport,
    prompt: String,
    reply: String,
    responseId: String,
    conversationId: String = "c_test"
) async throws {
    let streamsBefore = transport.openedStreamCount
    store.draft.text = prompt
    let sendTask = Task { await store.send() }
    try await waitUntil("send stream opened") { transport.openedStreamCount == streamsBefore + 1 }
    transport.yield(StreamingDelta(
        conversationId: conversationId,
        responseId: responseId,
        markdownSnapshot: reply,
        isFinal: true
    ))
    transport.finish()
    await sendTask.value
}

// MARK: - Test Suites

@main
struct LogicTestRunner {
    static func main() async {
        print("Running Lite Gemini Logic Tests (routing, Markdown, export, session store)...")

        // MARK: GeminiURLRoute

        await runTest("GeminiURLRoute parses app, conversation, gem and multi-account routes") {
            func route(_ string: String) throws -> GeminiURLRoute? {
                GeminiURLRoute.parse(try unwrap(URL(string: string), "bad URL literal \(string)"))
            }
            try expectEqual(try route("https://gemini.google.com/"), .newChat(authUser: nil))
            try expectEqual(try route("https://gemini.google.com/app"), .newChat(authUser: nil))
            try expectEqual(try route("https://gemini.google.com/app/abc123"), .conversation(id: "abc123", authUser: nil))
            try expectEqual(try route("https://gemini.google.com/u/2/app/abc123"), .conversation(id: "abc123", authUser: 2))
            try expectEqual(try route("https://GEMINI.google.com/app?authuser=1"), .newChat(authUser: 1))
            try expectEqual(
                try route("https://gemini.google.com/u/2/app/abc?authuser=3"),
                .conversation(id: "abc", authUser: 3),
                "?authuser= must win over the /u/<N>/ path prefix"
            )
            try expectEqual(try route("https://gemini.google.com/app?authuser=-1"), .newChat(authUser: nil), "negative authuser is ignored")
            try expectEqual(try route("https://gemini.google.com/gem/g1"), .gem(gemId: "g1", conversationId: nil, authUser: nil))
            try expectEqual(try route("https://gemini.google.com/u/1/gem/g1/c9"), .gem(gemId: "g1", conversationId: "c9", authUser: 1))
            try expectEqual(try route("https://gemini.google.com/gem"), nil, "gem route without an id")
            try expectEqual(try route("https://gemini.google.com/settings"), nil, "unknown path")
            try expectEqual(try route("https://example.com/app/abc"), nil, "foreign host")
            try expectEqual(try route("ftp://gemini.google.com/app"), nil, "unsupported scheme")
        }

        await runTest("GeminiURLRoute canonical URLs round-trip through parse and withAuthUser") {
            let samples: [GeminiURLRoute] = [
                .newChat(authUser: nil),
                .newChat(authUser: 0),
                .conversation(id: "c_42", authUser: nil),
                .conversation(id: "c_42", authUser: 3),
                .gem(gemId: "g1", conversationId: nil, authUser: 1),
                .gem(gemId: "g1", conversationId: "c7", authUser: nil),
            ]
            for sample in samples {
                try expectEqual(GeminiURLRoute.parse(sample.canonicalURL), sample, "round trip of \(sample.canonicalURL)")
            }
            try expectEqual(
                GeminiURLRoute.conversation(id: "c_42", authUser: 3).canonicalURL.absoluteString,
                "https://gemini.google.com/u/3/app/c_42"
            )
            try expectEqual(
                GeminiURLRoute.gem(gemId: "g1", conversationId: "c7", authUser: nil).withAuthUser(2),
                .gem(gemId: "g1", conversationId: "c7", authUser: 2)
            )
            try expectEqual(GeminiURLRoute.gem(gemId: "g1", conversationId: nil, authUser: nil).conversationId, nil)
        }

        // MARK: IncrementalMarkdownParser

        await runTest("Markdown blocks get positional ids and inline styles, code spans and links") {
            try expectEqual(IncrementalMarkdownParser.parse(""), [])

            let blocks = IncrementalMarkdownParser.parse(
                "# Title\n\nPlain **bold** _it_ ~~gone~~ `code` [link](https://example.com/x)\n\n---"
            )
            try expectEqual(blocks.map(\.id), ["b-0-h1", "b-1-p", "b-2-hr"])
            let runs = try paragraphRuns(blocks[safe: 1])
            let link = URL(string: "https://example.com/x")
            try expectEqual(runs, [
                MarkdownInlineRun(text: "Plain "),
                MarkdownInlineRun(text: "bold", style: .bold),
                MarkdownInlineRun(text: " "),
                MarkdownInlineRun(text: "it", style: .italic),
                MarkdownInlineRun(text: " "),
                MarkdownInlineRun(text: "gone", style: .strikethrough),
                MarkdownInlineRun(text: " "),
                MarkdownInlineRun(text: "code", kind: .inlineCode),
                MarkdownInlineRun(text: " "),
                MarkdownInlineRun(text: "link", linkURL: link),
            ])
        }

        await runTest("Markdown lists keep start index, task state and nested item ids") {
            let ordered = try listItems(IncrementalMarkdownParser.parse("3. three\n4. four").first)
            try expectEqual(ordered.ordered, true)
            try expectEqual(ordered.startIndex, 3)
            try expectEqual(ordered.items.map(\.id), ["b-0-ol-i0", "b-0-ol-i1"])

            let tasks = try listItems(IncrementalMarkdownParser.parse("- [x] done\n- [ ] todo\n- plain").first)
            try expectEqual(tasks.ordered, false)
            try expectEqual(tasks.items.map(\.taskState), [.checked, .unchecked, nil])
            try expectEqual(try paragraphRuns(tasks.items[safe: 0]?.blocks.first), [MarkdownInlineRun(text: "done")])
        }

        await runTest("Markdown tables carry bold headers, column alignment and inline cell runs") {
            let blocks = IncrementalMarkdownParser.parse("| A | B | C |\n|:--|:-:|--:|\n| 1 | `x` | 3 |")
            guard case .table(let headers, let alignments, let rows) = try unwrap(blocks.first, "no block").kind else {
                throw TestFailure(message: "expected a table, got \(blocks)")
            }
            try expectEqual(headers, [
                [MarkdownInlineRun(text: "A", style: .bold)],
                [MarkdownInlineRun(text: "B", style: .bold)],
                [MarkdownInlineRun(text: "C", style: .bold)],
            ])
            try expectEqual(alignments, [.left, .center, .right])
            try expectEqual(rows, [[
                [MarkdownInlineRun(text: "1")],
                [MarkdownInlineRun(text: "x", kind: .inlineCode)],
                [MarkdownInlineRun(text: "3")],
            ]])
        }

        await runTest("Streaming code fences report isClosed and keep earlier block ids stable") {
            let streaming = IncrementalMarkdownParser.parse("Intro\n\n```swift\nlet x = 1\n")
            try expectEqual(streaming.map(\.id), ["b-0-p", "b-1-code"])
            let open = try codeBlock(streaming.last)
            try expectEqual(open.language, "swift")
            try expectEqual(open.code, "let x = 1")
            try expectEqual(open.isClosed, false, "an unterminated fence is still streaming")

            let finished = IncrementalMarkdownParser.parse("Intro\n\n```swift\nlet x = 1\n```\n\nOutro")
            try expectEqual(finished.map(\.id), ["b-0-p", "b-1-code", "b-2-p"])
            try expectEqual(try codeBlock(finished[safe: 1]).isClosed, true)
            try expectEqual(finished[safe: 0], streaming[safe: 0], "prefix block must not change as the stream grows")

            let nested = try listItems(IncrementalMarkdownParser.parse("- step\n\n  ```bash\n  ls\n").first)
            let nestedCode = try codeBlock(nested.items.last?.blocks.last)
            try expectEqual(nestedCode.isClosed, false, "unterminated fence inside a list item is marked open")
            try expectEqual(nestedCode.code, "ls")
        }

        await runTest("Inline math survives emphasis characters; currency, escapes and code spans stay text") {
            let math = try paragraphRuns(IncrementalMarkdownParser.parse("Sum $a_1 + b_1$ and $x*y*z$ done").first)
            try expectEqual(math, [
                MarkdownInlineRun(text: "Sum "),
                MarkdownInlineRun(text: "a_1 + b_1", kind: .inlineMath),
                MarkdownInlineRun(text: " and "),
                MarkdownInlineRun(text: "x*y*z", kind: .inlineMath),
                MarkdownInlineRun(text: " done"),
            ])

            let currency = try paragraphRuns(IncrementalMarkdownParser.parse("It costs $5 to $10 today").first)
            try expectEqual(currency, [MarkdownInlineRun(text: "It costs $5 to $10 today")])

            let escaped = try paragraphRuns(IncrementalMarkdownParser.parse(#"Price \$x\$ here"#).first)
            try expect(!escaped.contains { $0.kind == .inlineMath }, "escaped dollars must not open math: \(escaped)")

            let codeSpan = try paragraphRuns(IncrementalMarkdownParser.parse("Use `$HOME` path").first)
            try expectEqual(codeSpan, [
                MarkdownInlineRun(text: "Use "),
                MarkdownInlineRun(text: "$HOME", kind: .inlineCode),
                MarkdownInlineRun(text: " path"),
            ])
        }

        await runTest("Display math blocks close, stream open, and nest inside blockquotes") {
            let closed = IncrementalMarkdownParser.parse("Before\n\n$$\n\\frac{a}{b}\n$$\n\nAfter")
            try expectEqual(closed.map(\.id), ["b-0-p", "b-1-math", "b-2-p"])
            let closedMath = try mathBlock(closed[safe: 1])
            try expectEqual(closedMath.latex, "\\frac{a}{b}")
            try expectEqual(closedMath.isClosed, true)

            let streaming = try mathBlock(IncrementalMarkdownParser.parse("$$\nE = mc^2").last)
            try expectEqual(streaming.latex, "E = mc^2")
            try expectEqual(streaming.isClosed, false)

            let quoted = IncrementalMarkdownParser.parse("> $$\n> x^2\n> $$")
            guard case .blockquote(let inner) = try unwrap(quoted.first, "no block").kind else {
                throw TestFailure(message: "expected a blockquote, got \(quoted)")
            }
            try expectEqual(try mathBlock(inner.first).latex, "x^2")
        }

        await runTest("LaTeX \\( \\) and \\[ \\] delimiters normalize to math outside code") {
            let inline = try paragraphRuns(IncrementalMarkdownParser.parse(#"Area \(\pi r^2\) units"#).first)
            try expectEqual(inline, [
                MarkdownInlineRun(text: "Area "),
                MarkdownInlineRun(text: #"\pi r^2"#, kind: .inlineMath),
                MarkdownInlineRun(text: " units"),
            ])

            let display = try mathBlock(IncrementalMarkdownParser.parse(#"\[ \int_0^1 x\,dx \]"#).first)
            try expectEqual(display.latex, #"\int_0^1 x\,dx"#)
            try expectEqual(display.isClosed, true)

            let fenced = "```latex\n\\(keep\\)\n```"
            try expectEqual(IncrementalMarkdownParser.normalizeLaTeXDelimiters(fenced), fenced, "code fences are untouched")
            try expectEqual(
                IncrementalMarkdownParser.normalizeLaTeXDelimiters(#"see `\(x\)` and \(y\)"#),
                #"see `\(x\)` and $y$"#,
                "inline code spans are untouched"
            )
        }

        await runTest("CRLF input, <br> tags and contentHash are deterministic") {
            try expectEqual(
                IncrementalMarkdownParser.parse("# A\r\n\r\nB\r\n"),
                IncrementalMarkdownParser.parse("# A\n\nB\n")
            )
            let br = try paragraphRuns(IncrementalMarkdownParser.parse("one<br>two").first)
            try expectEqual(br, [MarkdownInlineRun(text: "one\ntwo")])

            // FNV-1a 64-bit reference vectors.
            try expectEqual(IncrementalMarkdownParser.contentHash(for: ""), 0xcbf2_9ce4_8422_2325)
            try expectEqual(IncrementalMarkdownParser.contentHash(for: "a"), 0xaf63_dc4c_8601_ec8c)
        }

        await runTest("containsPythonCode only matches fenced python, py and python3 blocks") {
            try expect(IncrementalMarkdownParser.containsPythonCode(in: "```python\nprint(1)\n```"), "python fence")
            try expect(IncrementalMarkdownParser.containsPythonCode(in: "~~~py title=x\nprint(1)\n~~~"), "py fence with info")
            try expect(IncrementalMarkdownParser.containsPythonCode(in: "- item\n\n  ```Python3\n  x\n  ```"), "nested python3")
            try expect(!IncrementalMarkdownParser.containsPythonCode(in: "```pythonic\nx\n```"), "pythonic is not python")
            try expect(!IncrementalMarkdownParser.containsPythonCode(in: "I like python and `py` code"), "prose and inline code")
        }

        // MARK: MarkdownRenderCache

        await runTest("MarkdownRenderCache hits on identical content, re-parses streaming growth and evicts LRU") {
            let cache = MarkdownRenderCache(maxEntries: 2)
            let first = cache.blocks(for: "Hello", turnId: "t1")
            _ = cache.blocks(for: "Hello", turnId: "t1")
            try expectEqual(cache.cacheHits, 1)
            try expectEqual(cache.cacheMisses, 1)

            let grown = cache.blocks(for: "Hello world", turnId: "t1")
            try expect(grown != first, "grown snapshot must be re-parsed")
            try expectEqual(cache.cacheMisses, 2)
            try expectEqual(cache.entryCount, 1, "a streaming turn overwrites its own slot")

            _ = cache.blocks(for: "Second", turnId: "t2")
            _ = cache.blocks(for: "Hello world", turnId: "t1") // touch t1 so t2 is least recent
            _ = cache.blocks(for: "Third", turnId: "t3")
            try expectEqual(cache.entryCount, 2)
            try expect(cache.cachedKey(forTurnId: "t2") == nil, "least recently used slot is evicted")
            try expect(cache.cachedKey(forTurnId: "t1") != nil, "recently touched slot survives")

            _ = cache.blocks(for: "Part B", turnId: "t1", partIndex: 1)
            cache.invalidate(turnId: "t1")
            try expect(cache.cachedKey(forTurnId: "t1") == nil, "invalidate drops part 0")
            try expect(cache.cachedKey(forTurnId: "t1", partIndex: 1) == nil, "invalidate drops every part")
            try expectEqual(cache.blocks(for: "", turnId: "t9"), [])
        }

        // MARK: MarkdownProseLayout

        func proseSegments(_ markdown: String) -> [MarkdownProseSegment] {
            MarkdownProseLayout.segments(for: IncrementalMarkdownParser.parse(markdown), style: MarkdownProseStyle())
        }

        func fullCopyText(_ content: NSAttributedString) -> String {
            MarkdownProseLayout.copyText(in: content, range: NSRange(location: 0, length: content.length))
        }

        await runTest("MarkdownProseLayout merges prose blocks and splits only at code, tables and display math") {
            let segments = proseSegments("""
            # Title

            Intro paragraph.

            - one
            - two

            > quoted

            ```swift
            let x = 1
            ```

            After code.

            | a | b |
            |---|---|
            | 1 | 2 |

            $$
            x^2
            $$

            Tail.
            """)
            let kinds = segments.map { segment -> String in
                switch segment {
                case .prose: return "prose"
                case .block(let block, _):
                    switch block.kind {
                    case .codeBlock: return "code"
                    case .table: return "table"
                    case .mathBlock: return "math"
                    default: return "other"
                    }
                }
            }
            try expectEqual(kinds, ["prose", "code", "prose", "table", "math", "prose"])
            try expectEqual(Set(segments.map(\.id)).count, segments.count, "segment ids are unique")

            guard case .prose(_, let first) = segments[0] else {
                throw TestFailure(message: "first segment must be prose")
            }
            try expectEqual(first.string, "Title\nIntro paragraph.\n\t•\tone\n\t•\ttwo\nquoted")
            try expectEqual(fullCopyText(first), "Title\n\nIntro paragraph.\n\n- one\n- two\n\nquoted")

            let quoteStart = (first.string as NSString).range(of: "quoted").location
            let bars = first.attribute(.liteGeminiQuoteBars, at: quoteStart, effectiveRange: nil) as? [MarkdownProseQuoteBar]
            try expectEqual(bars?.count, 1, "quote paragraph carries its bar")
            try expect(first.attribute(.liteGeminiQuoteBars, at: 0, effectiveRange: nil) == nil, "heading has no bar")
        }

        await runTest("MarkdownProseLayout copies ordered, nested and task lists as Markdown-style text") {
            let segments = proseSegments("""
            3. three
            4. four
               - nested
            - [x] done
            - [ ] todo
            """)
            try expectEqual(segments.count, 1)
            guard case .prose(_, let content) = segments[0] else {
                throw TestFailure(message: "expected one prose segment")
            }
            try expectEqual(fullCopyText(content), "3. three\n4. four\n    - nested\n\n- [x] done\n- [ ] todo")
        }

        await runTest("MarkdownProseLayout copies inline code and inline math without padding or attachments") {
            let segments = proseSegments("Use `swift build` and $a^2$ here.\n\n---\n\nNext")
            guard case .prose(_, let content) = segments.first, segments.count == 1 else {
                throw TestFailure(message: "expected one prose segment")
            }
            try expectEqual(fullCopyText(content), "Use swift build and $a^2$ here.\n\n---\n\nNext")
            let codeRange = (content.string as NSString).range(of: "swift build")
            let partial = MarkdownProseLayout.copyText(in: content, range: NSRange(location: 0, length: 3))
            try expectEqual(partial, "Use")
            try expect(codeRange.location != NSNotFound, "inline code text is present in the view string")
        }

        await runTest("MarkdownProseLayout pads inline code with no-break spaces and a drawn pill, not .backgroundColor") {
            let segments = proseSegments("拿 `maxSum` 去减 `nums[left]`")
            guard case .prose(_, let content) = segments.first, segments.count == 1 else {
                throw TestFailure(message: "expected one prose segment")
            }
            let string = content.string as NSString
            let code = string.range(of: "maxSum")
            try expect(code.location != NSNotFound, "inline code text is present")
            try expectEqual(string.substring(with: NSRange(location: code.location - 1, length: 1)), "\u{202F}")
            try expectEqual(string.substring(with: NSRange(location: NSMaxRange(code), length: 1)), "\u{202F}")
            try expect(!content.string.contains("\u{2009}"), "no breakable thin-space padding")

            var pillRuns = 0
            content.enumerateAttribute(.liteGeminiInlineBackground, in: NSRange(location: 0, length: content.length)) { value, _, _ in
                if value is MarkdownProseInlineBackground { pillRuns += 1 }
            }
            try expectEqual(pillRuns, 2, "one pill run per code span")
            var nativeBackground = false
            content.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: content.length)) { value, _, _ in
                if value != nil { nativeBackground = true }
            }
            try expect(!nativeBackground, ".backgroundColor fills to the line edge when a run wraps")
        }

        await runTest("MarkdownProseLayout indents a code block nested in a list item") {
            let segments = proseSegments("""
            - item

              ```
              code
              ```
            - next
            """)
            try expectEqual(segments.count, 3)
            guard case .block(_, let indent) = segments[1] else {
                throw TestFailure(message: "second segment must be the code block")
            }
            try expectEqual(indent, 24, "2pt list inset + 14pt bullet column + 8pt gutter")
        }

        // MARK: ConversationDocumentExporter

        await runTest("Exporter Markdown resolves titles, attachments, images, artifacts and sources") {
            let attachment = StagedAttachmentSummary(filename: "data.csv", mimeType: "text/csv", byteCount: 10, isImage: false)
            let image = ImageAttachment(
                id: "img1",
                url: try unwrap(URL(string: "https://img.example/cat.png"), "url"),
                suggestedFilename: "cat.png"
            )
            let code = ArtifactCardInfo(
                id: "a1",
                kind: .canvas,
                title: "Script",
                content: "print('```')",
                language: "python"
            )
            let citations = [
                CitationLink(id: "s1", title: "Docs", url: try unwrap(URL(string: "https://docs.example/a"), "url")),
                CitationLink(id: "s2", title: " ", url: try unwrap(URL(string: "https://news.example/b"), "url")),
            ]
            let turn = ChatTurn(
                id: "t1",
                userPrompt: "  Explain this\nsecond line  ",
                userAttachments: [attachment],
                assistantParts: [.markdown("Here you go."), .inlineImage(image), .unsupportedArtifact(code)],
                citations: citations
            )
            let second = ChatTurn(id: "t2", userPrompt: "Thanks", assistantParts: [.markdown("Welcome")])

            let markdown = ConversationDocumentExporter.formatConversationMarkdown(
                title: "   ",
                conversationId: " c_abc ",
                turns: [turn, second]
            )
            let expected = """
            # Explain this

            > Conversation ID: `c_abc`

            **User**

            _Attachments: data.csv_

            Explain this
            second line

            **Gemini**

            Here you go.

            ![cat.png](https://img.example/cat.png)

            ### Script

            ````python
            print('```')
            ````

            **Sources**

            - [Docs](https://docs.example/a)
            - [news.example](https://news.example/b)

            ---

            **User**

            Thanks

            **Gemini**

            Welcome

            """
            try expectEqual(markdown, expected)

            let longPrompt = String(repeating: "x", count: 100)
            let single = ConversationDocumentExporter.formatTurnMarkdown(
                title: "",
                turn: ChatTurn(id: "t3", userPrompt: longPrompt)
            )
            try expect(single.hasPrefix("# " + String(repeating: "x", count: 72) + "…\n"), "long fallback titles truncate to 72 chars: \(single)")
            try expectEqual(
                ConversationDocumentExporter.formatConversationMarkdown(title: "", conversationId: nil, turns: []),
                "# Gemini Conversation\n"
            )
        }

        await runTest("Exporter filenames strip path characters, collapse whitespace and keep one extension") {
            try expectEqual(ConversationDocumentExporter.sanitizedFilename(from: "a/b:c*d", fileExtension: "md"), "a-b-c-d.md")
            try expectEqual(ConversationDocumentExporter.sanitizedFilename(from: "  many   spaces\there ", fileExtension: "md"), "many spaces-here.md")
            try expectEqual(ConversationDocumentExporter.sanitizedFilename(from: "   ", fileExtension: "PDF"), "Gemini Chat.pdf")
            try expectEqual(ConversationDocumentExporter.sanitizedFilename(from: "Notes.MD", fileExtension: "md"), "Notes.MD")
            let long = ConversationDocumentExporter.sanitizedFilename(from: String(repeating: "y", count: 120), fileExtension: "md")
            try expectEqual(long, String(repeating: "y", count: 80) + ".md")
        }

        await runTest("Exporter printable HTML escapes user text and drops non-web link schemes") {
            let turn = ChatTurn(
                id: "t1",
                userPrompt: "<script>alert(1)</script>",
                assistantParts: [.markdown(
                    "[safe](https://ok.example) [bad](javascript:alert(1))\n\n"
                    + "3. three\n\n- [x] done\n\n| L | R |\n|:--|--:|\n| a | b |\n\n```html\n<b>x</b>\n```"
                )],
                citations: [CitationLink(id: "s1", title: "Evil", url: try unwrap(URL(string: "javascript:alert(2)"), "url"))]
            )
            let html = ConversationDocumentExporter.renderPrintableHTML(title: "A & B", conversationId: "c<1>", turns: [turn])

            try expect(html.contains("<title>A &amp; B</title>"), "title is escaped")
            try expect(html.contains("ID: <code>c&lt;1&gt;</code>"), "conversation id is escaped")
            try expect(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"), "prompt is escaped")
            try expect(!html.contains("<script>alert"), "raw prompt markup must not survive")
            try expect(html.contains("<a href=\"https://ok.example\">safe</a>"), "https links are kept")
            try expect(!html.contains("javascript:"), "javascript: links are dropped from markdown and citations")
            try expect(html.contains("<li>Evil</li>"), "unsafe citation renders as plain text")
            try expect(html.contains("<ol start=\"3\">"), "ordered list start index is preserved")
            try expect(html.contains("&#9745; "), "checked task item renders a checkbox")
            try expect(html.contains("<th style=\"text-align:left;\">") && html.contains("<td style=\"text-align:right;\">"), "table alignment")
            try expect(html.contains("<pre><code>&lt;b&gt;x&lt;/b&gt;</code></pre>"), "code block content is escaped")

            let empty = ConversationDocumentExporter.renderPrintableHTML(title: "", conversationId: nil, turns: [])
            try expect(empty.contains("No messages in this conversation."), "empty conversation note")
        }

        // MARK: ChatSessionStore

        await runTest("Store send: optimistic turn, streamed reply, canonical ids, title and completion hook") {
            let (store, transport) = makeStore()
            var completed: [ConversationSnapshot] = []
            var firstSendCount = 0
            store.onConversationCompleted = { completed.append($0) }
            store.onFirstSendAttempted = { firstSendCount += 1 }

            store.draft.text = "Hello there\nmore"
            let sendTask = Task { await store.send() }
            try await waitUntil("send stream opened") { transport.openedStreamCount == 1 }

            try expectEqual(store.draft.text, "", "draft clears optimistically")
            try expectEqual(store.turns.count, 1)
            try expect(store.turns[0].id.hasPrefix("optimistic-"), "optimistic turn id")
            guard case .awaitingFirstDelta = store.streamingState else {
                throw TestFailure(message: "expected awaitingFirstDelta, got \(store.streamingState)")
            }
            try expectEqual(firstSendCount, 1)

            transport.yield(StreamingDelta(conversationId: "c_1", responseId: "r_1", markdownSnapshot: "Hi"))
            try await waitUntil("first delta flushed") { store.turns.first?.assistantMarkdown == "Hi" }
            try expectEqual(store.streamingState.activeTurnId, "r_1")

            transport.yield(StreamingDelta(conversationId: "c_1", responseId: "r_1", markdownSnapshot: "Hi there", isFinal: true))
            transport.finish()
            await sendTask.value

            try expectEqual(store.streamingState, .idle)
            try expectEqual(store.turns.map(\.id), ["r_1"])
            try expectEqual(store.turns[0].assistantMarkdown, "Hi there")
            try expectEqual(store.turns[0].isThinkingComplete, true)
            try expectEqual(store.conversationId, "c_1")
            try expectEqual(store.title, "Hello there")
            try expectEqual(store.lastErrorMessage, nil)
            try expectEqual(transport.lastPromptText, "Hello there\nmore")
            try expectEqual(completed.map(\.conversationId), ["c_1"])
            try expectEqual(completed.first?.accountScopeId, "acct-test")
        }

        await runTest("Store temporary chat never adopts a conversation id or reports completion") {
            let (store, transport) = makeStore(temporary: true)
            var completedCount = 0
            store.onConversationCompleted = { _ in completedCount += 1 }
            try await sendCompletedTurn(store, transport, prompt: "Secret", reply: "Ok", responseId: "r_t")
            try expectEqual(store.conversationId, nil)
            try expectEqual(completedCount, 0)
            try expectEqual(store.turns.map(\.id), ["r_t"])
        }

        await runTest("Store failure before the first delta removes the turn and restores the draft") {
            let (store, transport) = makeStore()
            store.draft.text = "Hello"
            let sendTask = Task { await store.send() }
            try await waitUntil("send stream opened") { transport.openedStreamCount == 1 }
            transport.finish(throwing: ChatTransportError.networkError(message: "offline"))
            await sendTask.value

            try expectEqual(store.turns.count, 0)
            try expectEqual(store.draft.text, "Hello")
            try expectEqual(store.lastErrorMessage, "offline")
            try expectEqual(store.streamingState, .idle)
        }

        await runTest("Store empty completion rolls back and reports an empty response") {
            let (store, transport) = makeStore()
            store.draft.text = "Hello"
            let sendTask = Task { await store.send() }
            try await waitUntil("send stream opened") { transport.openedStreamCount == 1 }
            transport.finish()
            await sendTask.value

            try expectEqual(store.turns.count, 0)
            try expectEqual(store.draft.text, "Hello")
            try expectEqual(store.lastErrorMessage, "Gemini returned an empty response.")
        }

        await runTest("Store stream-start timeout rolls back, raises a fallback banner and stops the transport") {
            let (store, transport) = makeStore(streamStartTimeout: .milliseconds(50))
            store.draft.text = "Hello"
            await store.send()

            try expectEqual(store.turns.count, 0)
            try expectEqual(store.draft.text, "Hello")
            try expectEqual(store.challengeBanner?.kind, .bridgeFallback)
            try expectEqual(store.lastErrorMessage, ChatTransportError.streamStartTimeout.errorDescription)
            try await waitUntil("transport stopped after timeout") { transport.stopCount == 1 }
            try expectEqual(store.streamingState, .idle)
        }

        await runTest("Store stop before the first delta rolls back; stop after it keeps the partial reply") {
            let (store, transport) = makeStore()
            store.draft.text = "First"
            let earlyTask = Task { await store.send() }
            try await waitUntil("send stream opened") { transport.openedStreamCount == 1 }
            await store.stop()
            await earlyTask.value
            try expectEqual(store.turns.count, 0)
            try expectEqual(store.draft.text, "First")
            try expectEqual(transport.stopCount, 1)

            let lateTask = Task { await store.send() }
            try await waitUntil("second send stream opened") { transport.openedStreamCount == 2 }
            transport.yield(StreamingDelta(responseId: "r_p", thinkingText: "hmm", markdownSnapshot: "Partial"))
            try await waitUntil("partial delta flushed") { store.turns.first?.assistantMarkdown == "Partial" }
            await store.stop()
            await lateTask.value

            try expectEqual(store.turns.count, 1)
            try expectEqual(store.turns[0].assistantMarkdown, "Partial")
            try expectEqual(store.turns[0].isThinkingComplete, true, "stopped turn no longer shows thinking")
            try expectEqual(store.draft.text, "")
            try expectEqual(store.lastErrorMessage, nil)
            try expectEqual(transport.stopCount, 2)
            try expectEqual(store.streamingState, .idle)
        }

        await runTest("Store failure after a partial reply keeps it and surfaces the error") {
            let (store, transport) = makeStore()
            store.draft.text = "Hello"
            let sendTask = Task { await store.send() }
            try await waitUntil("send stream opened") { transport.openedStreamCount == 1 }
            transport.yield(StreamingDelta(responseId: "r_1", markdownSnapshot: "Half"))
            try await waitUntil("partial delta flushed") { store.turns.first?.assistantMarkdown == "Half" }
            transport.finish(throwing: ChatTransportError.networkError(message: "dropped"))
            await sendTask.value

            try expectEqual(store.turns.count, 1)
            try expectEqual(store.turns[0].assistantMarkdown, "Half")
            try expectEqual(store.draft.text, "")
            try expectEqual(store.lastErrorMessage, "dropped")
        }

        await runTest("Store challenge error sets the challenge banner") {
            let (store, transport) = makeStore()
            let banner = ChallengeBannerState(kind: .reauthRequired, message: "Sign in again")
            store.draft.text = "Hello"
            let sendTask = Task { await store.send() }
            try await waitUntil("send stream opened") { transport.openedStreamCount == 1 }
            transport.finish(throwing: ChatTransportError.challengeRequired(banner))
            await sendTask.value

            try expectEqual(store.challengeBanner, banner)
            try expectEqual(store.lastErrorMessage, "Sign in again")
            try expectEqual(store.draft.text, "Hello")
        }

        await runTest("Store ignores a second send while a stream is active") {
            let (store, transport) = makeStore()
            store.draft.text = "One"
            let sendTask = Task { await store.send() }
            try await waitUntil("send stream opened") { transport.openedStreamCount == 1 }

            store.draft.text = "Two"
            await store.send()
            try expectEqual(transport.openedStreamCount, 1)
            try expectEqual(store.draft.text, "Two", "the queued draft is left for the user")
            try expectEqual(store.turns.count, 1)

            transport.yield(StreamingDelta(responseId: "r_1", markdownSnapshot: "Done", isFinal: true))
            transport.finish()
            await sendTask.value
        }

        await runTest("Store regenerate failure restores the original turn and model selection") {
            let (store, transport) = makeStore()
            try await sendCompletedTurn(store, transport, prompt: "Q", reply: "Original answer", responseId: "r_1")
            let original = try unwrap(store.turns.first, "completed turn")
            store.selectedModelId = "model-a"

            let regenTask = Task { await store.regenerateLatestTurn(variant: .tryAgain, modelId: "model-b") }
            try await waitUntil("regenerate stream opened") { transport.openedStreamCount == 2 }
            try expectEqual(transport.calls.last, "regenerate")
            try expectEqual(store.selectedModelId, "model-b")
            try expectEqual(store.turns[0].assistantParts, [], "reply clears while regenerating")

            transport.finish(throwing: ChatTransportError.networkError(message: "nope"))
            await regenTask.value

            try expectEqual(store.turns, [original])
            try expectEqual(store.selectedModelId, "model-a")
            try expectEqual(store.lastErrorMessage, "nope")
        }

        await runTest("Store unchanged edit becomes a regenerate; a failed real edit restores turn and draft") {
            let (store, transport) = makeStore()
            try await sendCompletedTurn(store, transport, prompt: "Original", reply: "Answer", responseId: "r_1")
            let original = try unwrap(store.turns.first, "completed turn")

            store.beginEditingLastTurn()
            try expectEqual(store.draft.text, "Original")
            try expectEqual(store.draft.editingTurnId, "r_1")
            let unchangedTask = Task { await store.send() }
            try await waitUntil("regenerate stream opened") { transport.openedStreamCount == 2 }
            try expectEqual(Array(transport.calls.suffix(2)), ["cancelPendingEdit", "regenerate"])
            try expect(!transport.calls.contains("edit"), "unchanged prompt must not submit an edit")
            transport.yield(StreamingDelta(responseId: "r_2", markdownSnapshot: "Answer 2", isFinal: true))
            transport.finish()
            await unchangedTask.value
            try expectEqual(store.turns.map(\.id), ["r_2"])

            let beforeEdit = try unwrap(store.turns.first, "regenerated turn")
            store.beginEditingLastTurn()
            store.draft.text = "Changed"
            let editTask = Task { await store.send() }
            try await waitUntil("edit stream opened") { transport.openedStreamCount == 3 }
            try expectEqual(transport.calls.last, "edit")
            try expectEqual(transport.lastPromptText, "Changed")
            try expectEqual(store.turns[0].userPrompt, "Changed")
            transport.finish(throwing: ChatTransportError.networkError(message: "edit failed"))
            await editTask.value

            try expectEqual(store.turns, [beforeEdit])
            try expectEqual(store.draft.text, "Changed")
            try expectEqual(store.draft.editingTurnId, "r_2", "edit mode is restored so the user can retry")
            try expect(original.id != beforeEdit.id, "sanity: regenerate replaced the turn id")
        }

        // MARK: Idle transport release (Btw, Quick Mode)

        await runTest("Transport slot creates lazily, releases after the idle delay and recreates on demand") {
            let ledger = TransportLedger()
            let slot = IdleReleasingTransportSlot(makeTransport: ledger.make, onRelease: ledger.release)
            var willReleaseCount = 0
            slot.willRelease = { willReleaseCount += 1 }

            try expect(slot.transport == nil, "nothing is created before first use")
            slot.scheduleRelease(after: .milliseconds(10))
            try expect(!slot.hasScheduledRelease, "scheduling with no transport is a no-op")

            let first = slot.acquire()
            try expect(first.isNew, "first acquire creates")
            try expect(!slot.acquire().isNew, "second acquire reuses")
            first.transport.onEvent = { _ in }

            slot.scheduleRelease(after: .milliseconds(20))
            try await waitUntil("idle release") { ledger.released.count == 1 }
            try expect(slot.transport == nil, "slot is empty after release")
            try expect(first.transport.onEvent == nil, "released transport no longer reports events")
            try expectEqual(willReleaseCount, 1)

            let second = slot.acquire()
            try expect(second.isNew, "acquire after a release builds a fresh transport")
            try expectEqual(ledger.created.count, 2)
        }

        await runTest("Transport slot keeps the transport when reacquired, busy, or told never to release") {
            let ledger = TransportLedger()
            let slot = IdleReleasingTransportSlot(makeTransport: ledger.make, onRelease: ledger.release)
            _ = slot.acquire()

            slot.scheduleRelease(after: .milliseconds(20))
            _ = slot.acquire()
            try expect(!slot.hasScheduledRelease, "acquire cancels a pending release")

            var busy = true
            slot.scheduleRelease(after: .milliseconds(10)) { !busy }
            try await waitUntil("busy check ran") { !slot.hasScheduledRelease }
            try expectEqual(ledger.released.count, 0, "a busy surface keeps its transport")

            slot.scheduleRelease(after: nil)
            try expect(!slot.hasScheduledRelease, "a nil delay never schedules")

            busy = false
            slot.release(stopStreamingFirst: true)
            try await waitUntil("stop-then-release") { ledger.released.count == 1 }
            try expectEqual(ledger.callsAtRelease[0], ["stop"], "the stream is stopped before the host unmounts the page")
        }

        await runTest("Btw releases its page after closing idle and rebuilds context on a fresh one") {
            let ledger = TransportLedger()
            ledger.homeResult = signedInHome
            let btw = BtwSessionStore(
                makeEphemeralTransport: ledger.make,
                onTearDownTransport: ledger.release,
                idleTeardownInterval: .milliseconds(30),
                streamCoalesceInterval: .zero
            )

            @MainActor func askAndFinish(_ question: String, transportIndex: Int) async throws {
                btw.inputText = question
                btw.sendCurrentInput(mainTurns: [])
                try await waitUntil("btw stream opened") {
                    ledger.created.count > transportIndex && ledger.created[transportIndex].openedStreamCount > 0
                }
                let transport = ledger.created[transportIndex]
                transport.yield(StreamingDelta(responseId: "r_\(question)", markdownSnapshot: "Answer", isFinal: true))
                transport.finish()
                try await waitUntil("btw turn finished") { !btw.isGenerating }
            }

            btw.open(mainTurns: [])
            try await askAndFinish("first", transportIndex: 0)
            btw.close()
            try await Task.sleep(for: .milliseconds(5))
            try expectEqual(ledger.released.count, 0, "closing with history waits for the idle delay")
            try await waitUntil("btw idle release") { ledger.released.count == 1 }

            btw.open(mainTurns: [])
            try await askAndFinish("second", transportIndex: 1)
            try expectEqual(ledger.created.count, 2)
            try expect(ledger.created[1].calls.contains("loadHome"), "the fresh page is bootstrapped again")
            try expectEqual(btw.entries.count, 2, "history survives the page release")
        }

        await runTest("Quick Mode releases its page when hidden past the delay and expires a temporary chat") {
            let ledger = TransportLedger()
            var temporaryPreference = true
            let quick = QuickWorkspaceController(
                transportFactory: ledger.make,
                onReleaseTransport: ledger.release,
                idleReleaseDelay: { .milliseconds(30) },
                quickModeTempGetter: { temporaryPreference },
                quickModeTempSetter: { temporaryPreference = $0 },
                streamCoalesceInterval: .zero
            )

            quick.triggerNewQuickChat()
            try expect(quick.isVisible, "summon shows the bar")
            let store = try unwrap(quick.activeSessionIfLoaded, "summon creates the session")
            try expectEqual(ledger.created.count, 1)

            try await sendCompletedTurn(store, ledger.created[0], prompt: "Hi", reply: "Hello", responseId: "r_1")
            try expectEqual(quick.phase, .expanded)

            await quick.closeQuickWindow()
            try expect(quick.mostRecentQuickSession != nil, "closing archives the chat")
            try await waitUntil("quick idle release") { ledger.released.count == 1 }
            try expect(quick.activeSessionIfLoaded == nil, "the session bound to the released page is dropped")
            try expectEqual(quick.phase, .barOnly)
            try expect(quick.mostRecentQuickSession == nil, "a temporary chat cannot be continued on a new page")

            quick.triggerRecentQuickChat()
            try expectEqual(ledger.created.count, 2, "the next summon builds a fresh page")
            try expectEqual(quick.phase, .barOnly, "Recent Quick Chat falls back to a new chat")
            try expect(quick.activeSessionIfLoaded?.hasTurns == false, "the new chat starts empty")
        }

        await runTest("Quick Mode keeps its page while shown and carries an unsent draft across a release") {
            let ledger = TransportLedger()
            var temporaryPreference = false
            let quick = QuickWorkspaceController(
                transportFactory: ledger.make,
                onReleaseTransport: ledger.release,
                idleReleaseDelay: { .milliseconds(30) },
                quickModeTempGetter: { temporaryPreference },
                quickModeTempSetter: { temporaryPreference = $0 },
                streamCoalesceInterval: .zero
            )

            quick.triggerNewQuickChat()
            quick.dismissPreSendBar()
            quick.triggerNewQuickChat()
            try expect(quick.isVisible, "re-summoned before the delay")
            try await Task.sleep(for: .milliseconds(60))
            try expectEqual(ledger.released.count, 0, "showing the panel cancels the pending release")

            let store = try unwrap(quick.activeSessionIfLoaded, "session")
            store.draft.text = "unsent question"
            quick.dismissPreSendBar()
            try await waitUntil("quick idle release") { ledger.released.count == 1 }

            quick.triggerNewQuickChat()
            let fresh = try unwrap(quick.activeSessionIfLoaded, "fresh session")
            try expect(fresh !== store, "a new session is bound to the new page")
            try expectEqual(fresh.draft.text, "unsent question")
        }

        // MARK: ChatActionAvailability

        let plainContent = TurnContentFlags(hasCopyableMarkdown: true, hasAssistantMarkdown: true)

        func availability(
            conversationId: String? = "c_1",
            temporary: Bool = false,
            streaming: Bool = false,
            activeTurnId: String? = nil,
            turnContents: [TurnContentFlags]? = nil,
            share: Bool = false,
            export: Bool = false,
            branching: String? = nil,
            draftCanSubmit: Bool = false,
            surface: ChatActionSurface = .main
        ) -> ChatActionAvailability {
            let contents = turnContents ?? [plainContent, plainContent]
            let inputs = ChatActionInputs(
                conversationId: conversationId,
                isTemporaryChat: temporary,
                isStreaming: streaming,
                canEditLastTurn: !streaming && !contents.isEmpty,
                canRegenerateLastTurn: !streaming && !contents.isEmpty,
                isCreatingShareLink: share,
                isExportingDocument: export,
                branchingTurnId: branching,
                activeStreamingTurnId: activeTurnId,
                turnCount: contents.count,
                turns: contents.enumerated().map { .init(id: "t\($0.offset + 1)", content: $0.element) },
                draftCanSubmit: draftCanSubmit
            )
            return .make(inputs: inputs, surface: surface)
        }

        await runTest("Action availability: saved chat offers share, branch, export, regenerate and edit on the latest turn only") {
            let a = availability()
            try expect(a.serverTurnActions && a.topBarShareExport && a.topBarShareLink && a.topBarShareExportEnabled, "chat level")
            let older = a.turns[0]
            let latest = a.turns[1]
            try expect(older.branch && older.shareThisTurn && older.shareEntireChat && older.shareExportMenuEnabled, "older turn keeps server actions")
            try expect(older.copy && older.listen && older.exportMarkdown && older.exportPDF && older.exportGoogleDocs && older.draftGmail, "older turn copy and export")
            try expect(!older.edit && !older.regenerate, "older turn cannot edit or regenerate")
            try expect(latest.branch && latest.shareThisTurn && latest.shareEntireChat, "latest turn server actions")
            try expect(latest.edit && latest.regenerate && latest.isLatest, "latest turn edit and regenerate")
            try expect(!older.openGoogleColab && !latest.openGoogleColab, "no Colab without Python")
        }

        await runTest("Action availability: temporary chat hides share and branch but keeps copy, edit and the toggle") {
            let a = availability(conversationId: nil, temporary: true)
            try expect(!a.serverTurnActions && !a.topBarShareExport && !a.topBarShareLink, "chat level")
            try expect(a.temporaryToggle && a.temporaryToggleActive, "toggle active")
            for turn in a.turns {
                try expect(!turn.branch && !turn.shareThisTurn && !turn.shareEntireChat && !turn.shareExportMenu, "\(turn.turnId) hidden")
                try expect(turn.copy && turn.footerVisible, "\(turn.turnId) copy")
            }
            try expect(a.turns[1].edit && a.turns[1].regenerate, "latest edit and regenerate")
            // The 2026-12-07 regression: a saved chat wrongly flagged temporary lost Share and Branch.
            let wronglyTemporary = availability(conversationId: "c_1", temporary: true)
            try expect(!wronglyTemporary.turns[1].branch && !wronglyTemporary.topBarShareExport, "temporary flag alone hides them")
            let saved = availability(conversationId: "c_1", temporary: false)
            try expect(saved.turns[1].branch && saved.topBarShareExport, "saved chat shows them")
        }

        await runTest("Action availability: Quick Mode never offers share, branch, export or top-bar share") {
            let a = availability(surface: .quick)
            try expect(!a.serverTurnActions && !a.topBarShareExport, "chat level")
            for turn in a.turns {
                try expect(!turn.branch && !turn.shareExportMenu && !turn.shareThisTurn, "\(turn.turnId) no server or export actions")
                try expect(turn.copy && turn.listen, "\(turn.turnId) copy and listen remain")
            }
            try expect(a.turns[1].edit && a.turns[1].regenerate, "latest edit and regenerate remain")
        }

        await runTest("Action availability: compact width hides only the top-bar share button") {
            let compact = availability(surface: ChatActionSurface(isCompactWidth: true))
            try expect(!compact.topBarShareExport && !compact.topBarShareLink && !compact.topBarShareExportEnabled, "top bar")
            try expect(compact.turns[1].branch && compact.turns[1].shareExportMenu, "turn footers unaffected")
            let wide = availability(surface: ChatActionSurface(isCompactWidth: false))
            try expect(wide.topBarShareExport, "wide width shows it")
        }

        await runTest("Action availability: a saved chat without a conversation id exports but cannot branch or share") {
            let a = availability(conversationId: nil)
            try expect(a.topBarShareExport && !a.topBarShareLink && !a.hasConversationId, "top bar exports only")
            let latest = a.turns[1]
            try expect(!latest.branch && !latest.shareThisTurn && !latest.shareEntireChat, "no server actions")
            try expect(latest.shareExportMenu && latest.exportMarkdown && latest.exportPDF, "export menu stays")
        }

        await runTest("Action availability: empty chat shows no top-bar share and no turn rows") {
            let a = availability(turnContents: [])
            try expect(!a.topBarShareExport && !a.hasTurns && a.turns.isEmpty, "empty")
            try expect(!a.composer.editLastTurn, "nothing to edit")
        }

        await runTest("Action availability: streaming hides the streaming turn's footer and disables edit and regenerate") {
            let a = availability(streaming: true, activeTurnId: "t2", draftCanSubmit: true)
            try expect(a.turns[1].isStreaming && !a.turns[1].footerVisible, "latest footer hidden")
            try expect(!a.turns[1].branch && !a.turns[1].copy && !a.turns[1].edit && !a.turns[1].regenerate, "latest actions hidden")
            try expect(!a.turns[0].isStreaming && a.turns[0].footerVisible && a.turns[0].branch, "older turn footer remains")
            try expect(a.composer.stop && !a.composer.send && a.composer.primaryEnabled && !a.composer.editLastTurn, "composer shows Stop")
            try expect(a.topBarShareExport, "top bar share is not gated on streaming")
        }

        await runTest("Action availability: composer send needs a submittable draft and an idle chat") {
            let idleEmpty = availability(draftCanSubmit: false).composer
            try expect(!idleEmpty.send && !idleEmpty.stop && !idleEmpty.primaryEnabled, "empty draft")
            let idleDraft = availability(draftCanSubmit: true).composer
            try expect(idleDraft.send && !idleDraft.stop && idleDraft.primaryEnabled && idleDraft.editLastTurn, "draft ready")
            let streamingEmpty = availability(streaming: true, activeTurnId: "t2").composer
            try expect(!streamingEmpty.send && streamingEmpty.stop && streamingEmpty.primaryEnabled, "stop while streaming")
        }

        await runTest("Action availability: share or export in flight disables menus but keeps them visible; branching marks one turn busy") {
            for (share, export) in [(true, false), (false, true), (true, true)] {
                let a = availability(share: share, export: export)
                try expect(a.shareExportBusy && a.topBarShareExport && !a.topBarShareExportEnabled, "top bar disabled")
                for turn in a.turns {
                    try expect(turn.shareExportMenu && !turn.shareExportMenuEnabled, "\(turn.turnId) menu disabled")
                }
            }
            let branching = availability(branching: "t1")
            try expect(branching.turns[0].branchBusy && !branching.turns[1].branchBusy, "only t1 busy")
        }

        await runTest("Action availability: footer and menu depend on turn content") {
            let empty = TurnContentFlags()
            let artifactOnly = TurnContentFlags(hasArtifacts: true)
            let citationOnly = TurnContentFlags(hasCitations: true)
            let python = TurnContentFlags(hasCopyableMarkdown: true, hasAssistantMarkdown: true, hasPythonCode: true)
            let a = availability(
                conversationId: nil,
                temporary: true,
                turnContents: [empty, artifactOnly, citationOnly, python, empty]
            )
            try expect(!a.turns[0].footerVisible, "empty older turn has no footer")
            try expect(a.turns[4].footerVisible && !a.turns[4].copy && a.turns[4].edit, "empty latest turn keeps edit and regenerate")
            try expect(a.turns[1].footerVisible && !a.turns[1].copy, "artifact turn shows a footer without copy")
            try expect(a.turns[2].footerVisible, "citation turn shows a footer")
            try expect(!a.turns[3].openGoogleColab, "temporary chat hides the export menu, Colab included")

            let saved = availability(turnContents: [artifactOnly, python])
            try expect(saved.turns[0].shareExportMenu && !saved.turns[0].copy, "artifact turn can export without copy")
            try expect(saved.turns[1].openGoogleColab, "Python adds Colab")
        }

        await runTest("Action availability: no speech playback hides Listen only") {
            let inputs = ChatActionInputs(
                conversationId: "c_1",
                canEditLastTurn: true,
                canRegenerateLastTurn: true,
                turnCount: 1,
                turns: [.init(id: "t1", content: plainContent)]
            )
            let silent = ChatActionAvailability.make(inputs: inputs, surface: ChatActionSurface(hasSpeechPlayback: false))
            try expect(silent.turns[0].copy && !silent.turns[0].listen, "copy without listen")
        }

        await runTest("Action availability: TurnContentFlags(turn:) matches the render plan's clean Markdown rules") {
            let text = TurnContentFlags(turn: ChatTurn(id: "a", userPrompt: "q", assistantParts: [.markdown("hello")]))
            try expect(text.hasCopyableMarkdown && text.hasAssistantMarkdown && !text.hasArtifacts && !text.hasPythonCode, "text")
            let python = TurnContentFlags(turn: ChatTurn(id: "b", userPrompt: "q", assistantParts: [.markdown("```python\nprint(1)\n```")]))
            try expect(python.hasCopyableMarkdown && python.hasPythonCode, "python")
            let empty = TurnContentFlags(turn: ChatTurn(id: "c", userPrompt: "q"))
            try expect(!empty.hasCopyableMarkdown && !empty.hasAssistantMarkdown, "empty")
        }

        await runTest("Action availability: live store reports saved, temporary and quick states and encodes stable keys") {
            let (store, transport) = makeStore()
            let fresh = store.actionAvailability()
            try expect(!fresh.hasTurns && !fresh.topBarShareExport && fresh.temporaryToggle && !fresh.temporaryToggleActive, "fresh chat")
            try await sendCompletedTurn(store, transport, prompt: "Q", reply: "Answer", responseId: "r_1", conversationId: "c_live")
            let saved = store.actionAvailability()
            try expect(saved.topBarShareExport && saved.turns.count == 1, "saved chat after a send")
            let turn = saved.turns[0]
            try expect(turn.branch && turn.shareThisTurn && turn.shareEntireChat && turn.copy && turn.edit && turn.regenerate, "saved turn actions")
            try expect(store.actionAvailability(surface: .quick).turns[0].shareExportMenu == false, "quick surface")
            try expect(store.actionAvailability(includeTurns: false).turns.isEmpty, "chat-level only skips turns")

            let json = try JSONEncoder().encode(saved)
            let object = try unwrap(try JSONSerialization.jsonObject(with: json) as? [String: Any], "json object")
            for key in ["hasTurns", "hasConversationId", "isTemporaryChat", "serverTurnActions", "topBarShareExport", "topBarShareLink", "temporaryToggle", "composer", "turns"] {
                try expect(object[key] != nil, "missing key \(key)")
            }
            let turns = try unwrap(object["turns"] as? [[String: Any]], "turns array")
            for key in ["turnId", "branch", "shareThisTurn", "shareEntireChat", "edit", "regenerate", "listen", "exportMarkdown", "openGoogleColab"] {
                try expect(turns[0][key] != nil, "missing turn key \(key)")
            }

            let (temporary, _) = makeStore(temporary: true)
            let temp = temporary.actionAvailability()
            try expect(temp.isTemporaryChat && temp.temporaryToggleActive && !temp.serverTurnActions, "temporary store")
        }

        print("Logic Tests Summary: \(passedTests) passed, \(failedTests) failed.")
        if failedTests > 0 {
            exit(1)
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
