#!/bin/bash
launchctl bootout "gui/$(id -u)/local.fuji-import" 2>/dev/null
rm -f "$HOME/Library/LaunchAgents/local.fuji-import.plist"
rm -rf "$HOME/Applications/Fuji Import.app"
echo "Removed. Settings and log remain in ~/Library/Application Support/FujiImport"
