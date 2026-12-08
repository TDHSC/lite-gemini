#!/bin/bash
# ============================================================
# run_live_smoke.sh - Headless Live Temporary-Chat Smoke Suite
#
# Usage:
#   ./scripts/run_live_smoke.sh [options]
#   CONFIG=Release ./scripts/run_live_smoke.sh [options]
#
# This builds a scratch copy of the app with the test CLI compiled in (-D LG_HEADLESS_CLI, via
# scripts/lg-headless.sh) and runs `Lite Gemini --live-smoke`, which is an alias for the scenario
# tests/headless/temporary-chat-suite.json run by the headless scenario runner.
#
# Options forwarded to `Lite Gemini --live-smoke`:
#   --auth-user <N>          Override Google multi-login authuser index
#   --timeout <seconds>      Overall suite timeout in seconds (default: 150)
#   --json-out <path>        Write redacted JSON report to <path> (the scenario --report)
#   --only <step1,step2>     Run only the selected step groups
#   --help, -h               Show help
#
# Script-only env vars (see lg-headless.sh): CONFIG=Debug|Release (default Debug), VERBOSE=1,
# CLEAN=1, LG_HEADLESS_DERIVED_DIR (default /tmp/lg-headless-derived, shared with lg-headless.sh).
#
# Removed: `--use-installed`. It ran /Applications/Lite Gemini.app directly, but shipped Release
# builds no longer contain --live-smoke or --headless (the test capability compiles only with
# LG_HEADLESS_CLI), so an installed app can never run the suite. Always build from source.
# ============================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

for arg in "$@"; do
    if [ "$arg" = "--use-installed" ]; then
        echo "[LIVE SMOKE] Error: --use-installed was removed; installed builds no longer contain --live-smoke. Re-run without it to build from source." >&2
        exit 2
    fi
done

exec "$SCRIPT_DIR/lg-headless.sh" --live-smoke "$@"
