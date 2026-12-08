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
    var allowPublic = false
    var allowExternal = false
    /// `js` evaluates arbitrary read-only expressions in the page, so it is opt-in per run.
    var allowJS = false
    /// Exact IDs `delete_conversation` / `delete_share_link` may remove although this run did not
    /// create them. Never deleted automatically.
    var forceIds: Set<String> = []
    /// `cleanup --ledger <path>`: boot, delete the remaining entries of that ledger, exit.
    var recoveryLedgerPath: String?
    var timeoutSeconds: Double = HeadlessOptions.defaultTimeoutSeconds
    /// JSON for `--command` one-shot mode (a session with exactly one command).
    var oneShotCommand: String?
    /// `--scenario <file.json>`: run a scenario file instead of reading stdin.
    var scenarioPath: String?
    /// `--report <path>`: redacted JSON report of a scenario run.
    var reportPath: String?
    /// `--only a,b`: run only scenario steps whose `group` is listed (others report SKIP).
    var onlyGroups: Set<String>?
    /// Label for log lines; the `--live-smoke` alias sets it so its output keeps its old prefix.
    var logPrefix = "[SCENARIO]"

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
    private static let valueFlags: Set<String> = ["--transport", "--auth-user", "--timeout", "--command", "-c", "--force-id", "--ledger", "--scenario", "--report", "--only"]
    private static let switchFlags: Set<String> = ["--headless", "--help", "-h", "--show-text", "--allow-history", "--allow-public", "--allow-external", "--allow-js"]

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
        case "--allow-public": options.allowPublic = true
        case "--allow-external": options.allowExternal = true
        case "--allow-js": options.allowJS = true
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
        case "--force-id":
            guard !value.isEmpty else { return .invalid("Empty value for --force-id.") }
            options.forceIds.insert(value)
        case "--ledger":
            guard !value.isEmpty else { return .invalid("Empty value for --ledger.") }
            options.recoveryLedgerPath = value
        case "--scenario":
            guard !value.isEmpty else { return .invalid("Empty value for --scenario.") }
            options.scenarioPath = value
        case "--report":
            guard !value.isEmpty else { return .invalid("Empty value for --report.") }
            options.reportPath = value
        case "--only":
            let names = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !names.isEmpty else { return .invalid("Empty value for --only.") }
            options.onlyGroups = (options.onlyGroups ?? []).union(names)
        default:
            break
        }
        return nil
    }

    /// Whether this run satisfies a scenario `requires` entry such as `--allow-history` or
    /// `--transport demo`. `nil` means the entry is not a known requirement.
    ///
    /// A leading `!` negates the entry (`!--allow-public`): guard scenarios assert what happens
    /// when a flag is missing, so they only make sense when it really is.
    func satisfies(requirement: String) -> Bool? {
        if requirement.hasPrefix("!") {
            return satisfies(requirement: String(requirement.dropFirst())).map { !$0 }
        }
        if requirement.hasPrefix("--force-id ") {
            // `--force-id <id>`: met only when the run was started with that exact --force-id.
            return forceIds.contains(String(requirement.dropFirst("--force-id ".count)))
        }
        switch requirement.replacingOccurrences(of: "=", with: " ") {
        case "--allow-history": return allowHistory
        case "--allow-public": return allowPublic
        case "--allow-external": return allowExternal
        case "--allow-js": return allowJS
        case "--show-text": return showText
        case "--transport live": return transport == .live
        case "--transport demo": return transport == .demo
        default: return nil
        }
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
      --allow-history          Allow send/regenerate/edit/branch/delete_conversation in saved chats
      --allow-public           Allow share and delete_share_link (creates/revokes public links)
      --allow-external         Allow export_cloud (Docs, Gmail draft, Colab, Sheets; cannot be undone)
      --force-id <id>          Let delete_conversation/delete_share_link remove this exact ID although
                               this run did not create it (repeatable; never deleted automatically)
      --ledger <path>          With the cleanup command: boot, delete the remaining entries of that
                               ledger (/tmp/lg-headless/<run>/ledger.json), and exit
      --allow-js               Allow the js command (read-only page evaluation)
      --scenario <file.json>   Run a scenario file (see tests/headless/) instead of reading stdin;
                               prints PASS/FAIL/SKIP per step on stderr, exits 0 only if no step failed
      --report <path>          With --scenario: write a redacted JSON report
      --only <group,...>       With --scenario: run only steps whose "group" is listed
      --show-text              Include reply text (first 80 chars per turn) in state and results
      --timeout <seconds>      Overall run timeout (default: 900)
      --help, -h               Show this help

    Request:   {"id": "1", "cmd": "send", "args": {"text": "[lg-test] hello"}}
    Response:  {"id": "1", "ok": true, "ms": 1840, "result": {...}, "state": {...}}
    Error:     {"id": "1", "ok": false, "ms": 12, "error": {"kind": "...", "message": "...", "code": 3}, "state": {...}}
    Event:     {"event": "delta", "id": "1", ...}   (only for send/regenerate/edit with "wait": "none")

    Commands:
      boot {authUser?, temporary=true}   Load home for the account and verify the chat mode
      state {full?, surface?, compactWidth?}
                                         Store state projection (full adds recent, search, models).
                                         state.ui is the ChatActionAvailability the views would show;
                                         surface=main|quick and compactWidth=true pick the host surface
                                         (sticky for the rest of the run; boot accepts them too).
      new_chat {temporary?}              Start a fresh chat
      set_temporary {on}                 Toggle temporary chat on the current chat
      models                             List models; select_model {id} switches
      send {text, wait=final|none, timeoutMs, verbose?}
      regenerate {variant?, model?, wait, timeoutMs}
      edit {text?, wait, timeoutMs}      Edit the last prompt (omit text to resubmit unchanged)
      edit_cancel                        Cancel the pending edit
      stop                               Stop the active generation
      recent {limit?}                    Refresh and list recent conversations (no page reload)
      open {conversationId}              Open a conversation
      search {query, limit?}             Local + cloud hybrid search
      wait {until, timeoutMs}            Poll until every dotted-path predicate on state holds
      diagnose                           Engine/DOM/store diagnostics and page URL path
      tts {turn=last|index, locale?}     Synthesize speech, report byte count and MP3 header check
      export {service=markdown|pdf, turn?}  Write into the run directory

    Side effects (each recorded in the ledger before the command returns):
      branch {turn=last|index}           Branch into a new conversation        [--allow-history]
      share {scope=turn|chat, turn?}     Create a public link; the chat must be saved and created by
                                         this run                              [--allow-public]
      export_cloud {service=docs|gmail|colab|sheets, turn?}
                                         Export to a Google service; cannot be deleted
                                         through Gemini, so it is listed as a manual follow-up
                                                                               [--allow-external]
      public_links {limit?}              List the account's public links (read-only)
      delete_conversation {conversationId}   Only ledger IDs or --force-id IDs [--allow-history]
      delete_share_link {externalUrlId}      Only ledger IDs or --force-id IDs [--allow-public]
      cleanup                            Delete every ledger entry (links first, then conversations,
                                         branches before parents) and verify via public_links/recent

    Diagnostics:
      wire_dump {on, fields?, drain?}    on=true starts collecting a redacted dump of every parsed
                                         StreamGenerate frame (field numbers, wire types, numeric
                                         values, string lengths; text only with --show-text);
                                         on=false stops and returns the frames. fields=[3,47] limits
                                         the dump to those top-level field numbers; drain=true
                                         returns and clears the frames while staying on.
      js {expr}                          Evaluate one read-only JavaScript expression in the page and
                                         return its JSON value (capped at 4000 chars) [--allow-js].
                                         Expressions mentioning document.cookie, localStorage,
                                         sessionStorage or indexedDB are refused.
      edit_begin                         Enter edit mode for the last turn without sending
      inspect_turn {turn?, promptEquals?, replyContains?, replyMatches?}
                                         Compare a turn's text without revealing it: returns booleans
      render {view=timeline|topbar, path?, width?, height?, appearance=light|dark}
                                         Draw ConversationTimelineView or MainTopBarView, bound to the
                                         live stores, into a PNG offscreen (no window is shown, nothing
                                         is activated). Default path <run dir>/render-<n>.png; returns
                                         {path, width, height, bytes} in pixels. Liquid Glass renders
                                         flat here: this checks layout and content, not glass looks.
                                         Live transport only: --transport demo has no NSApplication, so
                                         it returns error unsupported_in_demo.

    Scenario files: {"name", "transport"?, "requires"?: [flags], "steps": [{"cmd", "args"?, "name"?,
    "group"?, "expect"?, "expectError"?, "requires"?: [flags], "delayMs"?, "continueOnFail"?}]}.
    expect/expectError map dotted paths into {ok, result, state, error} to a literal or one of
    {matches, gte, lte, exists, contains, equals}. A missing required flag makes the scenario or
    step SKIP, never FAIL. After a failed step the rest is skipped unless it sets continueOnFail.
    Cleanup and the ledger work as in a session, so a scenario leaves nothing behind.

    Safety: boot defaults to a temporary chat. send, regenerate and edit in a saved chat fail with
    error kind side_effect_not_allowed unless the run was started with --allow-history; share needs
    --allow-public and export_cloud needs --allow-external. Delete commands refuse IDs outside this
    run's ledger (error kind not_in_ledger) unless named by --force-id; isDeleteAll is never sent.
    Cleanup runs automatically on EOF / one-shot end, on the overall timeout, and on SIGINT/SIGTERM.
    A SIGKILL or crash leaves the ledger on disk; finish it with: lg-headless.sh cleanup --ledger <path>
    """
}
#endif
