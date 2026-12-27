#!/bin/bash
# ./build.sh [true|false]  — LSUIElement value. Builds, ad-hoc signs, installs ~/Applications/LiveSpike.app
set -euo pipefail
cd "$(dirname "$0")"
UIELEMENT="${1:-false}"
TARGET="$(uname -m)-apple-macos27.3"
APP=build/LiveSpike.app; APPEX="$APP/Contents/PlugIns/LiveSpikeWidget.appex"
rm -rf build; mkdir -p "$APP/Contents/MacOS" "$APPEX/Contents/MacOS"
BUILD="$(date +%Y%m%d%H%M%S)"
plist() { printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict>\n%s\n</dict></plist>\n' "$1"; }
common="<key>CFBundleShortVersionString</key><string>0.1</string><key>CFBundleVersion</key><string>$BUILD</string><key>CFBundleInfoDictionaryVersion</key><string>6.0</string><key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array><key>LSMinimumSystemVersion</key><string>14.0</string><key>NSSupportsLiveActivities</key><true/>"
plist "<key>CFBundleIdentifier</key><string>local.livespike</string><key>CFBundleName</key><string>LiveSpike</string><key>CFBundleExecutable</key><string>LiveSpike</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><$UIELEMENT/>$common" > "$APP/Contents/Info.plist"
plist "<key>CFBundleIdentifier</key><string>local.livespike.widget</string><key>CFBundleName</key><string>LiveSpike</string><key>CFBundleDisplayName</key><string>LiveSpike</string><key>CFBundleExecutable</key><string>LiveSpikeWidget</string><key>CFBundlePackageType</key><string>XPC!</string><key>NSExtension</key><dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>$common" > "$APPEX/Contents/Info.plist"
W=build/intents; mkdir -p "$W" "$APP/Contents/Resources"
echo '["AppIntent","LiveActivityIntent","AppShortcutsProvider","AppEntity","AppEnum","EntityQuery"]' > "$W/protocols.json"
SRCS="src/Attributes.swift src/Intent.swift src/main.swift"
swiftc -O -wmo -target "$TARGET" -module-name LiveSpike $SRCS -o "$APP/Contents/MacOS/LiveSpike" \
    -emit-const-values-path "$PWD/$W/LiveSpike.swiftconstvalues" -Xfrontend -const-gather-protocols-file -Xfrontend "$PWD/$W/protocols.json"
for f in $SRCS; do echo "$PWD/$f"; done > "$W/sources.txt"; echo "$PWD/$W/LiveSpike.swiftconstvalues" > "$W/consts.txt"
xcrun appintentsmetadataprocessor --output "$PWD/$APP/Contents/Resources" \
    --toolchain-dir "$(dirname "$(dirname "$(dirname "$(xcrun -f swiftc)")")")" --module-name LiveSpike \
    --sdk-root "$(xcrun --show-sdk-path)" --xcode-version "$(xcodebuild -version | awk '/Build/{print $3}')" \
    --platform-family macOS --deployment-target 27.3 --target-triple "$TARGET" \
    --source-file-list "$W/sources.txt" --swift-const-vals-list "$W/consts.txt" \
    --force
swiftc -O -target "$TARGET" -parse-as-library -application-extension -module-name LiveSpikeWidget \
    -Xlinker -e -Xlinker _NSExtensionMain src/Attributes.swift src/Widget.swift -o "$APPEX/Contents/MacOS/LiveSpikeWidget"
codesign --force --timestamp=none -s - --entitlements src/widget.entitlements "$APPEX"
codesign --force --timestamp=none -s - "$APP"
mkdir -p ~/Applications
pkill -x LiveSpikeWidget 2>/dev/null || true
rm -rf ~/Applications/LiveSpike.app
mv "$APP" ~/Applications/LiveSpike.app
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/LiveSpike.app
echo "installed (LSUIElement=$UIELEMENT)"
