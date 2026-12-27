#!/bin/bash
# Failure-scenario tests on a virtual SD card. Does not touch real cards or the real install.
set -uo pipefail
cd "$(dirname "$0")/.."
T="${TMPDIR:-/tmp}/fuji-import-test"; rm -rf "$T"; mkdir -p "$T/home" "$T/vols" "$T/dest"
export FUJI_IMPORT_HOME="$T/home" FUJI_IMPORT_VOLUMES="$T/vols" FUJI_IMPORT_QUIET=1 FUJI_IMPORT_UPLOAD_WAIT=0
# Eject as if the screen were unlocked, whatever it is while the tests run (a locked Mac defers ejecting).
export FUJI_IMPORT_LOCKED=0 FUJI_IMPORT_EJECT_WAIT=0.2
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
# Slow enough that the import outlasts the forced detach, which takes about 10 s on GitHub's macOS VMs.
FUJI_IMPORT_TEST_DELAY=0.4 /usr/bin/python3 fuji_import.py >> "$T/out.log" 2>&1 & P=$!; wait_files 5
hdiutil detach -force -quiet "$CARD"; wait $P; rc=$?
grep -q "taken out with" "$T/home/import.log" && ok "removal reported (exit $rc)" || bad "removal not reported"
[ "$(state)" = incomplete ] && ok "card state: not fully imported" || bad "incomplete card state is $(state)"
tail -n +$((L+1)) "$T/home/import.log" | grep -q "safe to format" && bad "incomplete card called safe" || ok "never called safe to format"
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
c["destination"]="/x/Library/CloudStorage/Nextcloud-gone/Elliot"; json.dump(c,open(p,"w"))
PY
run; grep -q "Nextcloud is unavailable" "$T/home/import.log" && ok "reported, nothing written" || bad "not reported"
[ "$(state)" = incomplete ] && ok "card with a new photo is no longer safe" || bad "card state is $(state)"
grep -q "LATE.JPG" "$T/home/imported.txt" && bad "marked imported without copy" || ok "file not marked imported"

echo "6. Upload confirmation (local folder counts as final)"
mv "$T/dest-away" "$T/dest"; echo '{"destination":"'"$T/dest"'","extensions":["jpg","raf"]}' > "$T/home/config.json"
run; run --check; grep -q "is safe to format" "$T/home/import.log" && ok "safe-to-format reported" || bad "no confirmation"
grep "is safe to format" "$T/home/import.log" | grep -q "Every file is on .*\. Last photo: .*, " \
  && ok "safe message names the last photo to check in playback" || bad "safe message lacks last photo"
[ "$(state)" = safe ] && ok "card state: safe" || bad "card state is $(state)"

echo "7. Second card with the same volume name and blank volume ID"
CARD2="$T/vols/CARD2"; mkcard "$T/card2.dmg" 50m "$CARD2"
mkdir -p "$CARD2/DCIM/101_FUJI"; echo b1 > "$CARD2/DCIM/101_FUJI/DSCF0500.JPG"; echo b2 > "$CARD2/DCIM/101_FUJI/DSCF0501.JPG"
run; [ "$(state)" = "safe safe" ] && ok "tracked as two separate cards" || bad "card states: $(state)"
[ "$(cardstate 101-0500)" = safe ] && [ "$(cardstate 100-0001)" = safe ] && ok "both identified by their photos" || bad "cards mixed up"
grep -q "Last photo: 101-0501" "$T/home/import.log" && ok "card B's message names its own last photo" || bad "card B message wrong"
echo b3 > "$CARD2/DCIM/101_FUJI/DSCF0502.JPG"; cp "$T/home/config.json" "$T/config.ok"
/usr/bin/python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); c["destination"]="/x/Library/CloudStorage/Nextcloud-gone/Elliot"; json.dump(c,open(sys.argv[1],"w"))' "$T/home/config.json"; run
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
[ "$(cat "$T/ej")" = "None" ] && [ -d "$CARD/DCIM" ] && ok "another card at the same place is not ejected" || bad "wrong card ejected"
hdiutil detach -force -quiet "$CARD"; hdiutil attach -quiet -nobrowse -mountpoint "$CARD" "$T/card.dmg" 2>/dev/null
echo "one more" > "$CARD/DCIM/100_FUJI/DSCF0013.JPG"; run
[ ! -d "$CARD/DCIM" ] && grep -q "safe to format. Ejected, you can take it out. Every file is on " "$T/home/import.log" \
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
tail -n +$((L+1)) "$T/home/import.log" | grep -q "PROBLEM.*couldn't upload" && bad "alarm for a short outage" || ok "no alarm during the grace period"
since() { tail -n +$((L+1)) "$T/home/import.log"; }
[ ! -d "$CARD/DCIM" ] && since | grep -q "Ejected, you can take it out" && ! since | grep -q "safe to format" \
  && ok "card ejected once copied, not called safe while the upload fails" || bad "copied card not ejected, or called safe"
FUJI_IMPORT_ERROR_GRACE=0 run --check
grep -q "PROBLEM.*couldn't upload 1 file (offline)" "$T/home/import.log" && ok "lasting error alerted" || bad "lasting error not alerted"
mv "$T/upload-status.real" "$T/home/upload-status"; run --check
since | grep -q "Your .* is fully uploaded. .*only if you haven't shot on it since" \
  && ok "once uploaded, the removed card is described by what was imported from it" || bad "no upload confirmation after recovery"

echo "11. Settings backup: dated files, never rewritten"
B="$T/backup"
echo '{"destination":"'"$T/dest"'","extensions":["jpg","raf"],"backup_dir":"'"$B"'"}' > "$T/home/config.json"
count() { ls "$B"/backup-*.json | wc -l | tr -d ' '; }
newest() { ls "$B"/backup-*.json | tail -1; }
run --backup; first=$(newest); sum=$(shasum < "$first"); run --backup
[ "$(count)" = 1 ] && ok "unchanged settings: no new file" || bad "$(count) backups"
grep -qi "does not contain your photos" "$B/README.md" && ok "folder explains itself" || bad "no README"
chflags uchg "$first" "$B/README.md"; echo "later.jpg|1|1" >> "$T/home/imported.txt"; run --backup
[ "$(count)" = 2 ] && [ "$(shasum < "$first")" = "$sum" ] && grep -q "later.jpg" "$(newest)" \
  && ok "change saved as a new file although the old ones are locked" || bad "new backup not written"
chflags nouchg "$first" "$B/README.md"
echo '{"half' > "$B/backup-99990101-000000-000.json"
cp "$T/home/imported.txt" "$T/ledger"; rm "$T/home/imported.txt"
/usr/bin/python3 -c 'import sys; sys.path.insert(0,"."); import fuji_import as f; sys.exit("later.jpg|1|1" not in f.read_ledger(f.load_config()))' \
  && ok "history read back from the newest readable backup" || bad "history not restored"
cp "$T/ledger" "$T/home/imported.txt"

echo "12. Restore on a new Mac picks the newest readable backup"
H="$T/newmac"; R="$H/Library/CloudStorage/Cloud"; mkdir -p "$R/FujiImport" "$R/Old" "$R/New" "$H/data"
echo '{"config":{"destination":"/a","destination_relative":"Old","extensions":["jpg"]},"imported":[]}' > "$R/FujiImport/backup-20260101-000000-000.json"
echo '{"config":{"destination":"/b","destination_relative":"New","extensions":["jpg"]},"imported":[]}' > "$R/FujiImport/backup-20260201-000000-000.json"
echo '{"half' > "$R/FujiImport/backup-20260301-000000-000.json"
sed -n "/<<'PY'/,/^PY$/p" install.sh | sed '1d;$d' | HOME="$H" /usr/bin/python3 - "$H/data" "" >> "$T/out.log" 2>&1
grep -q "CloudStorage/Cloud/New\"" "$H/data/config.json" && ok "restored" || bad "wrong or no backup restored"

echo "13. Settings backup that can't be written or uploaded is reported"
warned() { grep -c "$1" "$T/home/import.log"; }
chflags uchg "$B"; echo "x.jpg|1|1" >> "$T/home/imported.txt"; run --backup; run --backup
[ "$(warned 'Settings not backed up')" = 1 ] && ok "one warning for repeated write failures" || bad "wrong number of warnings"
chflags nouchg "$B"; run --backup
mv "$T/home/upload-status" "$T/upload-status.real"
printf '#!/bin/sh\nwhile IFS= read -r p; do printf "uploading\\t%%s\\n" "$p"; done\n' > "$T/home/upload-status"; chmod +x "$T/home/upload-status"
run --check; [ "$(warned "hasn't reached")" = 0 ] && ok "no warning during the first day" || bad "warned too early"
FUJI_IMPORT_BACKUP_GRACE=0 run --check; FUJI_IMPORT_BACKUP_GRACE=0 run --check
[ "$(warned "hasn't reached")" = 1 ] && ok "stuck backup reported once" || bad "stuck backup warnings: $(warned "hasn't reached")"
mv "$T/upload-status.real" "$T/home/upload-status"; run --check
[ ! -e "$T/home/backup-pending.json" ] && ok "followed until uploaded" || bad "still pending"

echo "14. Culled photos stay deleted when file times on the card shift"
echo '{"destination":"'"$T/dest"'","extensions":["jpg","raf"]}' > "$T/home/config.json"
hdiutil attach -quiet -nobrowse -mountpoint "$CARD" "$T/card.dmg" 2>/dev/null
P="$CARD/DCIM/100_FUJI/DSCF0002.JPG"; shift_time() { /usr/bin/python3 -c 'import os,sys; s=os.stat(sys.argv[1]); os.utime(sys.argv[1],(s.st_atime,s.st_mtime+3600))' "$1"; }
sed -i '' '/^sha|/d' "$T/home/imported.txt"; run      # history from an earlier version: checksums get filled in
grep -q "^sha|DSCF0002.JPG|" "$T/home/imported.txt" && ok "checksums added to older history" || bad "no checksum recorded"
rm -f "$T"/dest/DSCF0002*; shift_time "$P"; run
[ ! -e "$T/dest/DSCF0002.JPG" ] && ok "not imported again after an hour's shift" || bad "deleted photo came back"
[ "$(cardstate 100-0001)" = safe ] && ok "card still safe" || bad "card state $(cardstate 100-0001)"
L=$(wc -l < "$T/home/import.log"); run --manual
tail -n +$((L+1)) "$T/home/import.log" | grep -q "Every file was already on " && ok "old card: says backed up earlier" || bad "wrong wording"
hdiutil attach -quiet -nobrowse -mountpoint "$CARD" "$T/card.dmg" 2>/dev/null
printf 'jpg 9999\n' > "$P"; shift_time "$P"; run     # same name and size, other content
grep -qx "jpg 9999" "$T/dest/DSCF0002.JPG" 2>/dev/null && ok "different photo with the same name and size is imported" || bad "new photo skipped"

hdiutil detach -force -quiet "$CARD" 2>/dev/null

echo "15. Other makes: a camera folder on a FAT card is imported, the same folder on a Mac disk is not"
OTHER="$T/vols/EOS_DIGITAL"; mkcard "$T/other.dmg" 50m "$OTHER"
mkdir -p "$OTHER/DCIM/100CANON"; echo canon > "$OTHER/DCIM/100CANON/IMG_0001.JPG"
MAC="$T/vols/Archive"; hdiutil create -quiet -size 20m -fs HFS+ -volname Archive -ov "$T/mac.dmg"
mkdir -p "$MAC"; hdiutil attach -quiet -nobrowse -mountpoint "$MAC" "$T/mac.dmg"; mkdir -p "$MAC/DCIM/100CANON"; echo old > "$MAC/DCIM/100CANON/IMG_0002.JPG"
run; grep -qx canon "$T/dest/IMG_0001.JPG" 2>/dev/null && ok "FAT card with DCIM/100CANON imported" || bad "other make's card not imported"
[ ! -e "$T/dest/IMG_0002.JPG" ] && ok "Mac disk with the same folders ignored" || bad "Mac disk imported as a card"
hdiutil detach -force -quiet "$OTHER"; hdiutil detach -force -quiet "$MAC"
SONY="$T/vols/Untitled"; mkcard "$T/sony.dmg" 50m "$SONY"     # a Sony used only for video: no DCIM
mkdir -p "$SONY/PRIVATE/M4ROOT/CLIP" "$SONY/PRIVATE/M4ROOT/THMBNL"; echo sony > "$SONY/PRIVATE/M4ROOT/CLIP/C0001.MP4"
echo meta > "$SONY/PRIVATE/M4ROOT/CLIP/C0001M01.XML"; echo thumb > "$SONY/PRIVATE/M4ROOT/THMBNL/C0001T01.JPG"
/usr/bin/python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["extensions"]+=["mp4"]; json.dump(c,open(p,"w"))' "$T/home/config.json"
run; grep -qx sony "$T/dest/C0001.MP4" 2>/dev/null && ok "FAT card with only Sony XAVC video imported" || bad "Sony video card not imported"
[ ! -e "$T/dest/C0001T01.JPG" ] && ok "Sony clip thumbnail left out" || bad "clip thumbnail imported"
hdiutil detach -force -quiet "$SONY"

echo "16. A file Nextcloud swaps for its own copy before the upload is confirmed"
S="$T/swap"; mkdir -p "$S/home" "$S/dest"; SW="$T/vols/SWAP"; mkcard "$T/swap.dmg" 50m "$SW"
mkdir -p "$SW/DCIM/100_FUJI"; for i in 1 2 3; do head -c 200000 /dev/urandom > "$SW/DCIM/100_FUJI/DSCF000$i.JPG"; done
echo '{"destination":"'"$S/dest"'","extensions":["jpg","raf"]}' > "$S/home/config.json"
printf '#!/bin/sh\nwhile IFS= read -r p; do printf "uploading\\t%%s\\n" "$p"; done\n' > "$S/uploading"; chmod +x "$S/uploading"
srun() { FUJI_IMPORT_HOME="$S/home" /usr/bin/python3 fuji_import.py "$@" >> "$T/out.log" 2>&1; }
sstate() { /usr/bin/python3 -c 'import json,sys; print(" ".join(sorted(r["state"] for r in json.load(open(sys.argv[1]))["cards"].values())))' "$S/home/cards.json"; }
real() { cp "$T/home/upload-status" "$S/home/upload-status"; }
cp "$S/uploading" "$S/home/upload-status"; srun; real
mv "$S/dest/DSCF0002.JPG" "$S/swapped"; srun --check
[ "$(sstate)" = uploading ] && ! grep -q PROBLEM "$S/home/import.log" && ok "gone for a moment: still waiting, no warning" || bad "state $(sstate) or warned"
cp "$S/swapped" "$S/dest/DSCF0002.JPG"; srun --check
[ "$(sstate)" = safe ] && ! grep -q "Check before formatting" "$S/home/import.log" && ok "identical copy back: safe, no warning" || bad "state $(sstate)"
head -c 200000 /dev/urandom > "$SW/DCIM/100_FUJI/DSCF0004.JPG"; head -c 200000 /dev/urandom > "$SW/DCIM/100_FUJI/DSCF0005.JPG"
cp "$S/uploading" "$S/home/upload-status"; srun; real; L=$(wc -l < "$S/home/import.log")
head -c 200000 /dev/urandom > "$S/dest/DSCF0004.JPG"; rm "$S/dest/DSCF0005.JPG"; srun --check
[ "$(sstate)" = uploading ] && ok "changed and deleted: still waiting during the grace period, not safe" || bad "state $(sstate)"
FUJI_IMPORT_CHECK_GRACE=0 srun --check; FUJI_IMPORT_CHECK_GRACE=0 srun --check
[ "$(sstate)" = check ] && [ "$(tail -n +$((L+1)) "$S/home/import.log" | grep -c "PROBLEM.*Check before formatting")" = 1 ] \
  && ok "after the grace period: one \"please check\"" || bad "state $(sstate)"
tail -n +$((L+1)) "$S/home/import.log" | grep -q "safe to format" && bad "called safe with a changed file" || ok "never called safe"
hdiutil detach -force -quiet "$SW"

echo "17. A flagged card that is out: the LaunchAgent has Fuji Import look again, and it clears once the photos are back"
sagent() { FUJI_IMPORT_HOME="$S/home" FUJI_IMPORT_OPEN=echo FUJI_IMPORT_AGENT_DELAY=0 /bin/sh agent.sh; }
touch -t 200001010000 "$S/home/checks-looked-at"; L=$(wc -l < "$S/home/import.log")
[ -n "$(sagent)" ] && ok "LaunchAgent starts Fuji Import for the flagged files" || bad "LaunchAgent ignores files to check"
srun; [ -z "$(sagent)" ] && ok "then waits 15 minutes before looking again" || bad "LaunchAgent would start it again at once"
[ "$(sstate)" = check ] && ok "still \"please check\" while the photos are missing" || bad "state $(sstate)"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$SW" "$T/swap.dmg" 2>/dev/null
cp "$SW/DCIM/100_FUJI/DSCF0004.JPG" "$S/dest/DSCF0004.JPG.tmp"; cp "$SW/DCIM/100_FUJI/DSCF0005.JPG" "$S/dest/"
hdiutil detach -force -quiet "$SW"; head -c 200000 /dev/urandom > "$S/dest/DSCF0004.JPG"   # one is back, one still wrong
touch -t 200001010000 "$S/home/checks-looked-at"; srun
[ "$(sstate)" = check ] && ok "one photo still different: still \"please check\"" || bad "state $(sstate) with a changed photo"
mv "$S/dest/DSCF0004.JPG.tmp" "$S/dest/DSCF0004.JPG"; touch -t 200001010000 "$S/home/checks-looked-at"
[ -n "$(sagent)" ] && srun && [ "$(sstate)" = safe ] && ok "both back and uploaded: safe" || bad "state $(sstate)"
srun; touch -t 200001010000 "$S/home/checks-looked-at"; srun
[ "$(tail -n +$((L+1)) "$S/home/import.log" | grep -c "is fully uploaded")" = 1 ] && ok "its normal message, once" \
  || bad "told $(tail -n +$((L+1)) "$S/home/import.log" | grep -c "is fully uploaded") times"
[ -z "$(sagent)" ] && ok "nothing flagged: LaunchAgent leaves it alone" || bad "LaunchAgent still starts it"

echo "18. A card with no photos is told about once per insertion, and the LaunchAgent starts Fuji Import for it"
export FUJI_IMPORT_CARD_BUSES="Disk Image"     # virtual cards count as cards in a reader
BLANK="$T/vols/NO NAME"; mkcard "$T/blank.dmg" 50m "$BLANK"; mkdir -p "$BLANK/ACTIVITY"; echo POW-ON > "$BLANK/ACTIVITY/0001.LOG"
agent() { FUJI_IMPORT_OPEN=echo FUJI_IMPORT_AGENT_DELAY=0 /bin/sh agent.sh; }
told() { grep -c "No photos on your" "$T/home/import.log"; }
L=$(wc -l < "$T/home/import.log")
[ -n "$(agent)" ] && ok "LaunchAgent starts Fuji Import for the new card" || bad "LaunchAgent ignores a card without DCIM"
run; [ "$(told)" = 1 ] && grep -q "Nothing to import from NO NAME" "$T/home/import.log" && ok "told: no photos" || bad "not told ($(told))"
[ -z "$(agent)" ] && ok "LaunchAgent leaves it alone once told" || bad "LaunchAgent would start Fuji Import again"
run; run; [ "$(told)" = 1 ] && ok "not told again while it stays in" || bad "told $(told) times"
mkdir "$BLANK/DCIM"; hdiutil detach -force -quiet "$BLANK"; hdiutil attach -quiet -nobrowse -mountpoint "$BLANK" "$T/blank.dmg" 2>/dev/null
[ -n "$(agent)" ] && ok "put back: LaunchAgent starts Fuji Import again" || bad "reinsertion not noticed by the LaunchAgent"
run; [ "$(told)" = 2 ] && ok "put back with an empty DCIM: told again" || bad "told $(told) times"
[ -d "$BLANK/ACTIVITY" ] && ! tail -n +$((L+1)) "$T/home/import.log" | grep -q "safe to format" \
  && ok "left in, not called safe to format" || bad "blank card ejected or called safe"
tail -n +$((L+1)) "$T/home/import.log" | grep "No photos on your" | tail -1 | grep -q "\[eject\]" \
  && ok "the notice has an Eject Card button" || bad "no Eject Card button on the notice"
tok=$(/usr/bin/python3 -c 'import sys; sys.path.insert(0, "."); import fuji_import as f, pathlib; print(f.volume_token(pathlib.Path(sys.argv[1]))[0])' "$BLANK")
run --eject "no-photos-$tok"; [ ! -d "$BLANK/ACTIVITY" ] && grep -q "card is ejected" "$T/home/import.log" \
  && ok "Eject Card ejected the card with no photos" || bad "card with no photos not ejected"
hdiutil detach -force -quiet "$BLANK" 2>/dev/null; unset FUJI_IMPORT_CARD_BUSES

echo "19. Eject left to the person: an Eject Card button on the notification ejects the card"
run --set eject=never; run --set after_import=button
hdiutil attach -quiet -nobrowse -mountpoint "$CARD" "$T/card.dmg" 2>/dev/null
echo "button photo" > "$CARD/DCIM/100_FUJI/DSCF0015.JPG"; L=$(wc -l < "$T/home/import.log"); run
since() { tail -n +$((L+1)) "$T/home/import.log"; }
[ -d "$CARD/DCIM" ] && since | grep -q "\[review, eject\]" && ok "card kept in, notification has Review Photos and Eject Card" \
  || bad "card ejected, or buttons missing"
id=$(/usr/bin/python3 -c 'import json,sys; c=json.load(open(sys.argv[1]))["cards"]; print(next(k for k, r in c.items() if r["first"] == "100-0001"))' "$T/home/cards.json")
run --eject "$id"; [ ! -d "$CARD/DCIM" ] && since | grep -qE "card ejected|Ejected\." && ok "Eject Card ejected it" || bad "not ejected by the button"
run --set eject=copied

echo "20. After import: Nextcloud edits, deletions, clock shifts, checksums, other makes (tests/test_importer.py)"
# Without the FUJI_IMPORT_* settings above: sh keeps (and exports) a variable set for one call of a function, such
# as FUJI_IMPORT_BACKUP_GRACE=0 run --check, and the unit tests expect the defaults.
if env $(env | sed -n 's/^\(FUJI_IMPORT_[A-Z_]*\)=.*/-u \1/p') /usr/bin/python3 tests/test_importer.py \
     > "$T/unit.log" 2>&1; then
  ok "$(grep -o 'Ran [0-9]* tests' "$T/unit.log" | sed 's/Ran //') passed"
else
  bad "see below"; grep -E "^(FAIL|ERROR):" "$T/unit.log"
fi

echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" = 0 ]
