# Testing Lite Gemini

Two layers, both runnable without touching your own Lite Gemini window.

## Offline logic and contract tests

```bash
./scripts/run_swift_tests.sh                         # offline contract, WebKit behavior and logic suites
python3 -m unittest discover -s tests/ci -p "test_*.py"
python3 scripts/audit_gemini_contract.py             # live contract audit against Gemini's web client
```

## The headless CLI (live account, no UI)

`scripts/lg-headless.sh` builds a scratch copy of the app with the test CLI compiled in
(`-D LG_HEADLESS_CLI`) and drives the real `MainWorkspaceStore` / `ChatSessionStore` /
`GeminiSessionEngine` over JSON Lines. It never activates a window, never reads or writes your
settings or conversation cache, and uses a copy of your signed-in cookies. The CLI is not part of
shipped builds: a plain Release or Debug build contains neither `--headless` nor `--live-smoke`
(CI checks this with `strings`).

You need to be signed in to Gemini in Lite Gemini once. Everything below runs against that account.

### One command, or a session

```bash
./scripts/lg-headless.sh --auth-user 1 search query=the          # short form: <cmd> key=value ...
./scripts/lg-headless.sh -c '{"cmd":"models"}'
printf '%s\n' '{"cmd":"boot"}' '{"cmd":"send","args":{"text":"[lg-test] Reply with ONLY the word PEAR."}}' \
  | ./scripts/lg-headless.sh --show-text
./scripts/lg-headless.sh --help                                 # every flag and command
```

stdout carries protocol lines only; build output and logs go to stderr. Every response includes a
`state` projection (conversation ID, temporary flag, turns, `state.ui` action availability).

### Flags that allow side effects

Runs are read-only and temporary by default. Anything that creates data must be allowed per run:

| Flag | Allows |
| --- | --- |
| `--allow-history` | send / regenerate / edit / branch in **saved** chats |
| `--allow-public` | `share` (creates a public link) |
| `--allow-external` | `export_cloud` (Docs, Gmail draft, Colab, Sheets; cannot be undone, use only deliberately) |
| `--allow-js` | the `js` command (read-only page expressions) |
| `--force-id <id>` | delete one pre-existing ID; never use this casually (the bogus `c_0000000000000000` is fine) |

Everything a run creates is recorded in `/tmp/lg-headless/<run>/ledger.json` and deleted again when
the run ends (normal exit, timeout, SIGINT/SIGTERM). After a SIGKILL or crash:
`./scripts/lg-headless.sh cleanup --ledger /tmp/lg-headless/<run>/ledger.json`. Prefix every live
prompt with `[lg-test]` so any leftover is easy to spot.

### Scenarios

A scenario is a JSON file of steps (`tests/headless/`). Each file's `name` says which behavior or
bug it guards.

```bash
./scripts/lg-headless.sh --transport demo --allow-history --allow-public \
    --scenario tests/headless/demo-smoke.json                    # offline, what CI runs
./scripts/lg-headless.sh --auth-user 1 --scenario tests/headless/chat-search.json
./scripts/lg-headless.sh --auth-user 1 --allow-history --scenario tests/headless/saved-chat-first-send.json
./scripts/lg-headless.sh --auth-user 1 --allow-history --allow-public --scenario tests/headless/share-single-turn.json
./scripts/run_live_smoke.sh --auth-user 1                        # temporary-chat-suite.json via --live-smoke
```

| Scenario | Needs | Guards |
| --- | --- | --- |
| `demo-smoke.json` | `--transport demo --allow-history --allow-public` | the CLI plumbing, offline |
| `temporary-chat-suite.json` | `--allow-js` for the last check | boot, send, regenerate, edit, settle waits in a temporary chat |
| `recent-keeps-temporary-chat.json` | nothing (live) | refreshing Recent chats does not reload the page: temporary mode, turns and the next send survive |
| `saved-chat-first-send.json` | `--allow-history` | first send in a saved chat stays non-temporary (91393c9) |
| `share-single-turn.json`, `share-entire-chat.json` | `--allow-history --allow-public` | share returns an https URL (d7de3d4, a73ac7e) |
| `render-timeline.json` | nothing (live) | `render` draws the timeline and top bar into PNGs of plausible size |
| `chat-search.json` | nothing | cloud search results and fields |
| `delete-unknown-id.json` | `--allow-history --force-id c_0000000000000000` | deleting an unknown conversation ID returns `not_found` and deletes nothing |
| `side-effect-guards.json` | run **without** `--allow-*` | guard errors for share, export, delete, send, branch, js |

Output is a PASS/FAIL/SKIP line per step on stderr; the exit code is 0 only if no step failed and
cleanup finished. `--report out.json` writes a redacted JSON report, `--only group1,group2` runs
selected step groups. A scenario or step whose required flag is missing reports SKIP, not FAIL.
After a failed step the remaining steps are skipped (unless a step sets `continueOnFail`), and
cleanup still runs.

```json
{
  "name": "what this guards",
  "transport": "live",
  "requires": ["--allow-history"],
  "steps": [
    {"cmd": "boot", "args": {"temporary": false}},
    {"cmd": "send", "args": {"text": "[lg-test] Reply with ONLY the word KIWI."},
     "expect": {"state.isTemporaryChat": false, "state.conversationId": {"matches": "^c_"}}},
    {"cmd": "share", "args": {"scope": "turn"}, "requires": ["--allow-public"], "delayMs": 8000,
     "expect": {"result.url": {"matches": "^https://"}}},
    {"cmd": "delete_conversation", "args": {"conversationId": "c_x"},
     "expectError": {"kind": "not_in_ledger"}},
    {"cmd": "cleanup"}
  ]
}
```

- `expect` / `expectError` map dotted paths (array indices allowed, for example
  `state.turns.0.markdownChars`) into `{ok, result, state, error}` to a literal or a matcher:
  `{"matches": regex}`, `{"gte": n}`, `{"lte": n}`, `{"exists": bool}`, `{"contains": x}`, `{"equals": x}`.
  `expectError` paths are relative to `error` (`{"kind": "side_effect_not_allowed"}`).
- `requires` takes `--allow-history|public|external|js`, `--show-text`, `--transport live|demo`, and
  `!--allow-x` when the flag must be absent. `delayMs` (alias `waitBefore`) waits before the step.
  `group` labels steps for `--only`.
- Reply text is never printed: use `inspect_turn` (`promptEquals`, `replyContains`, `replyMatches`)
  to assert on content, and `--show-text` only when you need to read it.

### Offscreen rendering

`render {view: "timeline"|"topbar", path?, width?, height?, appearance?: "light"|"dark"}` draws
`ConversationTimelineView` or `MainTopBarView`, bound to the live stores of the run, into a PNG and
returns `{path, width, height, bytes}` (pixels; the bitmap is 2x the point size). The default path is
`/tmp/lg-headless/<run>/render-<n>.png`, the default size 900x700 points (top bar: 900x80). Send
something first, or the timeline is empty. Open the PNG to check it:

```bash
printf '%s\n' '{"cmd":"boot"}' '{"cmd":"send","args":{"text":"[lg-test] Reply with ONLY a haiku."}}' \
  '{"cmd":"render","args":{"view":"timeline","appearance":"dark"}}' | ./scripts/lg-headless.sh --auth-user 1
```

- It is offscreen only: the view lives in a borderless window that is never ordered front, never
  made key and never activated; nothing is captured from the screen.
- **Liquid Glass does not render.** Glass surfaces come out flat or missing (the user prompt bubble,
  glass capsules), so a render checks layout, text, truncation and light/dark colors, not how the
  glass looks. Judge the glass in the running app.
- The timeline uses `NSHostingView` + `cacheDisplay`. The top bar uses SwiftUI `ImageRenderer`,
  because `cacheDisplay` returns a fully transparent image for it (all of its controls are glass);
  the window drag area shows up as SwiftUI's yellow "prohibited" placeholder, which is expected.
  `technique` in the result says which was used.
- Under `--transport demo`, `render` returns `unsupported_in_demo`: the demo run has no
  `NSApplication` (so it works without a WindowServer session) and AppKit views cannot be created
  there. Use the live transport.

### Diagnostics

- `wire_dump {on: true}` ... `wire_dump {on: false}` returns a redacted dump of every parsed
  StreamGenerate frame (field numbers, wire types, numbers, string lengths) instead of hand-editing
  the parser to probe a field.
- `js {expr}` with `--allow-js` evaluates one read-only expression in the page. Cookies, storage,
  network and dynamic-code APIs are refused.
- `diagnose` captures engine, DOM and store diagnostics; `state {full: true}` returns the whole
  projection.

### Known quirks

- Sharing right after a reply can hit a server-side persistence race ("Internal error encountered",
  "Requested entity was not found."). The driver retries only those errors with a 1.5 s / 3 s / 5 s
  backoff, so scenarios share immediately. Quota errors ("Resource has been exhausted") are not
  retried: do not hammer `share` in a loop, the mutation is rate limited per account.
- The delete-conversation mutation reports success for any ID. The engine therefore resolves the ID
  with an in-page `ListConversationTurns` read first, and an unknown ID fails with `not_found`.
  Cleanup treats `not_found` as already gone (a send that ended with an empty reply may never have
  created the chat) and still verifies against the recent list and public links. `delete_share_link`
  with an unknown ID already fails on the server ("Internal error encountered").
- `--force-id <id>` also works as a scenario requirement (`"--force-id c_0000000000000000"`), so a
  scenario that needs it is skipped instead of failing when the flag is absent.
- Sends occasionally end with "Generation finished with an empty reply" after about 60 s; that is the
  server not answering, not the CLI. Rerun.
- `--live-smoke` and `run_live_smoke.sh --use-installed`: the installed app cannot run the suite
  anymore (Release builds do not contain it), so that option is gone.
