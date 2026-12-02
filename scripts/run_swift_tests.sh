#!/bin/bash
# ============================================================
# run_swift_tests.sh - Standalone Swift 6 Test Runners
#
# Compiles each runner together with the real LiteGemini sources it
# exercises (Swift 6, MainActor default isolation, warnings as errors),
# then runs it. CI calls this script, so the source lists below are the
# single source of truth for both local runs and CI.
#
# Usage:
#   ./scripts/run_swift_tests.sh            # all suites
#   ./scripts/run_swift_tests.sh offline    # protocol & algorithm contract tests
#   ./scripts/run_swift_tests.sh webkit     # offscreen WebKit behavioral tests
#
# Environment:
#   JOBS=<n>   Parallel compile jobs per suite (default: logical CPU count)
#
# Suites compile concurrently, each with -j, because swiftc compiles one
# file at a time without -j. Suites then run one after another, since the
# WebKit suite has wall-clock timeouts that CPU contention could trip.
# ============================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT"

# The Command Line Tools swiftc lacks the SwiftUI macro plugins (@State) these
# sources need. Fall back to full Xcode only when xcode-select points at the
# Command Line Tools, so an Xcode chosen by xcode-select or the caller wins.
if [ -z "${DEVELOPER_DIR:-}" ] \
    && [[ "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* ]] \
    && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

JOBS="${JOBS:-$(sysctl -n hw.ncpu)}"
SWIFTC_FLAGS=(
    -parse-as-library
    -swift-version 6
    -default-isolation MainActor
    -target arm64-apple-macosx14.0
    -warnings-as-errors
    -j"$JOBS"
)

OFFLINE_SOURCES=(
    LiteGemini/Domain/AccountModels.swift
    LiteGemini/Domain/GeminiURLRoute.swift
    LiteGemini/Domain/ChatModels.swift
    LiteGemini/Domain/ComposerModels.swift
    LiteGemini/Domain/V22Models.swift
    LiteGemini/Domain/ChatTransport.swift
    LiteGemini/Bridge/GeminiBridgeSelectors.swift
    LiteGemini/Bridge/GeminiPayloadParser.swift
    LiteGemini/Bridge/GeminiGraphQLClient.swift
    LiteGemini/Store/BtwPromptBuilder.swift
    LiteGemini/Store/TurnSpeechController.swift
    LiteGemini/UI/DesignSystem/LiquidGlass.swift
    LiteGemini/UI/Composer/FolderAttachmentScanner.swift
    LiteGemini/UI/Composer/ComposerTextView.swift
    scripts/run_offline_contract_tests.swift
)

WEBKIT_SOURCES=(
    LiteGemini/Domain/AccountModels.swift
    LiteGemini/Domain/GeminiURLRoute.swift
    LiteGemini/Domain/ChatModels.swift
    LiteGemini/Domain/ComposerModels.swift
    LiteGemini/Domain/V22Models.swift
    LiteGemini/Domain/ChatTransport.swift
    LiteGemini/Storage/SWRConversationCache.swift
    LiteGemini/UI/Composer/FolderAttachmentScanner.swift
    LiteGemini/Bridge/GeminiBridgeSelectors.swift
    LiteGemini/Bridge/GeminiPayloadParser.swift
    LiteGemini/Bridge/GeminiGraphQLClient.swift
    LiteGemini/Bridge/GeminiBridgeScript.swift
    LiteGemini/Bridge/GeminiRenderSuppressor.swift
    LiteGemini/Bridge/GeminiActionDriver.swift
    LiteGemini/Bridge/GeminiSessionEngine.swift
    LiteGemini/WebKitHost/GeminiBaseWebView.swift
    LiteGemini/WebKitHost/ClassicWebScripts.swift
    LiteGemini/WebKitHost/NewWindowRouter.swift
    LiteGemini/WebKitHost/PopupWindowController.swift
    LiteGemini/WebKitHost/PopupCoordinator.swift
    LiteGemini/WebKitHost/DownloadManager.swift
    LiteGemini/WebKitHost/TemporaryChatController.swift
    LiteGemini/Store/BtwPromptBuilder.swift
    LiteGemini/Store/ComposerDraftState.swift
    LiteGemini/Store/ChatSessionStore.swift
    scripts/run_webkit_behavior_tests.swift
)

case "${1:-all}" in
    all) SUITES=(offline webkit) ;;
    offline|webkit) SUITES=("$1") ;;
    -h|--help)
        sed -n '3,20p' "$0" | sed 's/^# \{0,1\}//'
        exit 0
        ;;
    *)
        echo "[SWIFT TESTS] Error: unknown suite '$1' (expected offline, webkit, or all)." >&2
        exit 2
        ;;
esac

BUILD_DIR="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/lg-swift-tests.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT

compile_suite() {
    local suite=$1
    local -a sources
    if [ "$suite" = "offline" ]; then
        sources=("${OFFLINE_SOURCES[@]}")
    else
        sources=("${WEBKIT_SOURCES[@]}")
    fi
    xcrun --sdk macosx swiftc "${SWIFTC_FLAGS[@]}" "${sources[@]}" -o "$BUILD_DIR/$suite" \
        >"$BUILD_DIR/$suite.compile.log" 2>&1
}

echo "[SWIFT TESTS] Compiling ${SUITES[*]} (-j$JOBS each, suites in parallel)..."
COMPILE_START=$SECONDS
PIDS=()
for suite in "${SUITES[@]}"; do
    compile_suite "$suite" &
    PIDS+=($!)
done

FAILED=()
for i in "${!SUITES[@]}"; do
    suite=${SUITES[$i]}
    if wait "${PIDS[$i]}"; then
        # Surface any non-fatal compiler output (notes, remarks) too.
        cat "$BUILD_DIR/$suite.compile.log"
    else
        echo "[SWIFT TESTS] Error: $suite suite failed to compile:" >&2
        cat "$BUILD_DIR/$suite.compile.log" >&2
        FAILED+=("$suite (compile)")
    fi
done
echo "[SWIFT TESTS] Compile finished in $((SECONDS - COMPILE_START))s."

for suite in "${SUITES[@]}"; do
    [ -x "$BUILD_DIR/$suite" ] || continue
    echo "[SWIFT TESTS] Running $suite suite..."
    RUN_START=$SECONDS
    if ! "$BUILD_DIR/$suite"; then
        FAILED+=("$suite")
    fi
    echo "[SWIFT TESTS] $suite suite finished in $((SECONDS - RUN_START))s."
done

if [ "${#FAILED[@]}" -gt 0 ]; then
    echo "[SWIFT TESTS] FAILED: ${FAILED[*]}" >&2
    exit 1
fi
echo "[SWIFT TESTS] All suites passed."
