#!/usr/bin/python3
"""A stand-in importer for trying Fuji Import's progress window and live activity without a card: it tells the real
status code (fuji_import.notify, status_count, status_left) what a card's import would, with made-up numbers, one
card going from copying to uploading to safe to format. Set FUJI_IMPORT_HOME to a temporary folder (QUIET is set here,
so no notification is sent), and run the app with FUJI_IMPORT_SCRIPT pointing at this file:

    FUJI_IMPORT_HOME=/tmp/fi-demo open -n "Fuji Import.app" --env FUJI_IMPORT_HOME=/tmp/fi-demo \\
        --env FUJI_IMPORT_SCRIPT=$PWD/tests/status-demo.py

Steps: DEMO_DELAY seconds apart (default 0.4); DEMO_END=problem ends in a problem instead of safe,
DEMO_RESUME=1 skips to the end (a later run of the same import),
DEMO_END=uploaded in "fully uploaded", DEMO_END=safe-problem in safe and DEMO_GAP seconds later a problem.
DEMO_SECOND=1: a second card comes in while the first one uploads. DEMO_FILES: how many files (24); DEMO_PAUSE: seconds between the copy, the eject and the upload (1);
DEMO_COPIED_NOTE: the line under the headline from the end of the copy until the card is ejected.
DEMO_SEVERAL=1: three cards in a row, as when one is put in behind another (tests/demo-several-cards.sh runs it): the
first copies, the second and third are put in meanwhile and wait in line, each card is ejected as soon as it is copied
and the next one starts while the earlier ones are still uploading, and every card ends fully uploaded."""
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


def several():
    """Made-up cards through the real status code, one tick at a time. A card copies one file a tick, uploads half a
    file a tick; B is put in while A copies, C while B copies (A is uploading by then)."""
    cards = [  # name, size, files, tick it is put in
        {"rec": {"id": "demo-a", "capacity": 32e9}, "n": 30, "at": 0},
        {"rec": {"id": "demo-b", "capacity": 64e9}, "n": 36, "at": 12},
        {"rec": {"id": "demo-c", "capacity": 128e9}, "n": 20, "at": 45},
    ]
    keep_in = "Keep the card in until it's done."
    time.sleep(1)
    tick, copying, queue = 0, None, []
    for c in cards:
        c.update(copied=0, uploaded=0.0, phase="out")

    def name(c):
        return f.card_name(c["rec"])

    def start(c):
        nonlocal copying
        copying = c
        c["phase"] = "copy"
        f.notify(f"📥 Importing from your {name(c)}", f"{f.files(c['n'])}. {keep_in}", "start", c["rec"], note=keep_in,
                 drive="Nextcloud")
        f.status_count(c["rec"], copied=0, copy_total=c["n"], uploaded=0, upload_total=c["n"])

    while any(c["phase"] != "done" for c in cards):
        for c in cards:
            if c["at"] == tick:                         # put in
                f.status_set(c["rec"], "inserted")
                if copying is None:
                    start(c)
                else:
                    c["phase"] = "line"
                    queue.append(c)
                    f.say_waiting(c["rec"], c["n"], "Nextcloud")
        if copying:
            copying["copied"] += 1
            f.status_count(copying["rec"], copied=copying["copied"])
            if copying["copied"] == copying["n"]:       # copied: out at once, uploading from now on
                c, copying = copying, None
                c["phase"] = "up"
                f.notify(f"☁️ Don't format your {name(c)} yet", f"Ejected, you can take it out. Every file is copied to "
                         f"this Mac and checked. {f.files(c['n'])} still uploading to Nextcloud.", "start", c["rec"],
                         note="Ejected, you can take it out.", drive="Nextcloud")
                if queue:
                    start(queue.pop(0))
        for c in cards:
            if c["phase"] == "up":
                c["uploaded"] += 0.5
                f.status_left(c["rec"], c["n"] - int(c["uploaded"]))
                if int(c["uploaded"]) >= c["n"]:
                    c["phase"] = "done"
                    f.notify(f"✅ Your {name(c)} is fully uploaded", f"All {c['n']} files are on Nextcloud. Format it only "
                             "if you haven't shot on it since. Not sure? Insert the card to check.", "safe", c["rec"],
                             phase="uploaded")
        tick += 1
        time.sleep(delay)


if os.environ.get("DEMO_SEVERAL"):
    several()
    sys.exit(0)
rec = {"id": "demo-card", "capacity": 32e9}
n = int(os.environ.get("DEMO_FILES", 24))
pause = float(os.environ.get("DEMO_PAUSE", 1))
keep_in = "Keep the card in until it's done."
time.sleep(1)
if os.environ.get("DEMO_RESUME"):      # a later run of the same import, which only has the last word to say
    time.sleep(1)
else:
    f.status_set(rec, "inserted")
    time.sleep(delay)
    f.notify("📥 Importing from your 32 GB card", f"{n} files, 0.6 GB. Keep the card in until it's done.", "start", rec, note=keep_in,
             drive="Nextcloud")
    f.status_count(rec, copied=0, copy_total=n, uploaded=0, upload_total=n)
    for i in range(1, n + 1):
        time.sleep(delay / 2)
        f.status_count(rec, copied=i)
    f.notify("☁️ Don't format your 32 GB card yet", f"{n} files copied to Photos, now uploading to Nextcloud.", "progress", rec,
             note=os.environ.get("DEMO_COPIED_NOTE", keep_in), drive="Nextcloud")
    time.sleep(pause)
    f.notify("☁️ Don't format your 32 GB card yet", f"Ejected, you can take it out. Every file is copied to this Mac and "
             f"checked. {n} files still uploading to Nextcloud.", "start", rec, note="Ejected, you can take it out.",
             drive="Nextcloud")
    time.sleep(pause)
    if os.environ.get("DEMO_SECOND"):       # another card is put in, and is still being copied when the first is done
        second = {"id": "demo-second-card", "capacity": 64e9}
        f.status_set(second, "inserted")
        f.notify("📥 Importing from your 64 GB card", f"48 files, 1.2 GB. {keep_in}", "start", second, note=keep_in, drive="Nextcloud")
        f.status_count(second, copied=0, copy_total=48, uploaded=0, upload_total=48)
    for left in range(n - 1, -1, -1):
        time.sleep(delay)
        f.status_left(rec, left)
        if os.environ.get("DEMO_SECOND"):
            f.status_count(second, copied=n - left)
    time.sleep(delay)
if os.environ.get("DEMO_END") == "problem":
    f.notify("⚠️ Check before formatting your 32 GB card", "2 files were moved, deleted or changed before the upload was "
             "confirmed. Make sure your photos are on Nextcloud.", "problem", rec)
elif os.environ.get("DEMO_END") == "uploaded":    # the card was taken out early: not "safe to format"
    f.notify("✅ Your 32 GB card is fully uploaded", f"All {n} files are on Nextcloud. Format it only if you haven't shot on "
             "it since. Not sure? Insert the card to check.", "safe", rec, phase="uploaded")
else:
    f.notify("✅ Your 32 GB card is safe to format", "Ejected, you can take it out. Every file is on Nextcloud. "
             "Last photo: DSCF0024.JPG, 18 Dec 11:40.", "safe", rec)
    if os.environ.get("DEMO_END") == "safe-problem":    # then it turns out not to be: the check mark must go
        time.sleep(float(os.environ.get("DEMO_GAP", 6)))
        f.notify("⚠️ Check before formatting your 32 GB card", "1 file was moved, deleted or changed before the "
                 "upload was confirmed. Make sure your photos are on Nextcloud.", "problem", rec)
