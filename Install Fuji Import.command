#!/bin/bash
# Double-click this file in Finder to install Fuji Import, or to update it (your settings are kept).
# It asks for the folder your photos should go to, then runs install.sh next to it.
set -uo pipefail
# Homebrew links this file into its bin folder as `fuji-import-setup`: follow the link back to the real folder.
self="${BASH_SOURCE[0]}"
while [ -L "$self" ]; do
    target="$(/usr/bin/readlink "$self")"
    case "$target" in /*) self="$target" ;; *) self="$(dirname "$self")/$target" ;; esac
done
cd "$(dirname "$self")" || exit 1

say() { printf '\n%s\n' "$*"; }
dialog() {  # dialog "message" -> shows a Mac dialog with an OK button
    /usr/bin/osascript -e 'on run a' -e 'display dialog (item 1 of a) buttons {"OK"} default button 1 with title "Fuji Import" with icon note' -e 'end run' "$1" >/dev/null 2>&1
}
finish() { say "You can close this window."; exit "${1:-0}"; }
# True when a cloud drive holds the settings backup of an earlier setup, in any style install.sh restores from:
# backup-*.json (current) or config.json (earlier versions), in a File Provider drive or in iCloud Drive.
# A pattern that matches nothing stays as written and is no file, so any one match is enough.
previous_backup() {
    local f
    for f in "$HOME"/Library/CloudStorage/*/FujiImport/backup-*.json \
             "$HOME"/Library/CloudStorage/*/FujiImport/config.json \
             "$HOME/Library/Mobile Documents/com~apple~CloudDocs/FujiImport"/backup-*.json \
             "$HOME/Library/Mobile Documents/com~apple~CloudDocs/FujiImport/config.json"; do
        [ -f "$f" ] && return 0
    done
    return 1
}

clear
say "Fuji Import installer"
say "This sets up Fuji Import on this Mac. Nothing on your camera cards or in your photo folders is changed."

# 1. Apple's free Command Line Tools: Fuji Import uses the Python and Swift that come with them.
if ! /usr/bin/xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
    say "First, macOS needs Apple's free Command Line Tools: Fuji Import is built on this Mac with the Python and Swift in them."
    say "It's a download of about 1 GB from Apple, and can take 10 minutes or more. You only need it once."
    /usr/bin/xcode-select --install >/dev/null 2>&1
    dialog "macOS will now ask to install the Command Line Tools. Click Install and wait for it to finish (it can take 10 minutes or more).

Then double-click \"Install Fuji Import\" again."
    finish 1
fi

DATA="$HOME/Library/Application Support/FujiImport"
FOLDER=""
if [ -f "$DATA/config.json" ] && grep -q '"destination"' "$DATA/config.json"; then
    say "Fuji Import is already set up on this Mac: updating it. Your settings and photo folder are kept."
elif previous_backup; then
    say "Found the settings of a previous installation in your cloud folder: restoring them."
else
    # 2. A new setup: ask where photos should go.
    START="$HOME/Library/CloudStorage"; [ -d "$START" ] || START="$HOME"
    FOLDER=$(/usr/bin/osascript -e 'on run a' \
        -e 'POSIX path of (choose folder with prompt "Choose the folder your photos should be copied to. Pick a folder in your cloud drive: iCloud Drive, Dropbox, Google Drive, OneDrive or Nextcloud, in the Finder sidebar." default location (POSIX file (item 1 of a)))' \
        -e 'end run' "$START" 2>/dev/null) || { say "No folder was chosen, so nothing was installed."; finish 1; }
    FOLDER="${FOLDER%/}"
    case "$FOLDER" in
    "$HOME"/Library/CloudStorage/*|"$HOME/Library/Mobile Documents"/*) ;;   # Nextcloud, Dropbox… and iCloud Drive
    *)
        ANSWER=$(/usr/bin/osascript -e 'on run a' \
            -e 'button returned of (display dialog "This folder is not in a cloud drive, so Fuji Import can never confirm your photos were uploaded, and will never say a card is safe to format.\n\nUse it anyway?" buttons {"Choose Another", "Use Anyway"} default button 1 with title "Fuji Import" with icon caution)' \
            -e 'end run' 2>/dev/null)
        [ "$ANSWER" = "Use Anyway" ] || { say "Nothing was installed. Double-click the installer again to choose another folder."; finish 1; }
        ;;
    esac
    say "Photos will be copied to: $FOLDER"
fi

# 3. Install (builds the app on this Mac, sets up the background check). See install.sh.
say "Installing…"
if [ -n "$FOLDER" ]; then ./install.sh "$FOLDER"; else ./install.sh; fi || {
    say "Something went wrong (see the lines above). Nothing on your cards was touched."
    say "If you need help, open an issue at https://github.com/BSoDium/Fuji-import/issues and paste these lines."
    finish 1
}

open -g "$HOME/Applications/Fuji Import.app" 2>/dev/null
dialog "Fuji Import is installed.

1. When macOS asks to allow notifications from Fuji Import, click Allow.
2. If you use Apple Intelligence: in System Settings > Notifications, turn off notification summaries for Fuji Import, so a warning is never reworded.
3. Insert a camera card. Click Allow when macOS asks for access to the card and to your cloud folder.

Only format a card after Fuji Import says it is safe to format."
finish 0
