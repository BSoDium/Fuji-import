#!/bin/bash
# Double-click this file in Finder to remove Fuji Import. Your photos, and the settings backup in your cloud folder,
# are not touched. The import history stays in ~/Library/Application Support/FujiImport, so a later install
# still knows which photos were already imported.
# Homebrew links this file into its bin folder as `fuji-import-remove`: follow the link back to the real folder.
self="${BASH_SOURCE[0]}"
while [ -L "$self" ]; do
    target="$(/usr/bin/readlink "$self")"
    case "$target" in /*) self="$target" ;; *) self="$(dirname "$self")/$target" ;; esac
done
cd "$(dirname "$self")" || exit 1
clear
bash ./uninstall.sh
printf '\n%s\n' "Your photos were not touched. You can close this window."
