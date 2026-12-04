#!/bin/bash
# Usage: ./install.sh [destination folder]
#   With no folder, settings are restored from a FujiImport folder in your Nextcloud (set up on a previous Mac).
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
DATA="$HOME/Library/Application Support/FujiImport"
APP="$HOME/Applications/Fuji Import.app"
AGENT="$HOME/Library/LaunchAgents/local.fuji-import.plist"
command -v swiftc >/dev/null && /usr/bin/python3 -c "" 2>/dev/null || {
  echo "Apple's Command Line Tools are needed. Run: xcode-select --install, then run this again."; exit 1; }
mkdir -p "$DATA" "$HOME/Applications" "$HOME/Library/LaunchAgents"
cp "$SRC/fuji_import.py" "$SRC/uninstall.sh" "$DATA/"
swiftc -O "$SRC/upload_status.swift" -o "$DATA/upload-status"

/usr/bin/python3 - "$DATA" "${1:-}" <<'PY'
import glob, json, os, sys
data, dest = sys.argv[1], sys.argv[2]
cfg_path = os.path.join(data, "config.json")
cfg = json.load(open(cfg_path)) if os.path.exists(cfg_path) else {
    "extensions": ["jpg", "jpeg", "raf", "hif", "heif", "mov", "mp4"], "eject_when_done": True}
if not dest and "destination" not in cfg:
    found = sorted(glob.glob(os.path.expanduser("~/Library/CloudStorage/*/FujiImport/config.json")))
    if not found:
        sys.exit("No previous setup found in your cloud drives. Pass the destination folder: ./install.sh <folder>")
    old = json.load(open(found[0]))
    root = os.path.dirname(os.path.dirname(found[0]))
    cfg.update({k: v for k, v in old.items() if k not in ("destination", "destination_relative", "backup_dir")})
    dest = os.path.join(root, old.get("destination_relative") or old["destination"])
    print(f"Restored settings from {found[0]}")
if dest:
    dest = os.path.abspath(os.path.expanduser(dest))
    if not os.path.isdir(dest):
        sys.exit(f"Not a folder: {dest}")
    cfg["destination"], cfg["destination_inode"] = dest, os.stat(dest).st_ino
parts = cfg["destination"].split(os.sep)
if "CloudStorage" in parts:
    root = os.sep.join(parts[:parts.index("CloudStorage") + 2])
    cfg["backup_dir"] = os.path.join(root, "FujiImport")
json.dump(cfg, open(cfg_path, "w"), indent=2, ensure_ascii=False)
print("Photos will go to", cfg["destination"])
if cfg.get("backup_dir"):
    print("Settings and import history are backed up in", cfg["backup_dir"])
PY

# An app wrapper gives macOS something to attach card and cloud-folder permissions to, and is the manual button.
rm -rf "$APP"
osacompile -o "$APP" \
  -e 'do shell script "/usr/bin/python3 " & quoted form of (POSIX path of (path to home folder) & "Library/Application Support/FujiImport/fuji_import.py") & " --manual"'
plutil -replace LSUIElement -bool true "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.fuji-import "$APP/Contents/Info.plist"
plutil -replace NSRemovableVolumesUsageDescription -string "Read photos from your camera card." "$APP/Contents/Info.plist"
codesign --force --deep -s - "$APP" 2>/dev/null

# Runs at login, on every mount (card inserted) and every 5 minutes. It starts the app only when a camera card is
# present or uploads are still waiting for confirmation, so it costs nothing otherwise.
cat > "$AGENT" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.fuji-import</string>
  <key>ProgramArguments</key><array>
    <string>/bin/sh</string><string>-c</string>
    <string>D="$HOME/Library/Application Support/FujiImport"; sleep 3
run() { touch "$D/auto-run"; exec /usr/bin/open -g "$HOME/Applications/Fuji Import.app"; }
for d in /Volumes/*/DCIM/*FUJI /Volumes/*/DCIM/*/*.RAF /Volumes/*/DCIM/*/*.raf; do [ -e "$d" ] &amp;&amp; run; done
grep -q '"card"' "$D/pending.json" 2>/dev/null &amp;&amp; run; exit 0</string>
  </array>
  <key>StartOnMount</key><true/>
  <key>RunAtLoad</key><true/>
  <key>StartInterval</key><integer>300</integer>
</dict></plist>
PLIST
FUJI_IMPORT_QUIET=1 /usr/bin/python3 "$DATA/fuji_import.py" --backup
launchctl bootout "gui/$(id -u)/local.fuji-import" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$AGENT"
echo "Installed: $APP"
