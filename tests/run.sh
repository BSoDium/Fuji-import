#!/bin/bash
# Failure-scenario tests on a virtual SD card. Does not touch real cards or the real install.
set -uo pipefail
cd "$(dirname "$0")/.."
T="${TMPDIR:-/tmp}/fuji-import-test"; rm -rf "$T"; mkdir -p "$T/home" "$T/vols" "$T/dest"
export FUJI_IMPORT_HOME="$T/home" FUJI_IMPORT_VOLUMES="$T/vols" FUJI_IMPORT_QUIET=1 FUJI_IMPORT_UPLOAD_WAIT=0
swiftc -O upload_status.swift -o "$T/home/upload-status"
echo '{"destination":"'"$T/dest"'","extensions":["jpg","raf"]}' > "$T/home/config.json"
CARD="$T/vols/CARD"; PASS=0; FAIL=0
cleanup() { for m in "$T"/vols/*; do hdiutil detach -force -quiet "$m" 2>/dev/null; done; rm -rf "$T"; }
trap cleanup EXIT
ok()  { echo "  ok   $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $1"; FAIL=$((FAIL+1)); }
run() { /usr/bin/python3 fuji_import.py "$@" >> "$T/out.log" 2>&1; }
verify() {  # every card file has an identical copy in dest; nothing partial anywhere
  local missing=0; shasum -a 256 "$T"/dest/* | cut -d' ' -f1 > "$T/desthashes"
  for f in "$CARD"/DCIM/100_FUJI/*; do
    h=$(shasum -a 256 < "$f" | cut -d' ' -f1)
    grep -qx "$h" "$T/desthashes" || missing=$((missing+1))
  done
  [ "$missing" = 0 ] && [ -z "$(ls -A "$T/home/staging")" ]
}
wait_files() { while [ "$(ls "$T/dest" | wc -l)" -lt "$1" ]; do perl -e 'select(undef,undef,undef,0.05)'; done; }
# Virtual card formatted like a Fujifilm camera does it: FAT with a zero volume serial (macOS VolumeUUID 0000…).
mkcard() {  # mkcard <dmg> <size> <mountpoint>
  hdiutil create -quiet -size "$2" -fs MS-DOS -layout MBRSPUD -volname CARD -ov "$1"
  local dev; dev=$(hdiutil attach -nomount "$1" 2>/dev/null | awk 'NR==1{print $1}')
  newfs_msdos -I 0 -v CARD "${dev/disk/rdisk}s1" >/dev/null
  hdiutil detach -quiet "$dev"; mkdir -p "$3"; hdiutil attach -quiet -nobrowse -mountpoint "$3" "$1" 2>/dev/null
}
mkcard "$T/card.dmg" 400m "$CARD"
diskutil info "$CARD" | grep -q "Volume UUID: *00000000-0000-0000-0000-000000000000" && echo "  (virtual card has a blank volume ID, like a camera-formatted card)"
mkdir -p "$CARD/DCIM/100_FUJI"
for i in $(seq 1 12 | xargs printf "%04d "); do head -c 25000000 /dev/urandom > "$CARD/DCIM/100_FUJI/DSCF$i.RAF"; echo "jpg $i" > "$CARD/DCIM/100_FUJI/DSCF$i.JPG"; done
state() { /usr/bin/python3 -c 'import json,sys; c=json.load(open(sys.argv[1]))["cards"]; print(" ".join(sorted(r["state"] for r in c.values())))' "$T/home/cards.json"; }
cardstate() { /usr/bin/python3 -c 'import json,sys; c=json.load(open(sys.argv[1]))["cards"]; print(" ".join(r["state"] for r in c.values() if r["first"] == sys.argv[2]))' "$T/home/cards.json" "$1"; }

echo "1. Process killed mid-import (crash / power loss)"
FUJI_IMPORT_TEST_DELAY=0.05 /usr/bin/python3 fuji_import.py >/dev/null 2>&1 & P=$!; wait_files 5; kill -9 $P; wait $P 2>/dev/null
n=$(ls "$T/dest" | wc -l | tr -d ' '); [ "$n" -lt 24 ] && ok "killed after $n of 24 files" || bad "import finished before kill"
run; verify && ok "rerun completed, all copies identical, no partial files" || bad "data mismatch after crash"
[ "$(ls "$T/dest" | wc -l | tr -d ' ')" = 24 ] && ok "no duplicates" || bad "unexpected file count"

echo "2. Card pulled out mid-import"
L=$(wc -l < "$T/home/import.log")
rm -f "$T/home/imported.txt"; rm -f "$T"/dest/*
FUJI_IMPORT_TEST_DELAY=0.05 /usr/bin/python3 fuji_import.py >> "$T/out.log" 2>&1 & P=$!; wait_files 5
hdiutil detach -force -quiet "$CARD"; wait $P; rc=$?
grep -q "removed during import" "$T/home/import.log" && ok "removal reported (exit $rc)" || bad "removal not reported"
[ "$(state)" = incomplete ] && ok "card state: not fully imported" || bad "incomplete card state is $(state)"
tail -n +$((L+1)) "$T/home/import.log" | grep -q "is safe to format" && bad "incomplete card called safe" || ok "never called safe to format"
hdiutil attach -quiet -nobrowse -mountpoint "$CARD" "$T/card.dmg" 2>/dev/null; run
verify && ok "reinsert finished the import, all copies identical" || bad "data mismatch after removal"

echo "3. Same file name, different photo (camera counter reset)"
echo "other photo" > "$T/dest/NEW1.JPG"; echo "new photo" > "$CARD/DCIM/100_FUJI/NEW1.JPG"; run
[ "$(cat "$T/dest/NEW1.JPG")" = "other photo" ] && ls "$T"/dest/NEW1_*.JPG >/dev/null 2>&1 \
  && ok "existing file kept, new one saved alongside" || bad "overwrite or loss"

echo "4. Already imported photo sorted away, card reinserted"
mkdir -p "$T/sorted"; mv "$T/dest/DSCF0001.RAF" "$T/sorted/"; run
[ ! -e "$T/dest/DSCF0001.RAF" ] && ok "not imported again" || bad "re-imported"

echo "5. Destination missing (cloud drive gone)"
mv "$T/dest" "$T/dest-away"; echo "x" > "$CARD/DCIM/100_FUJI/LATE.JPG"
FUJI_IMPORT_HOME="$T/home" /usr/bin/python3 - <<'PY' >/dev/null 2>&1
import json,os; p=os.environ["FUJI_IMPORT_HOME"]+"/config.json"; c=json.load(open(p))
c["destination"]="/x/Library/CloudStorage/Gone/Elliot"; json.dump(c,open(p,"w"))
PY
run; grep -q "Nextcloud is unavailable" "$T/home/import.log" && ok "reported, nothing written" || bad "not reported"
[ "$(state)" = incomplete ] && ok "card with a new photo is no longer safe" || bad "card state is $(state)"
grep -q "LATE.JPG" "$T/home/imported.txt" && bad "marked imported without copy" || ok "file not marked imported"

echo "6. Upload confirmation (local folder counts as final)"
mv "$T/dest-away" "$T/dest"; echo '{"destination":"'"$T/dest"'","extensions":["jpg","raf"]}' > "$T/home/config.json"
run; run --check; grep -q "is safe to format" "$T/home/import.log" && ok "safe-to-format reported" || bad "no confirmation"
grep "is safe to format" "$T/home/import.log" | grep -q "All your files have been backed up to Nextcloud. Last photo: .*, " \
  && ok "safe message names the last photo to check in playback" || bad "safe message lacks last photo"
[ "$(state)" = safe ] && ok "card state: safe" || bad "card state is $(state)"

echo "7. Second card with the same volume name and blank volume ID"
CARD2="$T/vols/CARD2"; mkcard "$T/card2.dmg" 50m "$CARD2"
mkdir -p "$CARD2/DCIM/101_FUJI"; echo b1 > "$CARD2/DCIM/101_FUJI/DSCF0500.JPG"; echo b2 > "$CARD2/DCIM/101_FUJI/DSCF0501.JPG"
run; [ "$(state)" = "safe safe" ] && ok "tracked as two separate cards" || bad "card states: $(state)"
[ "$(cardstate 101-0500)" = safe ] && [ "$(cardstate 100-0001)" = safe ] && ok "both identified by their photos" || bad "cards mixed up"
grep -q "Last photo: 101-0501" "$T/home/import.log" && ok "card B's message names its own last photo" || bad "card B message wrong"
echo b3 > "$CARD2/DCIM/101_FUJI/DSCF0502.JPG"; cp "$T/home/config.json" "$T/config.ok"
/usr/bin/python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); c["destination"]="/x/Library/CloudStorage/Gone/Elliot"; json.dump(c,open(sys.argv[1],"w"))' "$T/home/config.json"; run
[ "$(cardstate 101-0500)" = incomplete ] && ok "new photo on card B makes only B unsafe" || bad "card B state wrong"
[ "$(state)" = "incomplete safe" ] && ok "card A still safe" || bad "card states: $(state)"
cp "$T/config.ok" "$T/home/config.json"; run
[ "$(cardstate 101-0500)" = safe ] && ok "B safe again once its new photo is uploaded" || bad "B not safe after import"
hdiutil detach -force -quiet "$CARD2"

echo "8. Eject once safe to format"
/usr/bin/python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); c["eject_when_done"]=True; json.dump(c,open(sys.argv[1],"w"))' "$T/home/config.json"
# Card B sits where card A was mounted: A's eject must not eject B.
hdiutil detach -force -quiet "$CARD"; hdiutil attach -quiet -nobrowse -mountpoint "$CARD" "$T/card2.dmg" 2>/dev/null
/usr/bin/python3 -c 'import sys; sys.argv=["x"]; sys.path.insert(0,"."); import fuji_import as f
a = next(r for r in f.read_cards().values() if r["first"] == "100-0001"); print(repr(f.eject(a, f.load_config())))' > "$T/ej"
[ "$(cat "$T/ej")" = "''" ] && [ -d "$CARD/DCIM" ] && ok "another card at the same place is not ejected" || bad "wrong card ejected"
hdiutil detach -force -quiet "$CARD"; hdiutil attach -quiet -nobrowse -mountpoint "$CARD" "$T/card.dmg" 2>/dev/null
echo "one more" > "$CARD/DCIM/100_FUJI/DSCF0013.JPG"; run
[ ! -d "$CARD/DCIM" ] && grep -q "safe to format. All your files have been backed up to Nextcloud. The card has been ejected." "$T/home/import.log" \
  && ok "card ejected after its upload was confirmed" || bad "card not ejected"


echo "9. Card reinserted right after being ejected"
hdiutil attach -quiet -nobrowse -mountpoint "$CARD" "$T/card.dmg" 2>/dev/null; L=$(wc -l < "$T/home/import.log"); run
tail -n +$((L+1)) "$T/home/import.log" | grep -q "is safe to format" && [ ! -d "$CARD/DCIM" ] \
  && ok "reinsertion noticed at once: safe to format, ejected again" || bad "reinsertion not noticed"

echo "10. Upload errors: short outages don't alarm, lasting ones do"
hdiutil attach -quiet -nobrowse -mountpoint "$CARD" "$T/card.dmg" 2>/dev/null
mv "$T/home/upload-status" "$T/upload-status.real"
printf '#!/bin/sh\nwhile IFS= read -r p; do printf "error:offline\\t%%s\\n" "$p"; done\n' > "$T/home/upload-status"; chmod +x "$T/home/upload-status"
echo "offline photo" > "$CARD/DCIM/100_FUJI/DSCF0014.JPG"; L=$(wc -l < "$T/home/import.log"); run; run --check
tail -n +$((L+1)) "$T/home/import.log" | grep -q "PROBLEM.*could not upload" && bad "alarm for a short outage" || ok "no alarm during the grace period"
[ -d "$CARD/DCIM" ] && ok "card kept in while upload fails" || bad "card ejected before upload"
FUJI_IMPORT_ERROR_GRACE=0 run --check
grep -q "PROBLEM.*could not upload 1 file (offline)" "$T/home/import.log" && ok "lasting error alerted" || bad "lasting error not alerted"
mv "$T/upload-status.real" "$T/home/upload-status"; run --check
[ ! -d "$CARD/DCIM" ] && ok "safe and ejected once the upload went through" || bad "not ejected after recovery"

echo "11. Settings backup locked: warned once, again only after it has worked in between"
echo '{"destination":"'"$T/dest"'","extensions":["jpg","raf"],"backup_dir":"'"$T/backup"'"}' > "$T/home/config.json"
warned() { grep -c "settings could not be backed up" "$T/home/import.log"; }
run --backup; chflags uchg "$T/backup/config.json"; run --backup; run --backup
[ "$(warned)" = 1 ] && ok "one warning for repeated failures" || bad "warned $(warned) times"
chflags nouchg "$T/backup/config.json"; run --backup; chflags uchg "$T/backup/config.json"; run --backup
[ "$(warned)" = 2 ] && ok "warns again after a recovery" || bad "warned $(warned) times after recovery"
chflags nouchg "$T/backup/config.json"

hdiutil detach -force -quiet "$CARD" 2>/dev/null
echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" = 0 ]
