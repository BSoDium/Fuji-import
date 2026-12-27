#!/bin/bash
# tests/demo-several-cards.sh: Fuji Import's progress window and live activity with three made-up cards in a row, to see
# how several cards look without having several cards: the first copies, the second and third are put in meanwhile and
# wait in line, each card is ejected as soon as it is copied and the next starts while the earlier ones still upload.
#
# Nothing real is touched. It builds a throwaway copy of the app (its own bundle id, local.fuji-import.dev), a throwaway
# data folder, and plays tests/status-demo.py into the real status code; no card, no photo, no Nextcloud folder and no
# notification is involved, and the installed Fuji Import is not started or changed.
#
# What it does on your screen: the progress window opens in front of other windows WITHOUT taking the keyboard or the
# focus (it is ordered in front, not activated), and the live activity shows in the menu bar. It never moves the
# mouse or types. It takes about 40 seconds; ⌘W closes the window early, Esc too.
#   DEMO_DELAY=1 tests/demo-several-cards.sh     slower (seconds per step, default 0.5)
set -eu
cd "$(dirname "$0")/.."
# Under the home folder, not in a temp folder: macOS refuses a live activity for an app that lives in one ("App does not
# exist"), so the pill would never show.
mkdir -p "$HOME/Library/Caches"
WORK="$(mktemp -d "$HOME/Library/Caches/fuji-import-demo.XXXXXX")"
APP="$WORK/Fuji Import.app"
cleanup() {      # only this demo's own app and extension; the installed Fuji Import is never touched
  open -g -n -W "$APP" --args activities end >/dev/null 2>&1 || true
  pkill -f "$APP/" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT
FUJI_NO_PKILL=1 app/dev-bundle.sh "$APP" >/dev/null
DATA="$WORK/data"; mkdir -p "$DATA"; touch "$DATA/auto-run"
echo "Playing three made-up cards (about 40 s). Nothing real is touched."
open -g -n -W "$APP" --env "FUJI_IMPORT_HOME=$DATA" --env "FUJI_IMPORT_SCRIPT=$PWD/tests/status-demo.py" \
  --env DEMO_SEVERAL=1 --env "DEMO_DELAY=${DEMO_DELAY:-0.5}"
echo "Done."
