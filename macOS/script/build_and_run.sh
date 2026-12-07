#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source script/toolchain.sh
MODE="${1:-run}"
APP_NAME=VersalChat
APP_BUNDLE="$PWD/dist/VersalChat.app"
if [[ "$MODE" != "--build-only" ]]; then pkill -x "$APP_NAME" >/dev/null 2>&1 || true; fi
swift build --build-system native --sdk "$VERSAL_SDK"
BIN="$(swift build --build-system native --sdk "$VERSAL_SDK" --show-bin-path)/VersalChat"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
cp "$BIN" "$APP_BUNDLE/Contents/MacOS/VersalChat"
cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>VersalChat</string>
<key>CFBundleIdentifier</key><string>uk.iclibera.VersalChat</string>
<key>CFBundleName</key><string>Versal Chat</string>
<key>CFBundleDisplayName</key><string>Versal Chat</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
xattr -cr "$APP_BUNDLE"
codesign --force --sign - --identifier uk.iclibera.VersalChat "$APP_BUNDLE"
case "$MODE" in
  --build-only) ;;
  --debug) lldb -- "$APP_BUNDLE/Contents/MacOS/VersalChat" ;;
  --logs|--telemetry) open -n "$APP_BUNDLE"; /usr/bin/log stream --info --style compact --predicate 'process == "VersalChat"' ;;
  --verify) open -n "$APP_BUNDLE"; sleep 2; pgrep -x VersalChat >/dev/null ;;
  run) open -n "$APP_BUNDLE" ;;
  *) echo 'Usage: script/build_and_run.sh [--build-only|--verify|--debug|--logs|--telemetry]'; exit 2 ;;
esac
