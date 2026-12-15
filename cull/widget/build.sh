#!/bin/bash
# widget/build.sh "path/to/Fuji Cull.app": builds the widget and puts it in the app's PlugIns, with the app's version.
# Run it before signing the app. It signs the widget ad-hoc unless SIGN_IDENTITY names another identity.
set -euo pipefail
APP="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
cd "$(dirname "$0")"
TARGET="$(uname -m)-apple-macos14.0"
APPEX="$APP/Contents/PlugIns/FujiCullWidget.appex"
rm -rf "$APPEX"; mkdir -p "$APPEX/Contents/MacOS"

value() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
ID="$(value CFBundleIdentifier)"; VERSION="$(value CFBundleShortVersionString)"; BUILD="$(value CFBundleVersion)"
# macOS caches a widget by its build number: local builds are all "1", so give each its own.
[ "$BUILD" != 1 ] || BUILD="$(date +%Y%m%d%H%M%S)"

cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID.widget</string>
  <key>CFBundleName</key><string>Fuji Cull</string>
  <key>CFBundleDisplayName</key><string>Fuji Cull</string>
  <key>CFBundleExecutable</key><string>FujiCullWidget</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSExtension</key><dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>
</dict></plist>
PLIST

# An extension starts in NSExtensionMain, not main: the flags Xcode would pass for a widget target.
swiftc -O -target "$TARGET" -parse-as-library -application-extension -module-name FujiCullWidget \
    -Xlinker -e -Xlinker _NSExtensionMain CountsView.swift Widget.swift -o "$APPEX/Contents/MacOS/FujiCullWidget"
sign() { codesign --force --timestamp=none -s "$1" --entitlements widget.entitlements "$APPEX"; }
sign "${SIGN_IDENTITY:--}" 2>/dev/null || sign -
# A widget process left over from the previous build is asked to draw with the new files and gets an empty tile
# ("Bundle version did not match"). Stopping it makes macOS start the new one.
pkill -x FujiCullWidget 2>/dev/null || true
echo "widget added"
