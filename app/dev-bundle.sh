#!/bin/bash
# app/dev-bundle.sh "/some/folder/Fuji Import.app": a throwaway copy of the app for trying changes, with its own
# bundle id (local.fuji-import.dev), so it never touches the installed one's permissions or registration. Built as
# install.sh builds it, with the live activity extension if the Mac's tools have the SDK for it.
set -euo pipefail
cd "$(dirname "$0")"
APP="$1"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
./compile.sh "$APP/Contents/MacOS/Fuji Import"
T="$(mktemp -d)"
swift make_icon.swift "$T/AppIcon.iconset" && iconutil -c icns "$T/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns" || true
rm -rf "$T"
cat > "$APP/Contents/Info.plist" <<'INFO'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.fuji-import.dev</string>
  <key>CFBundleName</key><string>Fuji Import</string>
  <key>CFBundleDisplayName</key><string>Fuji Import</string>
  <key>CFBundleExecutable</key><string>Fuji Import</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
  <key>NSSupportsLiveActivities</key><true/>
</dict></plist>
INFO
widget/build.sh "$APP" || true
codesign --force -s - "$APP" 2>/dev/null
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
echo "built $APP"
