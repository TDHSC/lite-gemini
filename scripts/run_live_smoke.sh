#!/bin/bash
# ============================================================
# run_live_smoke.sh - Headless Live Temporary-Chat Smoke Suite
#
# Usage:
#   ./scripts/run_live_smoke.sh [options]
#   ./scripts/run_live_smoke.sh --use-installed [options]
#   CONFIG=Debug ./scripts/run_live_smoke.sh [options]
#
# Options forwarded to `Lite Gemini --live-smoke`:
#   --auth-user <N>          Override Google multi-login authuser index
#   --timeout <seconds>      Overall suite timeout in seconds (default: 150)
#   --json-out <path>        Write redacted JSON smoke report to <path>
#   --only <step1,step2>     Run only selected steps
#   --help, -h               Show help
#
# Script-only options / env vars:
#   --use-installed          Run /Applications/Lite Gemini.app directly if it supports --live-smoke
#   CONFIG=Release|Debug     Xcode build configuration (default: Release)
#   VERBOSE=1                Stream full xcodebuild output live
#   CLEAN=1                  Delete the cached build first and rebuild from scratch
#
# The build in /tmp/lg-live-smoke-derived is kept between runs, so later runs
# only recompile what changed. Measured on an M1 Pro after editing one file:
# Debug about 7s, Release about 46s (whole-module optimization); a clean
# Release build is about 66s. Use CONFIG=Debug while iterating and Release
# for final acceptance.
# ============================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
INSTALLED_APP="/Applications/Lite Gemini.app"
INSTALLED_BIN="$INSTALLED_APP/Contents/MacOS/Lite Gemini"
DERIVED_DATA_DIR="/tmp/lg-live-smoke-derived"
CONFIG="${CONFIG:-Release}"
VERBOSE="${VERBOSE:-0}"

USE_INSTALLED=0
SHOW_HELP=0
PASSTHROUGH_ARGS=()

for arg in "$@"; do
    case "$arg" in
        --use-installed)
            USE_INSTALLED=1
            ;;
        --live-smoke)
            ;;
        --help|-h)
            SHOW_HELP=1
            PASSTHROUGH_ARGS+=("$arg")
            ;;
        *)
            PASSTHROUGH_ARGS+=("$arg")
            ;;
    esac
done

if [ "$SHOW_HELP" -eq 1 ] && [ "$USE_INSTALLED" -eq 0 ]; then
    cat <<'EOF'
Usage: ./scripts/run_live_smoke.sh [--use-installed] [live-smoke options]

Modes:
  (default)                Incrementally build Lite Gemini in /tmp/lg-live-smoke-derived (kept
                           between runs), ad-hoc sign with LiteGemini.entitlements, run
                           --live-smoke, then unregister the build from LaunchServices.
  --use-installed          Run "/Applications/Lite Gemini.app" directly if it supports --live-smoke.

Environment:
  CONFIG=Release|Debug     Build configuration for default mode (default: Release;
                           Debug rebuilds much faster while iterating)
  VERBOSE=1                Stream xcodebuild output live
  CLEAN=1                  Delete the cached build first and rebuild from scratch

Live-smoke options (forwarded):
  --auth-user <N>          Override Google multi-login authuser index
  --timeout <seconds>      Overall suite timeout in seconds (default: 150)
  --json-out <path>        Write redacted JSON smoke report to <path>
  --only <step1,step2>     Run only comma-separated steps
EOF
    exit 0
fi

if [ "$USE_INSTALLED" -eq 1 ]; then
    if [ ! -x "$INSTALLED_BIN" ]; then
        echo "[LIVE SMOKE] Error: Installed app binary not found at $INSTALLED_BIN" >&2
        exit 1
    fi
    if ! LC_ALL=C grep -Fqa -- "--live-smoke" "$INSTALLED_BIN"; then
        echo "[LIVE SMOKE] Error: Installed /Applications/Lite Gemini.app does not include --live-smoke support." >&2
        echo "[LIVE SMOKE] Re-run without --use-installed to build and test from source." >&2
        exit 1
    fi
    exec "$INSTALLED_BIN" --live-smoke "${PASSTHROUGH_ARGS[@]+"${PASSTHROUGH_ARGS[@]}"}"
fi

if [ "$CONFIG" != "Release" ] && [ "$CONFIG" != "Debug" ]; then
    echo "[LIVE SMOKE] Error: Unsupported CONFIG='$CONFIG' (expected Release or Debug)." >&2
    exit 1
fi

ENTITLEMENTS="$PROJECT_ROOT/LiteGemini/LiteGemini.entitlements"
if [ ! -f "$ENTITLEMENTS" ]; then
    echo "[LIVE SMOKE] Error: Missing entitlements file at $ENTITLEMENTS" >&2
    exit 1
fi

APP_PATH="$DERIVED_DATA_DIR/Build/Products/$CONFIG/Lite Gemini.app"
APP_BIN="$APP_PATH/Contents/MacOS/Lite Gemini"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# The build is kept for incremental rebuilds, but xcodebuild registers it with
# LaunchServices under the same bundle ID as the installed app. Unregister it on
# exit so LaunchServices never picks this copy to open or reopen the app.
# (Deleting the folder alone leaves a stale LaunchServices entry.)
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

echo "[LIVE SMOKE] Building Lite Gemini ($CONFIG)..." >&2
BUILD_LOG="$DERIVED_DATA_DIR/xcodebuild.log"
if [ "$VERBOSE" = "1" ]; then
    xcodebuild \
        -project "$PROJECT_ROOT/LiteGemini.xcodeproj" \
        -scheme "Lite Gemini" \
        -configuration "$CONFIG" \
        -derivedDataPath "$DERIVED_DATA_DIR" \
        ONLY_ACTIVE_ARCH=YES \
        CODE_SIGNING_ALLOWED=NO \
        COMPILER_INDEX_STORE_ENABLE=NO \
        build
else
    if ! xcodebuild \
        -project "$PROJECT_ROOT/LiteGemini.xcodeproj" \
        -scheme "Lite Gemini" \
        -configuration "$CONFIG" \
        -derivedDataPath "$DERIVED_DATA_DIR" \
        ONLY_ACTIVE_ARCH=YES \
        CODE_SIGNING_ALLOWED=NO \
        COMPILER_INDEX_STORE_ENABLE=NO \
        build >"$BUILD_LOG" 2>&1; then
        echo "[LIVE SMOKE] Error: xcodebuild failed. Full log:" >&2
        cat "$BUILD_LOG" >&2
        exit 1
    fi
fi

if [ ! -x "$APP_BIN" ]; then
    echo "[LIVE SMOKE] Error: Built app binary not found at $APP_BIN" >&2
    exit 1
fi

# Re-sign nested Sparkle components first, then sign the outer app preserving LiteGemini.entitlements
# (keeps com.apple.application-identifier = io.github.tdhsc.LiteGemini so WebKit reads signed-in cookies).
if [ -d "$APP_PATH/Contents/Frameworks/Sparkle.framework" ]; then
    codesign --deep --force --sign - "$APP_PATH/Contents/Frameworks/Sparkle.framework" >/dev/null 2>&1
fi
codesign --force --entitlements "$ENTITLEMENTS" --sign - "$APP_PATH" >/dev/null 2>&1

set +e
"$APP_BIN" --live-smoke "${PASSTHROUGH_ARGS[@]+"${PASSTHROUGH_ARGS[@]}"}"
SMOKE_EXIT_CODE=$?
set -e

exit "$SMOKE_EXIT_CODE"
