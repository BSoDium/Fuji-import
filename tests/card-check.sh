#!/bin/bash
# Real-card check: insert a camera card, then run this. Reads only; nothing on the card or in Nextcloud changes.
cd "$(dirname "$0")/.."
/usr/bin/python3 - <<'PY'
import sys; sys.argv = ["x"]; sys.path.insert(0, ".")
import fuji_import as f
cfg = f.load_config()
found = list(f.cards())
if not found:
    sys.exit("No camera card found in /Volumes. Insert one and run this again.")
for card in found:
    info = f.card_info(card, cfg)
    print(f"\nCard in the Mac as \"{card.name}\"")
    print(f"  Description : {f.label(info, {})}: {f.contents(info)}")
    print(f"  Volume ID   : {info['id']}  (changes when the camera formats the card)")
    print(f"  Card serial : {info['hw'] or 'NOT REPORTED: nicknames will reset after each format'}")
    print(f"  On camera   : play back this card; the last photo should show {info['last']} "
          f"and {f.when(info['last_shot'])}")
PY
echo; echo "Opening the status window…"
/usr/bin/python3 fuji_import.py --status
