#!/usr/bin/python3
"""A stand-in importer for trying Fuji Import's progress window and live activity without a card: it tells the real
status code (fuji_import.notify, status_count, status_left) what a card's import would, with made-up numbers, one
card going from copying to uploading to safe to format. Set FUJI_IMPORT_HOME to a temporary folder (QUIET is set here,
so no notification is sent), and run the app with FUJI_IMPORT_SCRIPT pointing at this file:

    FUJI_IMPORT_HOME=/tmp/fi-demo open -n "Fuji Import.app" --env FUJI_IMPORT_HOME=/tmp/fi-demo \\
        --env FUJI_IMPORT_SCRIPT=$PWD/tests/status-demo.py

Steps: DEMO_DELAY seconds apart (default 0.4); DEMO_END=problem ends in a problem instead of safe,
DEMO_RESUME=1 skips to the end (a later run of the same import),
DEMO_END=uploaded in "fully uploaded", DEMO_END=safe-problem in safe and DEMO_GAP seconds later a problem."""
import json, os, sys, time
from pathlib import Path

if not os.environ.get("FUJI_IMPORT_HOME"):
    sys.exit("Set FUJI_IMPORT_HOME to a temporary folder: this must never write into the real data folder.")
os.environ["FUJI_IMPORT_QUIET"] = "1"
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import fuji_import as f

if "--settings" in sys.argv:
    print(json.dumps({"eject": "copied", "after_import": "button", "status_window": os.environ.get("DEMO_WINDOW", "show")}))
    sys.exit(0)

delay = float(os.environ.get("DEMO_DELAY", 0.4))
f.HOME_DIR.mkdir(parents=True, exist_ok=True)
# The app writes nothing here: AUTO_MARK is the LaunchAgent's, the importer removes it as it starts.
f.AUTO_MARK.unlink(missing_ok=True)
rec = {"id": "demo-card", "capacity": 32e9}
n = 24
time.sleep(1)
if os.environ.get("DEMO_RESUME"):      # a later run of the same import, which only has the last word to say
    time.sleep(1)
else:
    f.status_set(rec, "inserted")
    time.sleep(delay)
    f.notify("📥 Importing from your 32 GB card", f"{n} files, 0.6 GB. Keep the card in until it's done.", "start", rec)
    f.status_count(rec, copied=0, copy_total=n, uploaded=0, upload_total=n)
    for i in range(1, n + 1):
        time.sleep(delay / 2)
        f.status_count(rec, copied=i)
    f.notify("☁️ Don't format your 32 GB card yet", f"{n} files copied to Photos, now uploading to Nextcloud.", "progress", rec)
    for left in range(n - 1, -1, -1):
        time.sleep(delay)
        f.status_left(rec, left)
    time.sleep(delay)
if os.environ.get("DEMO_END") == "problem":
    f.notify("⚠️ Check before formatting your 32 GB card", "2 files were moved, deleted or changed before the upload was "
             "confirmed. Make sure your photos are on Nextcloud.", "problem", rec)
elif os.environ.get("DEMO_END") == "uploaded":    # the card was taken out early: not "safe to format"
    f.notify("✅ Your 32 GB card is fully uploaded", "All 24 files are on Nextcloud. Format it only if you haven't shot on "
             "it since. Not sure? Insert the card to check.", "safe", rec, phase="uploaded")
else:
    f.notify("✅ Your 32 GB card is safe to format", "Ejected, you can take it out. Every file is on Nextcloud. "
             "Last photo: DSCF0024.JPG, 18 Dec 11:40.", "safe", rec)
    if os.environ.get("DEMO_END") == "safe-problem":    # then it turns out not to be: the check mark must go
        time.sleep(float(os.environ.get("DEMO_GAP", 6)))
        f.notify("⚠️ Check before formatting your 32 GB card", "1 file was moved, deleted or changed before the "
                 "upload was confirmed. Make sure your photos are on Nextcloud.", "problem", rec)
