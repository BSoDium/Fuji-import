#!/bin/bash
# Failure-scenario tests on a virtual SD card. Does not touch real cards or the real install.
set -uo pipefail
cd "$(dirname "$0")/.."
T="${TMPDIR:-/tmp}/fuji-import-test"; rm -rf "$T"; mkdir -p "$T/home" "$T/vols" "$T/dest"
export FUJI_IMPORT_HOME="$T/home" FUJI_IMPORT_VOLUMES="$T/vols" FUJI_IMPORT_QUIET=1 FUJI_IMPORT_UPLOAD_WAIT=0
swiftc -O upload_status.swift -o "$T/home/upload-status"
echo '{"destination":"'"$T/dest"'","extensions":["jpg","raf"]}' > "$T/home/config.json"
CARD="$T/vols/CARD"; PASS=0; FAIL=0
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
hdiutil create -quiet -size 400m -fs MS-DOS -volname CARD -ov "$T/card.dmg"
mkdir -p "$CARD"; hdiutil attach -quiet -nobrowse -mountpoint "$CARD" "$T/card.dmg"
mkdir -p "$CARD/DCIM/100_FUJI"
for i in $(seq 1 12); do head -c 25000000 /dev/urandom > "$CARD/DCIM/100_FUJI/DSCF$i.RAF"; echo "jpg $i" > "$CARD/DCIM/100_FUJI/DSCF$i.JPG"; done

echo "1. Process killed mid-import (crash / power loss)"
FUJI_IMPORT_TEST_DELAY=0.05 /usr/bin/python3 fuji_import.py >/dev/null 2>&1 & P=$!; wait_files 5; kill -9 $P; wait $P 2>/dev/null
n=$(ls "$T/dest" | wc -l | tr -d ' '); [ "$n" -lt 24 ] && ok "killed after $n of 24 files" || bad "import finished before kill"
run; verify && ok "rerun completed, all copies identical, no partial files" || bad "data mismatch after crash"
[ "$(ls "$T/dest" | wc -l | tr -d ' ')" = 24 ] && ok "no duplicates" || bad "unexpected file count"

echo "2. Card pulled out mid-import"
rm -f "$T/home/imported.txt"; rm -f "$T"/dest/*
FUJI_IMPORT_TEST_DELAY=0.05 /usr/bin/python3 fuji_import.py >> "$T/out.log" 2>&1 & P=$!; wait_files 5
hdiutil detach -force -quiet "$CARD"; wait $P; rc=$?
grep -q "was removed during import" "$T/home/import.log" && ok "removal reported (exit $rc)" || bad "removal not reported"
grep -q "import was incomplete. Reinsert" "$T/home/import.log" && ok "not called safe to format" || bad "incomplete card called safe"
hdiutil attach -quiet -nobrowse -mountpoint "$CARD" "$T/card.dmg"; run
verify && ok "reinsert finished the import, all copies identical" || bad "data mismatch after removal"

echo "3. Same file name, different photo (camera counter reset)"
echo "other photo" > "$T/dest/NEW1.JPG"; echo "new photo" > "$CARD/DCIM/100_FUJI/NEW1.JPG"; run
[ "$(cat "$T/dest/NEW1.JPG")" = "other photo" ] && ls "$T"/dest/NEW1_*.JPG >/dev/null 2>&1 \
  && ok "existing file kept, new one saved alongside" || bad "overwrite or loss"

echo "4. Already imported photo sorted away, card reinserted"
mkdir -p "$T/sorted"; mv "$T/dest/DSCF1.RAF" "$T/sorted/"; run
[ ! -e "$T/dest/DSCF1.RAF" ] && ok "not imported again" || bad "re-imported"

echo "5. Destination missing (cloud drive gone)"
mv "$T/dest" "$T/dest-away"; echo "x" > "$CARD/DCIM/100_FUJI/LATE.JPG"
FUJI_IMPORT_HOME="$T/home" /usr/bin/python3 - <<'PY' >/dev/null 2>&1
import json,os; p=os.environ["FUJI_IMPORT_HOME"]+"/config.json"; c=json.load(open(p))
c["destination"]="/x/Library/CloudStorage/Gone/Elliot"; json.dump(c,open(p,"w"))
PY
run; grep -q "is not available" "$T/home/import.log" && ok "reported, nothing written" || bad "not reported"
grep -q "LATE.JPG" "$T/home/imported.txt" && bad "marked imported without copy" || ok "file not marked imported"

echo "6. Upload confirmation (local folder counts as final)"
mv "$T/dest-away" "$T/dest"; echo '{"destination":"'"$T/dest"'","extensions":["jpg","raf"]}' > "$T/home/config.json"
run; run --check; grep -q "Safe to format" "$T/home/import.log" && ok "safe-to-format reported" || bad "no confirmation"

hdiutil detach -force -quiet "$CARD"
echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" = 0 ]
