#if LG_HEADLESS_CLI
import Foundation

// MARK: - HeadlessOptions

/// Launch options for `Lite Gemini --headless`. The side-effect gates (`allowHistory` here; public
/// and external gates join later) are per run on purpose: nothing persists between runs.
nonisolated struct HeadlessOptions: Equatable, Sendable {

    nonisolated enum TransportKind: String, Sendable {
        case live
        case demo
    }

    static let defaultTimeoutSeconds: Double = 900

    var showHelp = false
    var transport: TransportKind = .live
    var authUser: Int?
    var showText = false
    var allowHistory = false
    var timeoutSeconds: Double = HeadlessOptions.defaultTimeoutSeconds
    /// JSON for `--command` one-shot mode (a session with exactly one command).
    var oneShotCommand: String?

    // MARK: Launch interception

    static func shouldInterceptLaunch(arguments: [String], environment: [String: String]) -> Bool {
        arguments.contains("--headless") || environment["LITE_GEMINI_HEADLESS"] == "1"
    }

    // MARK: Parsing

    nonisolated enum ParseError: Error, Equatable, Sendable {
        case invalid(String)

        var message: String {
            switch self {
            case .invalid(let detail): return detail
            }
        }
    }

    /// Flags that take a value. New flags (for example `--allow-public`) only need a case here and
    /// in `apply`, so the parser stays a single table.
    private static let valueFlags: Set<String> = ["--transport", "--auth-user", "--timeout", "--command", "-c"]
    private static let switchFlags: Set<String> = ["--headless", "--help", "-h", "--show-text", "--allow-history"]

    static func parse(arguments: [String]) -> Result<HeadlessOptions, ParseError> {
        var options = HeadlessOptions()
        var index = 1
        while index < arguments.count {
            var arg = arguments[index]
            var inlineValue: String?
            if arg.hasPrefix("--"), let equals = arg.firstIndex(of: "=") {
                inlineValue = String(arg[arg.index(after: equals)...])
                arg = String(arg[..<equals])
            }

            if arg.hasPrefix("-psn_") {
                index += 1
                continue
            }
            if arg == "-NSDocumentRevisionsDebugMode" || arg == "-AppleLanguages" {
                index += 2
                continue
            }

            if switchFlags.contains(arg) {
                if let failure = apply(switch: arg, to: &options) { return .failure(failure) }
                index += 1
                continue
            }

            if valueFlags.contains(arg) {
                let value: String
                if let inlineValue {
                    value = inlineValue
                } else {
                    guard index + 1 < arguments.count else {
                        return .failure(.invalid("Missing value for \(arg)."))
                    }
                    index += 1
                    value = arguments[index]
                }
                if let failure = apply(flag: arg, value: value, to: &options) { return .failure(failure) }
                index += 1
                continue
            }

            return .failure(.invalid("Unrecognized argument '\(arg)'. Run with --headless --help for usage."))
        }
        return .success(options)
    }

    private static func apply(switch flag: String, to options: inout HeadlessOptions) -> ParseError? {
        switch flag {
        case "--help", "-h": options.showHelp = true
        case "--show-text": options.showText = true
        case "--allow-history": options.allowHistory = true
        default: break
        }
        return nil
    }

    private static func apply(flag: String, value: String, to options: inout HeadlessOptions) -> ParseError? {
        switch flag {
        case "--transport":
            guard let kind = TransportKind(rawValue: value) else {
                return .invalid("Invalid --transport '\(value)' (expected live or demo).")
            }
            options.transport = kind
        case "--auth-user":
            guard let parsed = Int(value), parsed >= 0 else {
                return .invalid("Invalid --auth-user '\(value)' (expected non-negative integer).")
            }
            options.authUser = parsed
        case "--timeout":
            guard let parsed = Double(value), parsed.isFinite, parsed > 0 else {
                return .invalid("Invalid --timeout '\(value)' (expected positive seconds).")
            }
            options.timeoutSeconds = parsed
        case "--command", "-c":
            guard !value.isEmpty else { return .invalid("Empty value for \(flag).") }
            options.oneShotCommand = value
        default:
            break
        }
        return nil
    }

    // MARK: Help

    static let usageText: String = """
    Usage: "Lite Gemini" --headless [options]        (LG_HEADLESS_CLI builds only; use scripts/lg-headless.sh)

    Reads one JSON request per line on stdin, writes one JSON response per line on stdout.
    Logs and diagnostics go to stderr. The run never activates a window, never reads or writes the
    owner's UserDefaults or conversation cache, and uses a cloned, ephemeral cookie store.

    Options:
      --command, -c <json>     Run one request and exit (a session with one command)
      --transport live|demo    live (default): real Gemini session with cloned cookies;
                               demo: canned offline transport, no network or login (Debug builds)
      --auth-user <N>          Google multi-login index (default: the app's last active account)
      --allow-history          Allow send/regenerate/edit in saved (non-temporary) chats
      --show-text              Include reply text (first 80 chars per turn) in state and results
      --timeout <seconds>      Overall run timeout (default: 900)
      --help, -h               Show this help

    Request:   {"id": "1", "cmd": "send", "args": {"text": "[lg-test] hello"}}
    Response:  {"id": "1", "ok": true, "ms": 1840, "result": {...}, "state": {...}}
    Error:     {"id": "1", "ok": false, "ms": 12, "error": {"kind": "...", "message": "...", "code": 3}, "state": {...}}
    Event:     {"event": "delta", "id": "1", ...}   (only for send/regenerate/edit with "wait": "none")

    Commands:
      boot {authUser?, temporary=true}   Load home for the account and verify the chat mode
      state {full?}                      Store state projection (full adds recent, search, models)
      new_chat {temporary?}              Start a fresh chat
      set_temporary {on}                 Toggle temporary chat on the current chat
      models                             List models; select_model {id} switches
      send {text, wait=final|none, timeoutMs, verbose?}
      regenerate {variant?, model?, wait, timeoutMs}
      edit {text?, wait, timeoutMs}      Edit the last prompt (omit text to resubmit unchanged)
      edit_cancel                        Cancel the pending edit
      stop                               Stop the active generation
      recent {limit?}                    Refresh and list recent conversations. The refresh reloads
                                         the page, which ends temporary mode in a live temporary chat;
                                         run it before the chat you want to keep temporary.
      open {conversationId}              Open a conversation
      search {query, limit?}             Local + cloud hybrid search
      wait {until, timeoutMs}            Poll until every dotted-path predicate on state holds
      diagnose                           Engine/DOM/store diagnostics and page URL path
      tts {turn=last|index, locale?}     Synthesize speech, report byte count and MP3 header check
      export {service=markdown|pdf, turn?}  Write into the run directory

    Safety: boot defaults to a temporary chat. send, regenerate and edit in a saved chat fail with
    error kind side_effect_not_allowed unless the run was started with --allow-history.
    """
}
#endif
