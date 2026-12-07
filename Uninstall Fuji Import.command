#!/bin/bash
# Double-click this file in Finder to remove Fuji Import. Your photos, and the settings backup in your cloud folder,
# are not touched. The import history stays in ~/Library/Application Support/FujiImport, so a later install
# still knows which photos were already imported.
cd "$(dirname "$0")" || exit 1
clear
bash ./uninstall.sh
printf '\n%s\n' "Your photos were not touched. You can close this window."
