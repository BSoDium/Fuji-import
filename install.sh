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
# Same list as DEFAULT_EXTENSIONS in fuji_import.py: Fujifilm's file types, then other makes' RAW, photo and video.
EXTENSIONS = ["jpg", "jpeg", "raf", "hif", "heif", "heic", "mov", "mp4",
              "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "orf", "ori", "rw2", "pef",
              "srw", "x3f", "3fr", "fff", "iiq", "rwl", "erf", "mrw", "kdc", "dcr", "gpr",
              "tif", "tiff", "insp", "insv", "mts", "m2ts", "avi", "mxf", "crm", "lrv"]
cfg = json.load(open(cfg_path)) if os.path.exists(cfg_path) else {"extensions": [], "eject_when_done": True}
if not dest and "destination" not in cfg:
    pattern = os.path.expanduser("~/Library/CloudStorage/*/FujiImport/")
    found = sorted(glob.glob(pattern + "backup-*.json"), key=os.path.basename, reverse=True)    # newest first
    found += sorted(glob.glob(pattern + "config.json"))                      # backups made by earlier versions
    old = None
    for path in found:
        try:
            data = json.load(open(path))
            old = data["config"] if os.path.basename(path) != "config.json" else data
            break
        except (OSError, ValueError, KeyError):
            continue
    if old is None:
        sys.exit("No previous setup found in your cloud drives. Pass the destination folder: ./install.sh <folder>")
    root = os.path.dirname(os.path.dirname(path))
    cfg.update({k: v for k, v in old.items() if k not in ("destination", "destination_relative", "backup_dir")})
    dest = os.path.join(root, old.get("destination_relative") or old["destination"])
    print(f"Restored settings from {path}")
# An update adds new file types and keeps any you added yourself.
cfg["extensions"] = cfg.get("extensions", []) + [e for e in EXTENSIONS if e not in cfg.get("extensions", [])]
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

# A small native app: the manual button, the holder of card and cloud-folder permissions, and the notifier
# (macOS notifications that update in place and group per card).
BUILD="$(mktemp -d)"
swiftc -O "$SRC/app/main.swift" -o "$BUILD/Fuji Import"
swift "$SRC/app/make_icon.swift" "$BUILD/AppIcon.iconset" && iconutil -c icns "$BUILD/AppIcon.iconset" -o "$BUILD/AppIcon.icns"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD/Fuji Import" "$APP/Contents/MacOS/"; cp "$BUILD/AppIcon.icns" "$APP/Contents/Resources/" 2>/dev/null || true
cat > "$APP/Contents/Info.plist" <<'INFO'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.fuji-import</string>
  <key>CFBundleName</key><string>Fuji Import</string>
  <key>CFBundleDisplayName</key><string>Fuji Import</string>
  <key>CFBundleExecutable</key><string>Fuji Import</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
  <key>NSRemovableVolumesUsageDescription</key><string>Read photos from your camera card.</string>
</dict></plist>
INFO
rm -rf "$BUILD"
codesign --force -s - "$APP" 2>/dev/null
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"

# Runs at login, on every mount (card inserted) and every 5 minutes. It starts the app only when a camera card is
# present (a Fujifilm folder or RAF files, or any camera folder such as DCIM/100CANON: the app then checks that the
# card is FAT or exFAT, as cameras format them) or uploads (photos or the settings backup) are still waiting, so it costs nothing otherwise.
cat > "$AGENT" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.fuji-import</string>
  <key>ProgramArguments</key><array>
    <string>/bin/sh</string><string>-c</string>
    <string>D="$HOME/Library/Application Support/FujiImport"; sleep 3
run() { touch "$D/auto-run"; exec /usr/bin/open -g "$HOME/Applications/Fuji Import.app"; }
for d in /Volumes/*/DCIM/*FUJI /Volumes/*/DCIM/*/*.RAF /Volumes/*/DCIM/*/*.raf \
         /Volumes/*/DCIM/[1-9][0-9][0-9][0-9A-Za-z_][0-9A-Za-z_][0-9A-Za-z_][0-9A-Za-z_][0-9A-Za-z_]; do [ -e "$d" ] &amp;&amp; run; done
grep -q '"card"' "$D/pending.json" 2>/dev/null &amp;&amp; run
[ -e "$D/backup-pending.json" ] &amp;&amp; run; exit 0</string>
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
echo "Notifications: allow Fuji Import in System Settings > Notifications, and turn off 'Summarise notifications' there (apps can't do it themselves)."
