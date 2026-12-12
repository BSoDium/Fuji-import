#!/bin/bash
# Removes everything the prototype put on this Mac. Fuji Import and Fuji Cull are not touched.
set -u
cd "$(dirname "$0")"
DEST="$HOME/Applications/Fuji Widget Prototype.app"
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
pluginkit -r "$DEST/Contents/PlugIns/FujiProtoWidget.appex" 2>/dev/null
"$LSREG" -u "$DEST" 2>/dev/null
"$LSREG" -u "$PWD/build/Fuji Widget Prototype.app" 2>/dev/null
rm -rf "$DEST" build "$HOME/Library/Application Support/FujiWidgetPrototype"
echo "Removed. macOS may keep an empty ~/Library/Containers/local.fuji-widget-prototype.widget folder."
