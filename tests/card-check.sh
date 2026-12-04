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
    print(f"  Name in messages : {f.card_name(info)}")
    print(f"  Photos           : {info['photos']} ({info['first']} → {info['last']})")
    print(f"  {f.last_photo(info)}   <- compare with the camera's playback")
    print(f"  Card ID          : {info['id']}")
PY
