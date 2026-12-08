#if LG_HEADLESS_CLI
import Foundation

// MARK: - HeadlessError

/// Failure reported to the caller as `{"ok": false, "error": {kind, message, code?}}`.
nonisolated struct HeadlessError: Error, Equatable, Sendable {

    /// Stable machine-readable error kinds. Scenario files and agents match on these.
    nonisolated enum Kind: String, Sendable {
        case invalidJSON = "invalid_json"
        case invalidArgs = "invalid_args"
        case unknownCommand = "unknown_command"
        case invalidState = "invalid_state"
        case sideEffectNotAllowed = "side_effect_not_allowed"
        case notInLedger = "not_in_ledger"
        /// The server has no such conversation (delete_conversation on an unknown ID).
        case notFound = "not_found"
        case cleanupIncomplete = "cleanup_incomplete"
        case timeout
        case notSignedIn = "not_signed_in"
        /// The store surfaced `lastErrorMessage` while running the command.
        case session
        case challenge
        case cancelled
        case notSupported = "not_supported"
        case unsupportedInDemo = "unsupported_in_demo"
        case io
        case internalError = "internal"
    }

    let kind: Kind
    let message: String
    let code: Int?

    init(_ kind: Kind, _ message: String, code: Int? = nil) {
        self.kind = kind
        self.message = message
        self.code = code
    }

    func toJSON() -> SmokeJSON {
        var object: [String: SmokeJSON] = [
            "kind": .string(kind.rawValue),
            "message": .string(SmokeJSON.redactString(message))
        ]
        if let code {
            object["code"] = .int(code)
        }
        return .object(object)
    }
}

// MARK: - HeadlessArgs

/// Typed accessors over a request's `args` object. Numeric strings are accepted for numbers so the
/// `lg-headless.sh <cmd> key=value` short form (where everything is a string) works.
struct HeadlessArgs {

    let raw: [String: Any]

    init(_ raw: [String: Any] = [:]) {
        self.raw = raw
    }

    func has(_ key: String) -> Bool {
        raw[key] != nil && !(raw[key] is NSNull)
    }

    func string(_ key: String) throws -> String? {
        guard has(key) else { return nil }
        if let value = raw[key] as? String { return value }
        throw HeadlessError(.invalidArgs, "Argument '\(key)' must be a string.")
    }

    func requiredString(_ key: String) throws -> String {
        guard let value = try string(key) else {
            throw HeadlessError(.invalidArgs, "Missing required argument '\(key)'.")
        }
        return value
    }

    func int(_ key: String) throws -> Int? {
        guard has(key) else { return nil }
        if let number = raw[key] as? NSNumber, type(of: number) != type(of: NSNumber(value: true)) {
            return number.intValue
        }
        if let text = raw[key] as? String, let parsed = Int(text) {
            return parsed
        }
        throw HeadlessError(.invalidArgs, "Argument '\(key)' must be an integer.")
    }

    func bool(_ key: String) throws -> Bool? {
        guard has(key) else { return nil }
        if let number = raw[key] as? NSNumber, type(of: number) == type(of: NSNumber(value: true)) {
            return number.boolValue
        }
        if let text = (raw[key] as? String)?.lowercased() {
            switch text {
            case "true", "1", "yes", "on": return true
            case "false", "0", "no", "off": return false
            default: break
            }
        }
        throw HeadlessError(.invalidArgs, "Argument '\(key)' must be a boolean.")
    }

    func object(_ key: String) throws -> [String: Any]? {
        guard has(key) else { return nil }
        if let value = raw[key] as? [String: Any] { return value }
        throw HeadlessError(.invalidArgs, "Argument '\(key)' must be an object.")
    }
}

// MARK: - HeadlessRequest

/// One parsed stdin line: `{"id": "3", "cmd": "send", "args": {...}}`.
struct HeadlessRequest {

    let id: SmokeJSON
    let cmd: String
    let args: HeadlessArgs

    struct ParseFailure: Error {
        let id: SmokeJSON
        let error: HeadlessError
    }

    /// Parses a request line. Returns the best-effort `id` alongside the error so the failure
    /// response can still be correlated.
    static func parse(line: String, fallbackId: String) -> Result<HeadlessRequest, HeadlessRequest.ParseFailure> {
        let fallback = SmokeJSON.string(fallbackId)
        guard let data = line.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let object = parsed as? [String: Any] else {
            return .failure(ParseFailure(id: fallback, error: HeadlessError(.invalidJSON, "Request must be a single-line JSON object.")))
        }

        let id: SmokeJSON
        if let text = object["id"] as? String {
            id = .string(text)
        } else if let number = object["id"] as? NSNumber, type(of: number) != type(of: NSNumber(value: true)) {
            id = .int(number.intValue)
        } else {
            id = fallback
        }

        guard let cmd = object["cmd"] as? String, !cmd.isEmpty else {
            return .failure(ParseFailure(id: id, error: HeadlessError(.invalidArgs, "Request is missing a 'cmd' string.")))
        }
        let args: [String: Any]
        if object["args"] == nil || object["args"] is NSNull {
            args = [:]
        } else if let dict = object["args"] as? [String: Any] {
            args = dict
        } else {
            return .failure(ParseFailure(id: id, error: HeadlessError(.invalidArgs, "'args' must be an object.")))
        }
        return .success(HeadlessRequest(id: id, cmd: cmd, args: HeadlessArgs(args)))
    }
}

// MARK: - HeadlessWire

/// Builds and serializes protocol lines. Every line is one compact JSON object with sorted keys.
enum HeadlessWire {

    static func response(
        id: SmokeJSON,
        ms: Int,
        result: SmokeJSON?,
        error: HeadlessError?,
        state: SmokeJSON
    ) -> SmokeJSON {
        var object: [String: SmokeJSON] = [
            "id": id,
            "ok": .bool(error == nil),
            "ms": .int(ms),
            "state": state
        ]
        if let error {
            object["error"] = error.toJSON()
        } else {
            object["result"] = result ?? .object([:])
        }
        return .object(object)
    }

    static func serialize(_ json: SmokeJSON) -> String {
        let object = json.toFoundationObject()
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.sortedKeys, .withoutEscapingSlashes]
              ),
              let text = String(data: data, encoding: .utf8) else {
            return #"{"ok":false,"error":{"kind":"internal","message":"Failed to serialize response."}}"#
        }
        return text
    }
}

// MARK: - HeadlessMatcher

/// Minimal state/result predicate shared by the `wait` command and (in a later phase) scenario
/// expectations. A predicate is an object mapping dotted paths (`state.turns.0.responseId`, array
/// indices included) to either a literal (equality) or a matcher object with exactly the keys
/// `matches` (regex), `gte`, `lte`, `exists`, `contains`, `equals`.
enum HeadlessMatcher {

    static func lookup(_ path: String, in root: Any) -> Any? {
        var current: Any? = root
        for component in path.split(separator: ".").map(String.init) {
            if let dict = current as? [String: Any] {
                current = dict[component]
            } else if let array = current as? [Any], let index = Int(component), array.indices.contains(index) {
                current = array[index]
            } else {
                return nil
            }
            if current is NSNull { current = NSNull() }
        }
        return current
    }

    /// Returns a human-readable mismatch description, or `nil` when every clause holds.
    static func firstMismatch(predicate: [String: Any], against root: Any) -> String? {
        for (path, expected) in predicate.sorted(by: { $0.key < $1.key }) {
            let actual = lookup(path, in: root)
            if let message = mismatch(path: path, expected: expected, actual: actual) {
                return message
            }
        }
        return nil
    }

    private static func mismatch(path: String, expected: Any, actual: Any?) -> String? {
        if let matcher = expected as? [String: Any], matcher.keys.contains(where: Self.matcherKeys.contains) {
            for (key, operand) in matcher.sorted(by: { $0.key < $1.key }) {
                switch key {
                case "exists":
                    let want = (operand as? Bool) ?? true
                    let have = actual != nil && !(actual is NSNull)
                    if want != have { return "\(path): expected exists=\(want)" }
                case "equals":
                    if !equal(operand, actual) { return "\(path): expected \(describe(operand)), got \(describe(actual))" }
                case "gte":
                    guard let have = number(actual), let want = number(operand), have >= want else {
                        return "\(path): expected >= \(describe(operand)), got \(describe(actual))"
                    }
                case "lte":
                    guard let have = number(actual), let want = number(operand), have <= want else {
                        return "\(path): expected <= \(describe(operand)), got \(describe(actual))"
                    }
                case "matches":
                    guard let pattern = operand as? String,
                          let have = actual as? String,
                          have.range(of: pattern, options: .regularExpression) != nil else {
                        return "\(path): expected to match \(describe(operand)), got \(describe(actual))"
                    }
                case "contains":
                    if let have = actual as? String, let needle = operand as? String {
                        if !have.contains(needle) { return "\(path): expected to contain \(describe(operand))" }
                    } else if let have = actual as? [Any] {
                        if !have.contains(where: { equal(operand, $0) }) { return "\(path): expected to contain \(describe(operand))" }
                    } else {
                        return "\(path): 'contains' needs a string or array, got \(describe(actual))"
                    }
                default:
                    break
                }
            }
            return nil
        }
        return equal(expected, actual) ? nil : "\(path): expected \(describe(expected)), got \(describe(actual))"
    }

    private static let matcherKeys: Set<String> = ["matches", "gte", "lte", "exists", "contains", "equals"]

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, type(of: number) != type(of: NSNumber(value: true)) else { return nil }
        return number.doubleValue
    }

    private static func equal(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil), (is NSNull, is NSNull), (nil, is NSNull), (is NSNull, nil):
            return true
        case (let l as String, let r as String):
            return l == r
        case (let l as NSNumber, let r as NSNumber):
            return l == r
        default:
            return false
        }
    }

    private static func describe(_ value: Any?) -> String {
        guard let value else { return "<missing>" }
        if value is NSNull { return "null" }
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return String(describing: value)
    }
}
#endif
