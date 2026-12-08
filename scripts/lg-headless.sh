#!/bin/bash
# ============================================================
# lg-headless.sh - Headless command CLI for Lite Gemini
#
# Builds a scratch copy of the app with the headless command channel compiled in
# (-D LG_HEADLESS_CLI), then talks to it over JSON Lines. Nothing here drives the UI,
# activates a window, or touches the installed app, its settings, or its conversation cache.
#
# Usage:
#   ./scripts/lg-headless.sh [options] < session.jsonl          # session: one request per stdin line
#   ./scripts/lg-headless.sh [options] -c '{"cmd":"state"}'     # one command, then exit
#   ./scripts/lg-headless.sh [options] <cmd> key=value ...      # short form of the same
#   ./scripts/lg-headless.sh [options] --scenario tests/headless/<name>.json [--report out.json]
#   ./scripts/lg-headless.sh --live-smoke [live-smoke options]   # the temporary-chat suite alias
#
# Examples:
#   ./scripts/lg-headless.sh --transport demo boot
#   ./scripts/lg-headless.sh -c '{"cmd":"search","args":{"query":"x"}}'
#   printf '%s\n' '{"cmd":"boot"}' '{"cmd":"send","args":{"text":"[lg-test] Reply with ONLY the word PEAR."}}' \
#       | ./scripts/lg-headless.sh --show-text
#
# Options (forwarded to `Lite Gemini --headless`; see --help for the command list):
#   --transport live|demo    live: real session with cloned cookies (default); demo: offline canned replies
#   --auth-user <N>          Google multi-login index (default: the app's last active account)
#   --allow-history          Allow send/regenerate/edit/branch/delete_conversation in saved chats
#   --allow-public           Allow share and delete_share_link (public links)
#   --allow-external         Allow export_cloud (Docs/Gmail/Colab/Sheets; cannot be deleted)
#   --force-id <id>          Let a delete command remove this exact pre-existing ID (repeatable)
#   --ledger <path>          Recovery: `cleanup --ledger <path>` deletes the leftovers of a killed run
#   --allow-js               Allow the js command (read-only page evaluation)
#   --scenario <file>        Run a scenario file: PASS/FAIL/SKIP per step on stderr, exit 0 only if no
#                            step failed; a missing required flag skips instead of failing
#   --report <path>          With --scenario: write a redacted JSON report
#   --only <group,...>       With --scenario: run only steps of these groups
#   --show-text              Include reply text previews in output
#   --timeout <seconds>      Overall run timeout (default 900)
#   --help, -h               Show the CLI help
#
# Everything a run creates on the account is recorded in /tmp/lg-headless/<run>/ledger.json and
# deleted again when the run ends (EOF, timeout, SIGINT/SIGTERM). After SIGKILL or a crash:
#   ./scripts/lg-headless.sh cleanup --ledger /tmp/lg-headless/<run>/ledger.json
#
# Short form: `key=value` values become JSON booleans, integers, or (when they start with { or [)
# raw JSON; everything else is a string. Quote values containing spaces.
#
# Environment:
#   LG_HEADLESS_DERIVED_DIR  Derived-data directory (default: /tmp/lg-headless-derived). Kept between
#                            runs, so later runs only recompile what changed.
#   CONFIG=Debug|Release     Build configuration (default: Debug, for fast incremental builds;
#                            --transport demo needs Debug)
#   VERBOSE=1                Stream xcodebuild output
#   CLEAN=1                  Delete the cached build first
#
# stdout carries protocol lines only; build output and run logs go to stderr.
# ============================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DERIVED_DATA_DIR="${LG_HEADLESS_DERIVED_DIR:-/tmp/lg-headless-derived}"
CONFIG="${CONFIG:-Debug}"
VERBOSE="${VERBOSE:-0}"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [ "$CONFIG" != "Release" ] && [ "$CONFIG" != "Debug" ]; then
    echo "[LG-HEADLESS] Error: Unsupported CONFIG='$CONFIG' (expected Release or Debug)." >&2
    exit 1
fi

# --- Argument split: launch options, then either -c <json> or <cmd> key=value ... ---------------
# `--live-smoke` as the first argument runs the app's `--live-smoke` alias (the temporary-chat suite
# scenario) instead of `--headless`; scripts/run_live_smoke.sh uses it. Its options pass through.
ENTRY_FLAG="--headless"
LAUNCH_ARGS=()
SHORT_CMD=""
SHORT_ARGS=()
if [ "${1:-}" = "--live-smoke" ]; then
    ENTRY_FLAG="--live-smoke"
    shift
    LAUNCH_ARGS=("$@")
    set --
fi
while [ $# -gt 0 ]; do
    case "$1" in
        --transport|--auth-user|--timeout|--command|-c|--force-id|--ledger|--scenario|--report|--only)
            if [ $# -lt 2 ]; then
                echo "[LG-HEADLESS] Error: Missing value for $1." >&2
                exit 2
            fi
            LAUNCH_ARGS+=("$1" "$2")
            shift 2
            ;;
        --transport=*|--auth-user=*|--timeout=*|--command=*|--force-id=*|--ledger=*|--scenario=*|--report=*|--only=*|--allow-history|--allow-public|--allow-external|--allow-js|--show-text|--help|-h)
            LAUNCH_ARGS+=("$1")
            shift
            ;;
        -*)
            echo "[LG-HEADLESS] Error: Unknown option '$1'." >&2
            exit 2
            ;;
        *)
            # First positional is the command; later positionals are key=value pairs. Options may
            # appear anywhere (for example `cleanup --ledger <path>`).
            if [ -z "$SHORT_CMD" ]; then
                SHORT_CMD="$1"
            else
                SHORT_ARGS+=("$1")
            fi
            shift
            ;;
    esac
done

if [ -n "$SHORT_CMD" ]; then
    # Build the one-shot JSON request with python3 (always present with Xcode's command line tools).
    SHORT_JSON="$(python3 -I - "$SHORT_CMD" "${SHORT_ARGS[@]+"${SHORT_ARGS[@]}"}" <<'PY'
import json, sys

cmd, pairs = sys.argv[1], sys.argv[2:]
args = {}
for pair in pairs:
    if "=" not in pair:
        sys.exit("expected key=value, got %r" % pair)
    key, value = pair.split("=", 1)
    if value in ("true", "false"):
        args[key] = value == "true"
    elif value.lstrip("-").isdigit():
        args[key] = int(value)
    elif value[:1] in ("{", "["):
        try:
            args[key] = json.loads(value)
        except ValueError:
            args[key] = value  # for example "[lg-test] hello" is plain text, not JSON
    else:
        args[key] = value
print(json.dumps({"id": "1", "cmd": cmd, "args": args}, separators=(",", ":")))
PY
)" || { echo "[LG-HEADLESS] Error: could not build the request from '$SHORT_CMD'." >&2; exit 2; }
    LAUNCH_ARGS+=("-c" "$SHORT_JSON")
fi

# --- Build -------------------------------------------------------------------------------------
ENTITLEMENTS="$PROJECT_ROOT/LiteGemini/LiteGemini.entitlements"
if [ ! -f "$ENTITLEMENTS" ]; then
    echo "[LG-HEADLESS] Error: Missing entitlements file at $ENTITLEMENTS" >&2
    exit 1
fi

APP_PATH="$DERIVED_DATA_DIR/Build/Products/$CONFIG/Lite Gemini.app"
APP_BIN="$APP_PATH/Contents/MacOS/Lite Gemini"

# xcodebuild registers the build with LaunchServices under the installed app's bundle ID. Unregister
# on exit so LaunchServices never picks this copy to open or reopen the app.
unregister_build() {
    if [ -d "$APP_PATH" ]; then
        "$LSREGISTER" -u "$APP_PATH" >/dev/null 2>&1 || true
        "$LSREGISTER" -u "$APP_PATH/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app" >/dev/null 2>&1 || true
    fi
}
trap unregister_build EXIT

if [ "${CLEAN:-0}" = "1" ]; then
    unregister_build
    rm -rf "$DERIVED_DATA_DIR"
fi
mkdir -p "$DERIVED_DATA_DIR"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

echo "[LG-HEADLESS] Building Lite Gemini ($CONFIG, LG_HEADLESS_CLI) in $DERIVED_DATA_DIR..." >&2
BUILD_LOG="$DERIVED_DATA_DIR/xcodebuild.log"
XCODEBUILD_ARGS=(
    -project "$PROJECT_ROOT/LiteGemini.xcodeproj"
    -scheme "Lite Gemini"
    -configuration "$CONFIG"
    -derivedDataPath "$DERIVED_DATA_DIR"
    ONLY_ACTIVE_ARCH=YES
    CODE_SIGNING_ALLOWED=NO
    COMPILER_INDEX_STORE_ENABLE=NO
    'OTHER_SWIFT_FLAGS=$(inherited) -D LG_HEADLESS_CLI'
    build
)
if [ "$VERBOSE" = "1" ]; then
    # xcodebuild writes to stdout; keep stdout clean for the protocol.
    xcodebuild "${XCODEBUILD_ARGS[@]}" >&2
else
    if ! xcodebuild "${XCODEBUILD_ARGS[@]}" >"$BUILD_LOG" 2>&1; then
        echo "[LG-HEADLESS] Error: xcodebuild failed. Full log:" >&2
        cat "$BUILD_LOG" >&2
        exit 1
    fi
fi

if [ ! -x "$APP_BIN" ]; then
    echo "[LG-HEADLESS] Error: Built app binary not found at $APP_BIN" >&2
    exit 1
fi

# Re-sign nested Sparkle components first, then sign the outer app preserving LiteGemini.entitlements
# (keeps com.apple.application-identifier = io.github.tdhsc.LiteGemini so WebKit reads signed-in cookies).
if [ -d "$APP_PATH/Contents/Frameworks/Sparkle.framework" ]; then
    codesign --deep --force --sign - "$APP_PATH/Contents/Frameworks/Sparkle.framework" >/dev/null 2>&1
fi
codesign --force --entitlements "$ENTITLEMENTS" --sign - "$APP_PATH" >/dev/null 2>&1

# --- Run ---------------------------------------------------------------------------------------
# Run the binary directly (never through LaunchServices) so nothing activates or registers. It is
# started in the background with stdin re-attached (`<&0`) so SIGTERM/SIGINT sent to this script can
# be forwarded and the host can clean up.
"$APP_BIN" "$ENTRY_FLAG" "${LAUNCH_ARGS[@]+"${LAUNCH_ARGS[@]}"}" <&0 &
CHILD_PID=$!
forward_signal() {
    kill -"$1" "$CHILD_PID" 2>/dev/null || true
}
trap 'forward_signal TERM' TERM
trap 'forward_signal INT' INT

set +e
wait "$CHILD_PID"
EXIT_CODE=$?
# A forwarded signal interrupts the first wait; wait again for the child's real exit status.
if kill -0 "$CHILD_PID" 2>/dev/null; then
    wait "$CHILD_PID"
    EXIT_CODE=$?
fi
set -e

exit "$EXIT_CODE"
