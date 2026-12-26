#!/bin/bash
# app/widget/build.sh "path/to/Fuji Import.app": builds the live activity's extension and puts it in the app's
# PlugIns. Run it before the app is signed. Exit 1 (nothing added) when this Mac's SDK is older than macOS 27.3: the
# app then works as before, without a live activity. Ad-hoc signed unless SIGN_IDENTITY names another identity.
set -euo pipefail
APP="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
cd "$(dirname "$0")"

TARGET="$(uname -m)-apple-macos27.3"
APPEX="$APP/Contents/PlugIns/FujiImportActivity.appex"
rm -rf "$APPEX"; mkdir -p "$APPEX/Contents/MacOS"

value() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
ID="$(value CFBundleIdentifier)"; VERSION="$(value CFBundleShortVersionString)"; BUILD="$(value CFBundleVersion)"
# macOS caches an extension by its build number: give each local build its own.
BUILD="$BUILD.$(date +%Y%m%d%H%M%S)"

# An extension starts in NSExtensionMain, not main. If the SDK has no ActivityKit for macOS, this is where it fails.
if ! swiftc -O -target "$TARGET" -parse-as-library -application-extension -module-name FujiImportActivity \
    -Xlinker -e -Xlinker _NSExtensionMain ../ImportActivityAttributes.swift ../StageViews.swift ActivityViews.swift ImportActivityWidget.swift \
    -o "$APPEX/Contents/MacOS/FujiImportActivity" 2>/dev/null; then
    rm -rf "$APPEX"; rmdir "$APP/Contents/PlugIns" 2>/dev/null || true
    echo "no live activity: this Mac's developer tools are older than macOS 27.3"
    exit 1
fi

cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID.activity</string>
  <key>CFBundleName</key><string>Fuji Import</string>
  <key>CFBundleDisplayName</key><string>Fuji Import</string>
  <key>CFBundleExecutable</key><string>FujiImportActivity</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSSupportsLiveActivities</key><true/>
  <key>NSExtension</key><dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>
</dict></plist>
PLIST

sign() { codesign --force --timestamp=none -s "$1" --entitlements widget.entitlements "$APPEX"; }
sign "${SIGN_IDENTITY:--}" 2>/dev/null || sign -
# A process left over from the previous build is asked to draw with the new files and gets an empty view.
[ -n "${FUJI_NO_PKILL:-}" ] || pkill -x FujiImportActivity 2>/dev/null || true     # not for a throwaway demo: it must not touch the installed app's
echo "live activity added"
