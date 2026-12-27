#!/bin/bash
# tests/status-film.sh "path/to/Fuji Import.app" OUT.mov SECONDS: films the screen while the app shows a made-up import
# (tests/status-demo.py, with its DEMO_ variables), to look at the progress window's motion frame by frame. For CI's
# macOS runner: it needs a screen nobody is using, and permission to record it. FUJI_IMPORT_SLOW=4 slows the app down
# four times, which gives four times the frames.
set -eu
cd "$(dirname "$0")/.."
APP="$1"; OUT="$2"; SECONDS_="$3"
DATA="$(mktemp -d)"; touch "$DATA/auto-run"      # started as the LaunchAgent does: no settings window
export FUJI_IMPORT_HOME="$DATA"
pass=(--env "FUJI_IMPORT_HOME=$DATA" --env "FUJI_IMPORT_SCRIPT=$PWD/tests/status-demo.py")
for v in FUJI_IMPORT_SLOW FUJI_IMPORT_APPEARANCE $(compgen -v DEMO_ || true); do
  [ -n "${!v+x}" ] && pass+=(--env "$v=${!v}")
done
rm -f "$OUT"
screencapture -v -x -V "$SECONDS_" "$OUT" & film=$!
sleep 1
open -g -n "$APP" "${pass[@]}"
wait "$film" || true
pkill -f "$APP/Contents/MacOS/Fuji Import" || true
rm -rf "$DATA"
ls -la "$OUT"
