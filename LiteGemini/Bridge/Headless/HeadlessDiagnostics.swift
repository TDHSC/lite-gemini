#if LG_HEADLESS_CLI
import Foundation
import WebKit

// MARK: - HeadlessWireDump

/// Redacted dump of the raw `StreamGenerateResponse` frames the parser sees, so a field-layout
/// question ("which field carries X?") is answered with a command instead of a hand-edited probe in
/// `GeminiPayloadParser`. Only field numbers, wire types, numeric values and string lengths are
/// recorded; string text is kept (first 40 characters, redacted) only when the run uses `--show-text`.
///
/// The parser is `nonisolated` and may run off the main actor, so the buffer sits behind a lock.
nonisolated final class HeadlessWireDump: @unchecked Sendable {

    static let shared = HeadlessWireDump()

    private let lock = NSLock()
    private var enabled = false
    private var includeText = false
    private var fieldFilter: Set<Int>?
    private var frames: [SmokeJSON] = []
    private var sequence = 0
    private var dropped = 0

    private static let maxFrames = 400
    private static let maxDepth = 3
    private static let maxFieldsPerMessage = 64

    var isEnabled: Bool {
        lock.lock(); defer { lock.unlock() }
        return enabled
    }

    func start(fields: Set<Int>?, showText: Bool) {
        lock.lock(); defer { lock.unlock() }
        enabled = true
        includeText = showText
        fieldFilter = fields
        frames = []
        sequence = 0
        dropped = 0
    }

    /// Returns the collected frames; `keepRunning == false` also disables the dump.
    func take(keepRunning: Bool) -> (frames: [SmokeJSON], dropped: Int) {
        lock.lock(); defer { lock.unlock() }
        let result = (frames, dropped)
        frames = []
        dropped = 0
        if !keepRunning {
            enabled = false
            fieldFilter = nil
        }
        return result
    }

    // MARK: Recording (called by the parser)

    func record(proto message: ProtoWireMessage) {
        lock.lock(); defer { lock.unlock() }
        guard enabled else { return }
        append(kind: "proto", fields: Self.summarize(message, depth: 0, showText: includeText), numbers: message.fields.map(\.number))
    }

    func record(jspb json: JSONValue) {
        lock.lock(); defer { lock.unlock() }
        guard enabled else { return }
        var fields: [String: SmokeJSON] = [:]
        var numbers: [Int] = []
        if let items = json.arrayValue {
            for (index, item) in items.enumerated() {
                if case .null = item { continue }
                guard fields.count < Self.maxFieldsPerMessage else { break }
                fields[String(index + 1)] = Self.summarize(json: item, depth: 1, showText: includeText)
                numbers.append(index + 1)
            }
        }
        append(kind: "jspb", fields: fields, numbers: numbers)
    }

    private func append(kind: String, fields: [String: SmokeJSON], numbers: [Int]) {
        sequence += 1
        var kept = fields
        if let fieldFilter {
            kept = fields.filter { Int($0.key).map(fieldFilter.contains) ?? false }
        }
        if frames.count >= Self.maxFrames {
            frames.removeFirst()
            dropped += 1
        }
        frames.append(.object([
            "seq": .int(sequence),
            "kind": .string(kind),
            "fieldNumbers": .array(numbers.map { .int($0) }),
            "fields": .object(kept)
        ]))
    }

    // MARK: Summaries

    private static func summarize(_ message: ProtoWireMessage, depth: Int, showText: Bool) -> [String: SmokeJSON] {
        var result: [String: SmokeJSON] = [:]
        for field in message.fields.prefix(maxFieldsPerMessage) {
            let key = String(field.number)
            let summary = summarize(value: field.value, depth: depth, showText: showText)
            // A repeated field becomes the list of its occurrences.
            if let existing = result[key] {
                if case .array(var items) = existing {
                    items.append(summary)
                    result[key] = .array(items)
                } else {
                    result[key] = .array([existing, summary])
                }
            } else {
                result[key] = summary
            }
        }
        return result
    }

    private static func summarize(value: ProtoWireMessage.WireValue, depth: Int, showText: Bool) -> SmokeJSON {
        switch value {
        case .varint(let number):
            return .object(["t": .string("varint"), "v": .string(String(number))])
        case .fixed64(let number):
            return .object(["t": .string("fixed64"), "v": .string(String(number))])
        case .fixed32(let number):
            return .object(["t": .string("fixed32"), "v": .string(String(number))])
        case .lengthDelimited(let data):
            let hasControlByte = data.contains { $0 < 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }
            if !hasControlByte, let text = String(data: data, encoding: .utf8) {
                var object: [String: SmokeJSON] = ["t": .string("string"), "len": .int(text.count)]
                if showText { object["text"] = .string(SmokeJSON.redactString(String(text.prefix(40)))) }
                return .object(object)
            }
            if depth < maxDepth, let nested = ProtoWireMessage.decode(data), !nested.fields.isEmpty {
                return .object([
                    "t": .string("message"),
                    "n": .int(nested.fields.count),
                    "fields": .object(summarize(nested, depth: depth + 1, showText: showText))
                ])
            }
            return .object(["t": .string("bytes"), "len": .int(data.count)])
        }
    }

    private static func summarize(json: JSONValue, depth: Int, showText: Bool) -> SmokeJSON {
        switch json {
        case .null:
            return .object(["t": .string("null")])
        case .bool(let value):
            return .object(["t": .string("bool"), "v": .bool(value)])
        case .int(let value):
            return .object(["t": .string("int"), "v": .int(value)])
        case .double(let value):
            return .object(["t": .string("double"), "v": value.isFinite ? .double(value) : .null])
        case .string(let text):
            var object: [String: SmokeJSON] = ["t": .string("string"), "len": .int(text.count)]
            if showText { object["text"] = .string(SmokeJSON.redactString(String(text.prefix(40)))) }
            return .object(object)
        case .array(let items):
            var object: [String: SmokeJSON] = ["t": .string("array"), "n": .int(items.count)]
            if depth < maxDepth {
                var children: [String: SmokeJSON] = [:]
                for (index, item) in items.enumerated() {
                    if case .null = item { continue }
                    guard children.count < maxFieldsPerMessage else { break }
                    children[String(index + 1)] = summarize(json: item, depth: depth + 1, showText: showText)
                }
                object["fields"] = .object(children)
            }
            return .object(object)
        case .object(let map):
            return .object(["t": .string("object"), "n": .int(map.count)])
        }
    }
}

// MARK: - Diagnostics commands

extension HeadlessCommandDispatcher {

    // MARK: wire_dump

    func wireDump(_ args: HeadlessArgs) throws -> SmokeJSON {
        guard let on = try args.bool("on") else {
            throw HeadlessError(.invalidArgs, "Missing required argument 'on'.")
        }
        let dump = HeadlessWireDump.shared
        if on {
            var fields: Set<Int>?
            if args.has("fields") {
                guard let raw = args.raw["fields"] as? [Any] else {
                    throw HeadlessError(.invalidArgs, "'fields' must be an array of field numbers.")
                }
                let numbers = raw.compactMap { ($0 as? NSNumber)?.intValue ?? Int("\($0)") }
                guard numbers.count == raw.count else {
                    throw HeadlessError(.invalidArgs, "'fields' must contain only integers.")
                }
                fields = Set(numbers)
            }
            if try args.bool("drain") == true {
                let taken = dump.take(keepRunning: true)
                return .object(["enabled": .bool(true), "frameCount": .int(taken.frames.count), "dropped": .int(taken.dropped), "frames": .array(taken.frames)])
            }
            dump.start(fields: fields, showText: world.options.showText)
            return .object(["enabled": .bool(true), "fields": fields.map { .array($0.sorted().map { .int($0) }) } ?? .null])
        }
        let taken = dump.take(keepRunning: false)
        return .object([
            "enabled": .bool(false),
            "frameCount": .int(taken.frames.count),
            "dropped": .int(taken.dropped),
            "frames": .array(taken.frames)
        ])
    }

    // MARK: js

    /// Substrings that make `js` refuse an expression. This is a guard against accidents and
    /// obvious exfiltration, not a sandbox: `js` stays opt-in (`--allow-js`) and is meant for
    /// read-only inspection of the DOM.
    private static let forbiddenJavaScriptFragments = [
        "cookie", "localstorage", "sessionstorage", "indexeddb",
        "fetch(", "xmlhttprequest", "websocket", "sendbeacon", "eval(", "function(", "import(",
        "location=", "location.href=", ".submit("
    ]

    private static let maxJavaScriptResultCharacters = 4000

    func javaScript(_ args: HeadlessArgs) async throws -> SmokeJSON {
        guard world.options.allowJS else {
            throw HeadlessError(.sideEffectNotAllowed, "'js' needs --allow-js. Start the run with it to evaluate page expressions.")
        }
        try requireBooted()
        let expression = try args.requiredString("expr")
        let normalized = expression.lowercased().filter { !$0.isWhitespace }
        if let fragment = Self.forbiddenJavaScriptFragments.first(where: { normalized.contains($0) }) {
            throw HeadlessError(.invalidArgs, "Refusing expression: it mentions '\(fragment)'. 'js' is for read-only DOM inspection.")
        }
        guard let engine = world.engine else {
            throw HeadlessError(.notSupported, "'js' needs the live transport (the demo transport has no page).")
        }
        let raw: Any?
        do {
            raw = try await engine.webView.callAsyncJavaScript(
                "return (\(expression));",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
        } catch {
            throw HeadlessError(.session, "Page evaluation failed: \(error.localizedDescription)")
        }
        let value = raw.map { SmokeJSON.fromAny($0) } ?? .null
        let serialized = HeadlessWire.serialize(value)
        if serialized.count > Self.maxJavaScriptResultCharacters {
            return .object([
                "truncated": .bool(true),
                "chars": .int(serialized.count),
                "value": .string(String(serialized.prefix(Self.maxJavaScriptResultCharacters)))
            ])
        }
        return .object(["truncated": .bool(false), "value": value])
    }

    // MARK: inspect_turn

    /// Compares a turn's text against expectations and answers with booleans, so scenarios can
    /// assert on reply content without printing it.
    func inspectTurn(_ args: HeadlessArgs) throws -> SmokeJSON {
        try requireTurns("inspect_turn")
        let turn = try resolveTurn(args.string("turn"))
        var result: [String: SmokeJSON] = [
            "promptChars": .int(turn.userPrompt.count),
            "replyChars": .int(turn.assistantMarkdown.count)
        ]
        if let expected = try args.string("promptEquals") {
            result["promptEquals"] = .bool(turn.userPrompt == expected)
        }
        if let needle = try args.string("replyContains") {
            result["replyContains"] = .bool(turn.assistantMarkdown.contains(needle))
        }
        if let pattern = try args.string("replyMatches") {
            guard (try? NSRegularExpression(pattern: pattern)) != nil else {
                throw HeadlessError(.invalidArgs, "'replyMatches' is not a valid regular expression.")
            }
            result["replyMatches"] = .bool(turn.assistantMarkdown.range(of: pattern, options: .regularExpression) != nil)
        }
        return .object(result)
    }
}
#endif
