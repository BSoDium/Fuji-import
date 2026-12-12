#!/bin/bash
# Throwaway. ./build.sh builds into ./build; ./build.sh install also copies the app to ~/Applications and registers it.
# SIGN_IDENTITY=- signs ad-hoc; default is the first Apple Development certificate. ./uninstall.sh undoes it all.
set -euo pipefail
cd "$(dirname "$0")"
TARGET="$(uname -m)-apple-macos14.0"
NAME="Fuji Widget Prototype"
ID="local.fuji-widget-prototype"
APP="build/$NAME.app"
APPEX="$APP/Contents/PlugIns/FujiProtoWidget.appex"
rm -rf build; mkdir -p "$APP/Contents/MacOS" "$APPEX/Contents/MacOS"

SDKV="$(xcrun --sdk macosx --show-sdk-version)"; SDKB="$(xcrun --sdk macosx --show-sdk-build-version)"
XCB="$(xcodebuild -version 2>/dev/null | awk '/Build version/{print $3}')"
STAMP="$(date +%Y%m%d%H%M%S)"   # a new build number each time, so macOS does not serve a cached widget
# The DT keys are what Xcode stamps into a bundle.
plist() { # path identifier executable type extra
    cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$2</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$3</string>
  <key>CFBundlePackageType</key><string>$4</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>$STAMP</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>DTCompiler</key><string>com.apple.compilers.llvm.clang.1_0</string>
  <key>DTPlatformName</key><string>macosx</string>
  <key>DTPlatformVersion</key><string>$SDKV</string>
  <key>DTPlatformBuild</key><string>$SDKB</string>
  <key>DTSDKName</key><string>macosx$SDKV</string>
  <key>DTSDKBuild</key><string>$SDKB</string>
  <key>DTXcodeBuild</key><string>$XCB</string>
  <key>BuildMachineOSBuild</key><string>$(sw_vers -buildVersion)</string>
  <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  $5
</dict></plist>
PLIST
}
plist "$APP/Contents/Info.plist" "$ID" FujiProtoHost APPL ""
plist "$APPEX/Contents/Info.plist" "$ID.widget" FujiProtoWidget 'XPC!' \
    '<key>NSExtension</key><dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>'

swiftc -O -target "$TARGET" Host.swift -o "$APP/Contents/MacOS/FujiProtoHost"
# An extension starts in NSExtensionMain, not main: the flags Xcode would pass for a widget target.
swiftc -O -target "$TARGET" -parse-as-library -application-extension -module-name FujiProtoWidget \
    -Xlinker -e -Xlinker _NSExtensionMain Widget.swift -o "$APPEX/Contents/MacOS/FujiProtoWidget"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -n 1)}"
IDENTITY="${IDENTITY:--}"
codesign --force --timestamp=none -s "$IDENTITY" --entitlements widget.entitlements "$APPEX"
codesign --force --timestamp=none -s "$IDENTITY" "$APP"
echo "Built $APP (signed: $IDENTITY)"

if [ "${1:-}" = install ]; then
    DEST="$HOME/Applications/$NAME.app"
    rm -rf "$DEST"; mkdir -p "$HOME/Applications"; ditto "$APP" "$DEST"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
    pluginkit -a "$DEST/Contents/PlugIns/FujiProtoWidget.appex"
    echo "Installed $DEST"
fi
