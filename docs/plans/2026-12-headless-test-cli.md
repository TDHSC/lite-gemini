# Headless test CLI for Lite Gemini

Status: approved (2026-12-07). In progress.

## Why

Verifying a fix against the real, signed-in Gemini backend has meant driving the owner's
running app: swapping a build into `/Applications`, clicking through it with the Accessibility
API, and changing their settings for the test. That takes their window, their focus, and
sometimes their preferences, and AX scripts are fragile (child indices shift when a placeholder
disappears, menu items exist only right after the menu opens).

On 2026-12-07 the same bug class was diagnosed twice, both ways:

- Single-turn share: found by clicking through the installed app with AX.
- Temporary-chat misdetection: found with `scripts/run_live_smoke.sh` plus a throwaway step.
  That run was headless, never activated a window, and left the owner's app untouched.

The second approach should become the default way to test anything that does not depend on
pixels or window-server behavior. The goal is a command interface where an agent (or the owner)
can run any app-level operation against the live account and read structured results, without
touching the owner's screen.

## Goals

1. Exercise every app-level operation through the same code the UI uses (`MainWorkspaceStore`,
   `ChatSessionStore`, `GeminiSessionEngine`), not through parallel test-only paths.
2. Return machine-readable results (JSON) that include the store state the UI renders from.
3. Never activate a window, take focus, change `UserDefaults`, or write to the owner's
   conversation cache.
4. Leave no trace on the account: everything a run creates on Gemini's side is recorded and
   deleted when the run ends.
5. Support both interactive multi-step sessions (an agent exploring a bug) and repeatable
   scenario files (regression tests).
6. Keep the capability out of the shipped app.

## Non-goals

- Pixel-level or window-server behavior: global hotkeys (Carbon), window activation and Dock
  policy, menu bar, Sparkle, IME composition, drag and drop, and the real Liquid Glass look.
  These stay with the existing tools (separate bundle ID build, demo-mode screenshots, offscreen
  render harness). None of them needs the owner's login, so none needs their focus either.
- Replacing the mock-transport logic tests in `scripts/run_logic_tests.swift`. Those remain the
  fast, offline layer; the CLI is the live layer.

## What exists today

| Piece | Where | Reuse |
| --- | --- | --- |
| Launch interception (`--live-smoke`, `LITE_GEMINI_LIVE_SMOKE=1`) | `LiteGeminiApp.swift:261`, `LiveSmokeRunner.shouldInterceptLaunch` | Add a sibling `--headless` switch at the same point |
| Non-activating run loop (`.accessory` policy, no Dock icon, no menu bar) | `LiveSmokeRunner.runAndExit` | As is |
| Cookie clone into `WKWebsiteDataStore.nonPersistent()` | `makeEphemeralDataStoreCloningDefaultCookies` | As is |
| Offscreen 1280×800 host window for the web view | `makeOffscreenHostWindow` | As is |
| Read-only user agent resolution | `resolveReadOnlyUserAgent` | As is |
| Redaction helpers | `SmokeJSON.redactString` | Extend for result payloads |
| Failure diagnostics capture | `captureFailureDiagnostics` | Back the `diagnose` command |
| Build-and-run wrapper (incremental build in `/tmp/lg-live-smoke-derived`, LaunchServices unregister on exit) | `scripts/run_live_smoke.sh` | Factor the build part into a shared helper |
| Mock transports | `DemoChatTransport` (`ScreenshotDemo.swift`), `NoopChatTransport` | Back a `--transport demo` mode for CI |
| Transport surface | `ChatTransport` protocol (`ChatTransport.swift`) | Every live command maps onto it |
| CI smoke entrypoint check (`--live-smoke --help`) | `ci-contract-check.yml`, "Build App & Verify Live-Smoke CLI Entrypoint" | Add `--headless --help` and a demo scenario |

The live-smoke runner currently hard-codes a 7-step temporary-chat suite. One-off probes so far
meant editing `StepID` and `executeStep` and reverting before commit. The CLI removes that need.

## Architecture

```
scripts/lg-headless.sh ──build (incremental, LG_HEADLESS_CLI flag)──► Lite Gemini.app (scratch copy)
        │                                                              │ --headless
        │ JSON Lines on stdin/stdout                                   ▼
        └──────────────────────────────────────────────► HeadlessHost (accessory app, offscreen window)
                                                            ├─ CommandDispatcher ── commands/*.swift
                                                            ├─ MainWorkspaceStore ─► ChatSessionStore
                                                            │                         └─► ChatTransport
                                                            │                              ├─ GeminiSessionEngine (live, cloned cookies)
                                                            │                              └─ DemoChatTransport (--transport demo)
                                                            ├─ SideEffectLedger (/tmp/lg-headless/<run>/ledger.json)
                                                            └─ StateProjector (store state → JSON, incl. UI availability)
```

### Entry point and gating

- New launch switch `--headless` (env `LITE_GEMINI_HEADLESS=1`), intercepted next to
  `--live-smoke` in `LiteGeminiApp.swift`.
- The headless code compiles only with a custom condition `LG_HEADLESS_CLI`. The wrapper script
  builds with `OTHER_SWIFT_FLAGS='$(inherited) -D LG_HEADLESS_CLI'`; the Xcode project and release
  workflow never set it, so `build.yml` artifacts do not contain the command channel.
  Rationale: the channel can send prompts, create share links, and delete conversations as the
  signed-in user. That is fine for a local test build, but nothing a shipped app needs.
  `--live-smoke` used to ship in Release builds; Phase 4 moved it behind the same flag.
- `scripts/lg-headless.sh` builds into its own derived-data directory, ad-hoc signs with the app
  entitlements (same as `run_live_smoke.sh`), runs the binary directly (not through
  LaunchServices), and unregisters the scratch build on exit so LaunchServices never confuses it
  with `/Applications/Lite Gemini.app`.
- A lock file in `/tmp/lg-headless/` prevents two headless runs at once; the owner's app may keep
  running alongside.

### Hosting

- The host builds the same object graph the main window uses, minus views:
  `GeminiSessionEngine` (with the cloned ephemeral data store) → `ChatSessionStore` →
  `MainWorkspaceStore`. Search merging, conversation selection, and recent-list refresh then run
  through real app code.
- `MainWorkspaceStore` may depend on window or app-delegate objects. Phase 1 starts by auditing
  its initializer; anything UI-bound gets a protocol seam rather than a headless reimplementation.
- `cache: nil` for the session store, and a throwaway `UserDefaults(suiteName:)` for anything that
  reads preferences, so no run reads or writes the owner's settings or cache.
- `--transport demo` swaps in `DemoChatTransport`, which needs no network or login. CI uses it to
  test the CLI plumbing itself.

### Protocol: JSON Lines

stdin carries one request per line; stdout carries one response or event per line. Logs and
diagnostics go to stderr, so stdout stays parseable.

Request:

```json
{"id": "3", "cmd": "share", "args": {"scope": "turn", "turn": "last"}}
```

Response:

```json
{"id": "3", "ok": true, "ms": 1840,
 "result": {"url": "https://share.gemini.google/…", "externalUrlId": "…"},
 "state": {"conversationId": "c_…", "isTemporaryChat": false, "turns": 1, "ui": {"…": "…"}}}
```

Error:

```json
{"id": "3", "ok": false, "ms": 920,
 "error": {"kind": "graphql", "code": 3, "message": "Request contains an invalid argument."}}
```

- Every response carries a compact `state` projection (below). Assertions then never need a second
  round trip, and a stray state flip, like the 2026-12-07 temporary-chat bug, shows up on the very
  next command.
- Streaming commands accept `"wait": "final" | "none"`. With `"none"`, the host emits
  `{"event": "delta", …}` lines (redacted to lengths and flags unless `"verbose": true`) and a
  final response line when the stream ends.
- One-shot use is a session with one command: `lg-headless.sh -c '{"cmd":"search","args":{"query":"x"}}'`.
  A short form, `lg-headless.sh search query=x`, is sugar for the same thing.

### State projection

`state` is built from the stores, never from the DOM:

- Session: `authState`, `authUser`, `conversationId`, `title`, `isTemporaryChat`,
  `selectedModelId`, `streamingState`, `isSyncing`, `lastErrorMessage`, `challengeBanner`,
  `transientStatusMessage`.
- Turns: per turn `requestId`, `responseId`, prompt length, markdown length, first 80 characters
  of the reply when `--show-text` is set, artifact, image, and citation counts.
- `ui`: action availability as the views would compute it (see Phase 3), such as `share`,
  `branch`, `edit`, `regenerate`, `topBarShare`, `tempToggle`.

`state` with `"full": true` returns the whole snapshot, including the recent list and search
results from `MainWorkspaceStore`.

## Command catalogue

Side-effect classes: **none** (read-only or temporary-chat only), **history** (creates or
changes saved conversations), **public** (creates something reachable by others), **external**
(creates objects outside Gemini that the CLI cannot delete).

| Command | Args | Maps to | Side effect |
| --- | --- | --- | --- |
| `boot` | `authUser?`, `temporary` (default `true`) | `MainWorkspaceStore.loadInitialState` / `loadHome` | none |
| `state` | `full?` | StateProjector | none |
| `new_chat` | `temporary?` | `MainWorkspaceStore.startNewChat` | none |
| `set_temporary` | `on` | `ChatSessionStore.setTemporaryChat` | none |
| `models` / `select_model` | `id` | `selectModel` | none |
| `send` | `text`, `wait`, `timeoutMs` | `ChatSessionStore.send` | history unless temporary |
| `stop` | | `stop` | none |
| `regenerate` | `variant?`, `model?` | `regenerateLatestTurn` | history unless temporary |
| `edit` / `edit_cancel` | `text` | `beginEditingLastTurn` + `send` / `cancelEditing` | history unless temporary |
| `recent` | `limit?` | `refreshRecentConversations` | none |
| `open` | `conversationId` | `MainWorkspaceStore.selectConversation` | none |
| `search` | `query`, `limit?` | `MainWorkspaceStore` search (local + cloud merge) | none |
| `branch` | `turn` | `branchFromTurn` | history |
| `share` | `scope: turn\|chat`, `turn?` | `createPublicShareLink` | public |
| `tts` | `turn`, `locale?` | `synthesizeSpeechChunk`; returns byte count and MP3 header check, never plays audio | none |
| `export` | `service: markdown\|pdf` | `exportMarkdown` / `exportPDF` into the run directory | none |
| `export_cloud` | `service: docs\|gmail\|colab\|sheets` | `exportToCloud` | external |
| `delete_conversation` | `conversationId` | `useDeleteConversationMutation` | history |
| `delete_share_link` | `externalUrlId` | `DeleteLinkDialogMutation` with `isDeleteAll: false` | public |
| `cleanup` | | deletes everything in the ledger | history, public |
| `wait` | `until` (state predicate), `timeoutMs` | polls state | none |
| `diagnose` | | `captureFailureDiagnostics`, temp-chat DOM probe, page URL | none |
| `wire_dump` | `on`, `fields?` | toggles redacted raw stream-field dumps (replaces ad-hoc probe edits) | none |
| `js` | `expr` | evaluates a read-only expression in the page | none; disabled unless `--allow-js` |

`delete_conversation` and `delete_share_link` are new transport capabilities. Gemini's web client
uses `useDeleteConversationMutation` (`{request: {conversationId}}`) and `DeleteLinkDialogMutation`
(`{request: {externalUrlId, isDeleteAll: false}}`), both reachable through the GraphQL transport
fixed on 2026-12-07. Their persisted query IDs join `GraphQLGateway.PersistedQuery`, so the
contract audit tracks them. `isDeleteAll: true` deletes every public link on the account; the
client never sends it, and a unit test asserts that.

## Safety model

1. **Temporary by default.** `boot` starts in a temporary chat. Commands of class **history**
   fail with `side_effect_not_allowed` unless the run was started with `--allow-history`.
   Likewise **public** needs `--allow-public`, and **external** needs `--allow-external`.
2. **Ledger.** Every conversation ID, share link (`externalUrlId`), and cloud export URL a run
   creates is appended to `/tmp/lg-headless/<run>/ledger.json` before the command returns.
3. **Cleanup always runs.** `cleanup` deletes ledger entries. The host also runs it on normal
   exit, on the overall timeout, and on SIGINT/SIGTERM. Anything it cannot delete stays in the
   ledger and is printed. `lg-headless.sh cleanup --ledger <path>` retries leftovers later.
   Cloud exports (Docs, Gmail drafts, Colab, Sheets) cannot be deleted through Gemini; the run
   lists their URLs as manual follow-ups.
4. **Delete only what we created.** `delete_conversation` and `delete_share_link` refuse IDs
   that are not in the current ledger, unless `--force-id <id>` names that exact ID. The `--force-id`
   path exists for one-time cleanups the owner asks for (for example the test chats from
   2026-12-07), never for automatic use.
5. **Recognizable leftovers.** Prompts sent by scenario files start with a short marker
   (`[lg-test]`), so anything that escapes cleanup is easy to spot in history.
6. **No owner state.** Ephemeral cookie clone, no conversation cache, throwaway defaults suite,
   no LaunchServices registration, `.accessory` activation policy.
7. **Redaction.** Output never includes cookies, SAPISID hashes, XSRF tokens, or API keys. Reply
   text appears only with `--show-text`, because it is the account's content.
8. **No network listener.** The channel is stdin/stdout of a child process. There is no socket
   or port another process could reach.

## Scenario files

A scenario is a JSON file: options plus a list of steps, each a command with optional
expectations on `result` or `state`.

```json
{
  "name": "saved chat first send stays non-temporary",
  "requires": ["--allow-history"],
  "steps": [
    {"cmd": "boot", "args": {"temporary": false}},
    {"cmd": "send", "args": {"text": "[lg-test] Reply with ONLY the word KIWI."},
     "expect": {"state.isTemporaryChat": false, "state.conversationId": {"matches": "^c_"},
                "state.ui.share": true}},
    {"cmd": "share", "args": {"scope": "turn", "turn": "last"},
     "requires": ["--allow-public"],
     "expect": {"result.url": {"matches": "^https://"}}},
    {"cmd": "cleanup"}
  ]
}
```

- Matchers: equality, `matches` (regex), `gte`/`lte`, `exists`, `contains`. Paths use dots and
  array indices (`state.turns.0.responseId`). Nothing beyond that, and no new dependencies.
- `lg-headless.sh --scenario tests/headless/<name>.json` prints a step-by-step report and exits 0 or 1.
- Scenarios live in `tests/headless/`. Each records the bug or behavior it guards in its `name`.
- The 7-step live-smoke suite gets ported to `tests/headless/temporary-chat-suite.json`. After
  that, `--live-smoke` becomes a thin alias that runs this scenario, so CI and the existing script
  keep working.

## UI availability extraction (Phase 3)

Visibility rules now live inside views. For example `ConversationTimelineView.turnRow` computes
`allowsServerTurnActions = !isQuickMode && !store.isTemporaryChat && store.conversationId != nil`,
and `MainTopBarView` repeats a similar rule for the top-bar share button. The CLI can only report
what the UI would show if those rules move into plain, testable code:

- Add `ChatActionAvailability` (a pure struct computed from store state plus surface flags such as
  `isQuickMode` and `isCompactWidth`) with fields for each action: share turn, share chat, branch,
  edit, regenerate, listen, export, top-bar share, temp toggle.
- Views read from it instead of recomputing; `state.ui` serializes it.
- `run_logic_tests.swift` gets table tests for it, offline.

This step changes UI code, so it ships as its own commit with a before and after check through the
demo screenshot script.

## Phases

### Phase 1: host, protocol, core commands

- `HeadlessHost` and `CommandDispatcher` behind `LG_HEADLESS_CLI`, sharing runner utilities with
  `LiveSmokeRunner` (move the shared helpers into a `HeadlessSupport` file instead of duplicating).
- Commands: `boot`, `state`, `new_chat`, `set_temporary`, `models`, `select_model`, `send`, `stop`,
  `regenerate`, `edit`, `edit_cancel`, `recent`, `open`, `search`, `wait`, `diagnose`, `tts`,
  `export` (markdown/pdf).
- `--transport demo`, `scripts/lg-headless.sh`, lock file, stderr logging.
- Done when: the 2026-12-07 temporary-chat regression reproduces as a command sequence against
  commit `d7de3d4` (state flips to temporary after `send`) and passes on `91393c9`; and
  `--transport demo` runs offline.

### Phase 2: side effects, ledger, cleanup

- Delete-conversation and delete-share-link transport methods, their persisted query IDs in
  `GeminiBridgeSelectors`, and their contract-audit entries.
- `branch`, `share`, `export_cloud`, `delete_conversation`, `delete_share_link`, `cleanup`, the
  `--allow-*` flags, the ledger, cleanup on exit and on signals, and `cleanup --ledger`.
- Done when: a run that sends in a saved chat, shares one turn and the whole chat, and branches
  ends with zero new entries in `recent` and in the public-links list (`PublicLinksContainerQuery`),
  checked by the run itself; and killing the process mid-run with SIGTERM still cleans up.
- With the owner's go-ahead, use `--force-id` once to remove the six test chats and two share links
  left on 2026-12-07.
- Implementation notes (deviations from the plan):
  - `share` and `export_cloud` call the transport directly, not `createPublicShareLink` /
    `exportToCloud` on the store, because those overwrite the clipboard and open the browser.
    `branch` uses the store; its new ID is recorded from `onBranchedConversationCreated`.
  - Delete commands check the ledger before the `--allow-*` flag, so an unknown ID reports
    `not_in_ledger` even without the flag.
  - `state.ui` surface (`surface`, `compactWidth`) is sticky for the rest of the run once set.
  - Cleanup verification reads the first page of `recent` plus up to 200 public links.
  - Sharing within a few seconds of the first reply can fail with "Internal error encountered";
    waiting about 8 seconds avoided it. Cleanup itself is not affected.
  - The demo transport now creates and deletes links, branches and exports in memory, so the
    ledger and cleanup run offline.

### Phase 3: UI availability

- `ChatActionAvailability`, view refactor, `state.ui`, logic tests (see above).
- Done when: the share/branch visibility rule is covered by an offline table test, and `state.ui`
  matches what the live app shows for a saved chat, a temporary chat, and Quick mode.

### Phase 4: scenarios and CI

- Scenario runner and matchers, `tests/headless/` with the ported temporary-chat suite plus
  scenarios for the 2026-12-07 fixes (share single turn, share chat, search, saved-chat first send).
- Optional `wire_dump` and `js` diagnostics, replacing hand-edited probe code.
- CI: build with `LG_HEADLESS_CLI` in the existing Debug job, run `--headless --help`, and run one
  demo-transport scenario. Live scenarios stay local, because CI has no Google login.
- Done when: `--live-smoke` delegates to the scenario, and CI runs the demo scenario on every push.
- Implementation notes (deviations from the plan):
  - `--only` filters by a step `group` label, because one old smoke step is several CLI commands.
    Output is per command; `--only` still needs the steps it depends on (boot, send).
  - After the first failed step the rest of a scenario is skipped (unless `continueOnFail`), and
    cleanup still runs in the host. The report is written after cleanup and includes its result.
  - `requires` also accepts `--transport live|demo`, and `!--allow-x` for "flag must be absent",
    which `side-effect-guards.json` needs. A scenario-level `transport` field skips the scenario on
    the other transport so a live scenario never runs against the demo.
  - New commands beyond the plan's catalogue: `edit_begin` (the smoke suite's cancel-then-resubmit
    flow), `inspect_turn` (compare prompt/reply text and return booleans, so scenarios assert on
    content without printing it), and `boot.domTemporaryChat`.
  - The settle waits of the old suite are `delayMs` on a following `state` step, and the post-edit
    DOM check is the `js` command (that step SKIPs without `--allow-js`; `--live-smoke` passes it).
  - `js` also refuses network and dynamic-code APIs (`fetch(`, `eval(`, ...) in addition to the four
    storage/cookie names; it is a guard against accidents, not a sandbox, so it stays opt-in.
  - `--live-smoke` finds the scenario via the working directory, `LG_HEADLESS_SCENARIO_DIR`, or the
    compile-time `#filePath` of the source tree. `run_live_smoke.sh` delegates to
    `lg-headless.sh --live-smoke` (default Debug, shared derived data) and `--use-installed` is gone.
  - Demo-transport runs skip `NSApplication` entirely (no WindowServer needed), so the CI demo
    scenario does not depend on the runner having a GUI session.
  - The CI job also builds plain Release and greps its binaries with `strings`; this adds about a
    minute. Not verifiable locally: the GitHub runner itself (the commands were run here).

### Phase 5 (optional): offscreen rendering

- `render` command: draw `ConversationTimelineView` or `MainTopBarView`, bound to the live headless
  stores, into a PNG offscreen (same technique as the existing render harness). Liquid Glass
  renders flat in a bare offscreen view, so this checks layout and content, not glass appearance.
- Implementation notes (deviations from the plan):
  - The timeline uses `NSHostingView` in a never-shown window plus `cacheDisplay`. The top bar uses
    SwiftUI `ImageRenderer` instead: all of its controls are glass, and `cacheDisplay` returned a
    fully transparent bitmap for it (so did `CALayer.render`, which produced black). `ImageRenderer`
    draws the controls but shows the `NSViewRepresentable` drag area as a yellow placeholder. The
    result reports the `technique`.
  - `cacheDisplay` does not include SwiftUI backgrounds, and dynamic system colors resolve against
    the process appearance, so a dark render came out as white text on white. Both techniques are
    composited onto a fixed light or dark page color. The user prompt bubble (glass) is missing from
    timeline renders.
  - `--transport demo` returns `unsupported_in_demo`. The demo run has no `NSApplication`
    (0e3eb26), and its MainActor jobs do not run on the process's main thread (`NSWindow` init
    aborts: "should only be instantiated on the main thread"). Creating the application lazily
    would also need a WindowServer session that CI runners may not have. `demo-smoke.json` asserts
    the error, so the guard is covered in CI; rendering itself is covered by the live scenario
    `tests/headless/render-timeline.json` (local only).
  - Sizes are points; the PNG is 2x. Default 900x700 (top bar 900x80); width and height accept 40..4000.

## Risks and open points

- **`MainWorkspaceStore` coupling.** If it is tightly bound to window objects, Phase 1 may need a
  seam refactor first. This gets audited before any command code is written.
- **Server-side rate limits.** Frequent live runs on one account could hit Gemini quotas. Scenarios
  stay short, and the 600 ms settle waits from the smoke suite stay configurable.
- **Delete semantics.** Deleting a branched conversation may not delete its parent, and the order
  in which a shared conversation and its link are deleted may matter. Phase 2 verifies both
  against the live account before relying on cleanup.
- **Drift.** The delete mutations are new contracts that can rotate like the others; adding them to
  the audit means CI flags this rather than cleanup silently failing.
- **Owner's app running at the same time.** The ephemeral store isolates cookies and local state,
  but both clients act on the same server-side account. A test that lists `recent` can see chats
  the owner creates in the meantime, so assertions must use ledger IDs rather than list positions.

## Decisions (owner, 2026-12-07)

All four recommendations were accepted:

1. The command channel compiles only with `LG_HEADLESS_CLI`; Release builds from Xcode and
   `build.yml` do not contain it.
2. Saved-chat and public commands require `--allow-history` / `--allow-public` per run, and cleanup
   always runs.
3. Cloud exports (Docs, Gmail, Colab, Sheets) are tested only on explicit request.
4. Once Phase 2 lands, `--force-id` is used once to delete the 2026-12-07 test leftovers.
