#!/bin/bash
# Build a proper ClaudeAutoContinue.app bundle around the SwiftPM release binary.
# A bundle is required for UserNotifications (they need a bundle identifier) and gives
# us a clean double-clickable / `open`-able app. The dock icon is hidden at runtime via
# setActivationPolicy(.accessory) AND via LSUIElement below.
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="ClaudeAutoContinue"
BUNDLE_ID="com.local.claudeautocontinue"
VERSION="1.0"

echo "==> swift build -c release"
swift build -c release

BIN=".build/release/${APP_NAME}"
if [[ ! -x "$BIN" ]]; then
  echo "Build did not produce $BIN" >&2
  exit 1
fi

APP="${APP_NAME}.app"
echo "==> assembling ${APP}"
rm -rf "$APP"
mkdir -p "${APP}/Contents/MacOS"
mkdir -p "${APP}/Contents/Resources"
cp "$BIN" "${APP}/Contents/MacOS/${APP_NAME}"

# App icon (built by make_icon.py → AppIcon.icns). Optional but bundled if present.
ICON_PLIST=""
if [[ -f "AppIcon.icns" ]]; then
  cp "AppIcon.icns" "${APP}/Contents/Resources/AppIcon.icns"
  ICON_PLIST='  <key>CFBundleIconFile</key>       <string>AppIcon</string>'
  echo "==> bundled AppIcon.icns"
else
  echo "==> (no AppIcon.icns — run ./make_icon.py to generate one)"
fi

cat > "${APP}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>            <string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key>     <string>Claude AutoContinue</string>
  <key>CFBundleIdentifier</key>      <string>${BUNDLE_ID}</string>
  <key>CFBundleVersion</key>         <string>${VERSION}</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundlePackageType</key>     <string>APPL</string>
  <key>CFBundleExecutable</key>      <string>${APP_NAME}</string>
${ICON_PLIST}
  <key>LSMinimumSystemVersion</key>  <string>14.0</string>
  <!-- Menu-bar-only agent app: no dock icon. -->
  <key>LSUIElement</key>            <true/>
</dict>
</plist>
PLIST

# Ad-hoc codesign so macOS will run it and so notifications behave.
echo "==> ad-hoc codesign"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || \
  echo "   (codesign skipped/failed — the app still runs locally)"

echo ""
echo "Built ./${APP}"
echo "Run it with:   open ./${APP}"
echo "Look for the bolt icon in your menu bar."
