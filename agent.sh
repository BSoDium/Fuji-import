#!/bin/sh
# Run by the LaunchAgent (local.fuji-import) at login, on every mount and every 5 minutes. Starts Fuji Import.app
# only when there is something for it to do, so it costs nothing otherwise:
#   * a camera card: a Fujifilm folder or RAF files, any camera folder such as DCIM/100CANON, or a video-only
#     card's Sony XAVC or AVCHD folder (the importer then
#     checks that the card is FAT or exFAT, as cameras format them);
#   * uploads (photos or the settings backup) still waiting, or files flagged "please check" to look for again;
#   * a FAT or exFAT volume not looked at since it was inserted: maybe a card with no photos on it, which the
#     importer tells about once. Each insertion gets a new disk registry ID; the importer lists those it has seen in
#     no-photos-seen, so a card left in (or a USB stick) does not start it again.
# FUJI_IMPORT_HOME, FUJI_IMPORT_VOLUMES, FUJI_IMPORT_OPEN and FUJI_IMPORT_AGENT_DELAY are for tests/run.sh only.
D="${FUJI_IMPORT_HOME:-$HOME/Library/Application Support/FujiImport}"
V="${FUJI_IMPORT_VOLUMES:-/Volumes}"
sleep "${FUJI_IMPORT_AGENT_DELAY:-3}"
run() { touch "$D/auto-run"; exec ${FUJI_IMPORT_OPEN:-/usr/bin/open} -g "$HOME/Applications/Fuji Import.app"; }
for d in "$V"/*/DCIM/*.[jJ][pP][gG] "$V"/*/DCIM/*.[jJ][pP][eE][gG] "$V"/*/DCIM/*FUJI "$V"/*/DCIM/*/*.RAF "$V"/*/DCIM/*/*.raf \
         "$V"/*/DCIM/[1-9][0-9][0-9][0-9A-Za-z_][0-9A-Za-z_][0-9A-Za-z_][0-9A-Za-z_][0-9A-Za-z_] \
         "$V"/*/PRIVATE/M4ROOT "$V"/*/PRIVATE/AVCHD "$V"/*/AVCHD "$V"/*/MP_ROOT; do
  [ -e "$d" ] && run
done
grep -q '"card"' "$D/pending.json" 2>/dev/null && run
[ -e "$D/backup-pending.json" ] && run
# Files to check ("please check") whose card is out: the importer looks for them again at most every 15 minutes
# (FUJI_IMPORT_RECHECK; it touches checks-looked-at), so a photo that came back, uploaded and identical, clears by
# itself and the card gets its normal message. Nothing flagged: no run.
grep -q '|' "$D/check.json" 2>/dev/null && [ -z "$(find "$D/checks-looked-at" -mmin -15 2>/dev/null)" ] && run
# "disk4 0x10005485b": each whole disk's BSD name and registry ID, as the importer writes them.
ids=$(ioreg -c IOMedia -r -d 1 | awk '/<class IOMedia, id /{ match($0, /id 0x[0-9a-f]+/); id = substr($0, RSTART + 3, RLENGTH - 3) }
  id && /"BSD Name" = / { sub(/.*= "/, ""); sub(/".*/, ""); print $0 " " id; id = "" }')
root=$(cd "$V" 2>/dev/null && pwd -P) || exit 0
for disk in $(mount | awk -v v=" on $root/" 'index($0, v) && / \((msdos|exfat),/ {
                d = $1; sub(/^\/dev\//, "", d); sub(/s[0-9]+$/, "", d); print d }'); do
  t=$(printf '%s\n' "$ids" | grep -m1 "^$disk ") && ! grep -qxF "$t" "$D/no-photos-seen" 2>/dev/null && run
done
exit 0
