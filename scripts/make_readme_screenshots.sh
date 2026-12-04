#!/bin/zsh
# Regenerates the README screenshots in assets/screenshots/ from a Debug build running in
# ScreenshotDemo mode (see LiteGemini/App/ScreenshotDemo.swift). No Google account is involved:
# the window shows a fake account and canned replies.
#
# The build uses its own bundle ID, so an installed Lite Gemini keeps its settings, WebKit data
# and hotkeys. Each shot brings the demo window to the front for a few seconds; don't type while
# it runs.
#
# Usage: scripts/make_readme_screenshots.sh
set -euo pipefail

ROOT=${0:A:h:h}
OUT="$ROOT/assets/screenshots"
WORK=$(mktemp -d -t litegemini-shots)
BUNDLE_ID=io.github.tdhsc.LiteGemini.shots
APP="$WORK/dd/Build/Products/Debug/Lite Gemini.app"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}

cleanup() {
  pkill -f "$APP/Contents/MacOS" 2>/dev/null || true
  defaults delete "$BUNDLE_ID" 2>/dev/null || true
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$APP" 2>/dev/null || true
  rm -rf "$WORK" \
    "$HOME/Library/WebKit/$BUNDLE_ID" \
    "$HOME/Library/Caches/$BUNDLE_ID" \
    "$HOME/Library/HTTPStorages/$BUNDLE_ID"
}
trap cleanup EXIT

echo "Building demo app..."
xcodebuild -project "$ROOT/LiteGemini.xcodeproj" -scheme "Lite Gemini" -configuration Debug \
  -derivedDataPath "$WORK/dd" PRODUCT_BUNDLE_IDENTIFIER=$BUNDLE_ID CODE_SIGN_IDENTITY=- \
  build -quiet

# Global hotkeys off (so they can't clash with an installed copy) and no update checks.
for key in customHotKey newChatHotKey newTemporaryChatHotKey quickNewHotKey quickNewTemporaryHotKey quickRecentHotKey; do
  defaults write $BUNDLE_ID $key -data ""
done
defaults write $BUNDLE_ID SUEnableAutomaticChecks -bool NO
defaults write $BUNDLE_ID SUHasLaunchedBefore -bool YES

# Tiny helper that prints "<id> <layer> <onscreen> <w> <h> <x> <y>" for each window of a pid.
cat > "$WORK/winlist.swift" <<'EOF'
import CoreGraphics
let pid = Int32(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String: Any]]
for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid {
    let b = w[kCGWindowBounds as String] as! [String: Any]
    let onscreen = (w[kCGWindowIsOnscreen as String] as? Bool) == true ? 1 : 0
    print(w[kCGWindowNumber as String]!, w[kCGWindowLayer as String]!, onscreen,
          Int(b["Width"] as! Double), Int(b["Height"] as! Double), Int(b["X"] as! Double), Int(b["Y"] as! Double))
}
EOF
swiftc -O -o "$WORK/winlist" "$WORK/winlist.swift"

# launch <scene> <light|dark> <seconds>; sets $pid
launch() {
  local appearance
  if [[ $2 == dark ]]; then appearance=(-NSRequiresAquaSystemAppearance NO -AppleInterfaceStyle Dark)
  else appearance=(-NSRequiresAquaSystemAppearance YES); fi
  open -n "$APP" --args -LiteGeminiScreenshotDemo $1 $appearance
  sleep $3
  pid=$(pgrep -f "$APP/Contents/MacOS" | head -1)
}

quit() {
  pkill -f "$APP/Contents/MacOS" || true
  sleep 1
}

mkdir -p "$OUT"
for mode in light dark; do
  echo "Capturing $mode..."

  # Main window with the featured conversation.
  launch main $mode 4
  wid=$("$WORK/winlist" $pid | awk '$2==0 && $3==1 && $4>=500 {print $1; exit}')
  screencapture -x -l $wid "$OUT/main-$mode.png"
  quit

  # Quick bar. Liquid Glass needs what's behind it, so capture the screen region around the bar
  # (over the demo main window) instead of the bare panel.
  launch quick $mode 5
  read -r _ _ _ w h x y <<< "$("$WORK/winlist" $pid | awk '$2==3 && $3==1 {print; exit}')"
  screencapture -x -R$((x-48)),$((y-40)),$((w+96)),$((h+80)) "$OUT/quick-bar-$mode.png"
  quit

  # Quick mini window after an answer.
  launch quick-answer $mode 6
  wid=$("$WORK/winlist" $pid | awk '$2==3 && $3==1 {print $1; exit}')
  screencapture -x -l $wid "$OUT/quick-answer-$mode.png"
  quit
done

echo "Done. Review the images in $OUT before committing."
