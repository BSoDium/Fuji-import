#!/bin/bash
# Fuji Keep, built with the Command Line Tools (no Xcode). Nothing is installed: the app is left in cull/build.
#   ./build.sh          build cull/build/Fuji Keep.app
#   ./build.sh test     build and run the core tests (temporary folders only)
#   ./build.sh fixtures DIR   fill DIR with generated JPEG+RAF pairs to try the app on (never your photos)
set -euo pipefail
cd "$(dirname "$0")"
OUT="$PWD/build"
TARGET="$(uname -m)-apple-macos14.0"
mkdir -p "$OUT"

case "${1:-}" in
test)
    swiftc -target "$TARGET" Core.swift ExifBlock.swift Properties.swift Tests/main.swift -o "$OUT/cull-tests"
    exec "$OUT/cull-tests" ;;
fixtures)
    exec swift make_fixtures.swift "${2:?folder}" ;;
esac

APP="$OUT/Fuji Keep.app"
swiftc -O -target "$TARGET" -parse-as-library Core.swift ExifBlock.swift Properties.swift App.swift DetailsEditor.swift Demo.swift widget/WidgetCounts.swift -o "$OUT/Fuji Keep"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv "$OUT/Fuji Keep" "$APP/Contents/MacOS/"
rm -rf "$OUT/AppIcon.iconset"
swift make_icon.swift "$OUT/AppIcon.iconset" && iconutil -c icns "$OUT/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns" \
    || echo "(icon not made; the app works without it)"
cat > "$APP/Contents/Info.plist" <<'INFO'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.fuji-cull</string>
  <key>CFBundleName</key><string>Fuji Keep</string>
  <key>CFBundleDisplayName</key><string>Fuji Keep</string>
  <key>CFBundleExecutable</key><string>Fuji Keep</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- fujicull://photo/ID: what a click in the Next Up widget opens. -->
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>Fuji Keep</string>
    <key>CFBundleURLSchemes</key><array><string>fujicull</string></array>
  </dict></array>
</dict></plist>
INFO
# The layered icon (AppIcon.icon, from Icon Composer) needs actool, which comes with Xcode 26 or later. With it,
# macOS draws the icon with Liquid Glass and its dark and tinted looks; without it, the flat AppIcon.icns above is used.
if xcrun --find actool >/dev/null 2>&1; then
    if xcrun actool AppIcon.icon --compile "$APP/Contents/Resources" --app-icon AppIcon --include-all-app-icons \
        --platform macosx --target-device mac --minimum-deployment-target 14.0 \
        --output-partial-info-plist "$OUT/icon-partial.plist" --errors --warnings >"$OUT/actool.log" 2>&1 \
        && [ -f "$APP/Contents/Resources/Assets.car" ]; then
        /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$APP/Contents/Info.plist"
        echo "layered icon compiled (Assets.car)"
    else
        echo "(layered icon not compiled, see build/actool.log; using the flat icon)"
    fi
fi
# Sign with a stable identity when there is one, so macOS keeps the app's privacy permissions (cloud folders, Finder)
# across rebuilds. FUJI_CULL_SIGN_IDENTITY picks one; otherwise the first "Apple Development" certificate in the
# keychain (Xcode > Settings > Accounts > Manage Certificates > + > Apple Development); otherwise ad-hoc, which macOS
# treats as a new app after every build.
IDENTITY="${FUJI_CULL_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -n 1)}"
SIGN_IDENTITY="${IDENTITY:--}" widget/build.sh "$APP"     # the desktop widget, inside the app
if [ -n "$IDENTITY" ] && codesign --force --timestamp=none -s "$IDENTITY" "$APP" 2>"$OUT/codesign.log"; then
    echo "signed as $IDENTITY"
else
    [ -n "$IDENTITY" ] && echo "(could not sign as $IDENTITY, see build/codesign.log; signing ad-hoc)"
    codesign --force -s - "$APP" 2>/dev/null || true
    echo "signed ad-hoc (no Apple Development identity; macOS treats each build as a new app)"
fi
echo "Built $APP"
