#!/bin/bash
# tests/status-shots.sh "path/to/Fuji Import.app" OUTDIR: Fuji Import's progress window in each state of
# tests/status-fixtures, light and dark, drawn by the app itself (no screen access needed). Fixtures are made-up cards.
set -u
cd "$(dirname "$0")/.."
BIN="$1/Contents/MacOS/Fuji Import"; OUT="$2"; mkdir -p "$OUT"
for f in tests/status-fixtures/*.json; do
  s=$(basename "$f" .json)
  for a in light dark; do
    FUJI_IMPORT_STATUS="$f" FUJI_IMPORT_SNAPSHOT="$OUT/status-$s-$a.png" FUJI_IMPORT_SNAPSHOT_APPEARANCE=$a "$BIN" status-preview &
    pid=$!
    for _ in $(seq 1 20); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done     # macOS has no timeout(1)
    kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
  done
done
ls "$OUT"
