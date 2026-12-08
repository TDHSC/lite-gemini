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
#   ./scripts/run_swift_tests.sh logic      # routing, Markdown, export & session store
#
# Environment:
#   JOBS=<n>                  Parallel compile jobs per suite (default: logical CPU count)
#   LG_SWIFT_TEST_CACHE=<dir> Where the logic suite keeps its SwiftPM package and
#                             build products (default: ~/Library/Caches/lg-swift-tests)
#
# Suites compile concurrently, each with -j, because swiftc compiles one
# file at a time without -j. Suites then run one after another, since the
# WebKit suite has wall-clock timeouts that CPU contention could trip.
#
# The logic suite is built differently: IncrementalMarkdownParser imports
# swift-markdown, which plain swiftc cannot link. So the script generates a
# throwaway SwiftPM package whose target symlinks the listed sources, pins
# swift-markdown and swift-cmark to the versions in the app's Package.resolved,
# and builds it with `swift build`. The package lives in a persistent cache so
# the two dependencies are fetched and compiled once (~15s), not on every run.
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

# Built as a SwiftPM package (see header), so each file is symlinked into one
# target directory; basenames must therefore be unique.
LOGIC_SOURCES=(
    LiteGemini/Domain/AccountModels.swift
    LiteGemini/Domain/GeminiURLRoute.swift
    LiteGemini/Domain/ChatModels.swift
    LiteGemini/Domain/ComposerModels.swift
    LiteGemini/Domain/V22Models.swift
    LiteGemini/Domain/ChatTransport.swift
    LiteGemini/Bridge/GeminiBridgeSelectors.swift
    LiteGemini/Bridge/GeminiPayloadParser.swift
    LiteGemini/Markdown/IncrementalMarkdownParser.swift
    LiteGemini/Markdown/MarkdownProseLayout.swift
    LiteGemini/Storage/SWRConversationCache.swift
    LiteGemini/Store/BtwPromptBuilder.swift
    LiteGemini/Store/ComposerDraftState.swift
    LiteGemini/Store/ChatSessionStore.swift
    LiteGemini/Store/ChatActionAvailability.swift
    LiteGemini/Store/BtwSessionStore.swift
    LiteGemini/Store/IdleReleasingTransportSlot.swift
    LiteGemini/QuickMode/QuickWorkspaceController.swift
    LiteGemini/Store/ConversationDocumentExporter.swift
    LiteGemini/Store/TurnSpeechController.swift
    LiteGemini/UI/Composer/ComposerQuoteBannerListView.swift
    LiteGemini/UI/DesignSystem/LiquidGlass.swift
    scripts/run_logic_tests.swift
)

case "${1:-all}" in
    all) SUITES=(offline webkit logic) ;;
    offline|webkit|logic) SUITES=("$1") ;;
    -h|--help)
        sed -n '3,30p' "$0" | sed 's/^# \{0,1\}//'
        exit 0
        ;;
    *)
        echo "[SWIFT TESTS] Error: unknown suite '$1' (expected offline, webkit, logic, or all)." >&2
        exit 2
        ;;
esac

BUILD_DIR="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/lg-swift-tests.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT

RESOLVED_FILE="LiteGemini.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"

# Prints the version the app pins for a package identity in Package.resolved.
pinned_version() {
    python3 -I -c '
import json, sys
pins = json.load(open(sys.argv[1]))["pins"]
print(next(p["state"]["version"] for p in pins if p["identity"] == sys.argv[2]))
' "$RESOLVED_FILE" "$1"
}

compile_logic_suite() {
    # One package per checkout, so worktrees building at the same time never share a directory.
    local cache_root="${LG_SWIFT_TEST_CACHE:-$HOME/Library/Caches/lg-swift-tests}"
    local package_dir
    package_dir="$cache_root/logic-$(printf '%s' "$PROJECT_ROOT" | shasum | cut -c1-12)"
    local target_dir="$package_dir/Sources/LogicTests"

    rm -rf "$target_dir"
    mkdir -p "$target_dir"
    local source
    for source in "${LOGIC_SOURCES[@]}"; do
        ln -s "$PROJECT_ROOT/$source" "$target_dir/$(basename "$source")"
    done

    local markdown_version cmark_version manifest
    markdown_version=$(pinned_version swift-markdown)
    cmark_version=$(pinned_version swift-cmark)
    manifest=$(cat <<EOF
// swift-tools-version: 6.2
// Generated by scripts/run_swift_tests.sh; edits are overwritten on the next run.
import PackageDescription

let package = Package(
    name: "LogicTests",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-markdown", exact: "$markdown_version"),
        .package(url: "https://github.com/swiftlang/swift-cmark.git", exact: "$cmark_version"),
    ],
    targets: [
        .executableTarget(
            name: "LogicTests",
            dependencies: [.product(name: "Markdown", package: "swift-markdown")],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .defaultIsolation(MainActor.self),
                .unsafeFlags(["-warnings-as-errors"]),
            ]
        ),
    ]
)
EOF
)
    # Rewrite only on change so SwiftPM keeps its cached manifest and resolution.
    if [ "$(cat "$package_dir/Package.swift" 2>/dev/null)" != "$manifest" ]; then
        printf '%s\n' "$manifest" > "$package_dir/Package.swift"
    fi

    swift build --package-path "$package_dir" -j "$JOBS" || return 1
    cp "$(swift build --package-path "$package_dir" --show-bin-path)/LogicTests" "$BUILD_DIR/logic"
}

compile_suite() {
    local suite=$1
    local -a sources
    if [ "$suite" = "logic" ]; then
        # swift build prints one progress line per build step; keep only its verdict on success.
        if compile_logic_suite >"$BUILD_DIR/$suite.compile.log" 2>&1; then
            tail -n 1 "$BUILD_DIR/$suite.compile.log" >"$BUILD_DIR/$suite.compile.log.tail"
            mv "$BUILD_DIR/$suite.compile.log.tail" "$BUILD_DIR/$suite.compile.log"
            return 0
        fi
        return 1
    fi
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
