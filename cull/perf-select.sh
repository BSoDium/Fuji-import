#!/bin/bash
# Selection (one click, then large selections) and a scroll fling, on a demo library of a chosen size (generated photos only):
#   PERF_COUNT=6000 cull/perf-select.sh "path/to/Fuji Keep.app"
set -uo pipefail
APP="$1"; COUNT="${PERF_COUNT:-1500}"
BIN="$(find "$APP/Contents/MacOS" -type f | head -n 1)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
[ "${CI:-}" = true ] && defaults write local.fuji-cull welcomeSeen -bool true
wait_for() { for _ in $(seq 1 "$2"); do kill -0 "$1" 2>/dev/null || return; sleep 1; done; kill "$1" 2>/dev/null; wait "$1" 2>/dev/null; }
mkdir -p "$WORK/base"
FUJI_CULL_HOME="$WORK/base" FUJI_CULL_DEMO=1 FUJI_CULL_DEMO_COUNT="$COUNT" FUJI_CULL_SNAPSHOT="$WORK/warmup" FUJI_CULL_SNAPSHOT_QUIT=1 \
    FUJI_CULL_SNAPSHOT_DELAY=$((COUNT / 20 + 40)) "$BIN" >"$WORK/warmup.log" 2>&1 &
wait_for $! $((COUNT / 20 + 120))
echo "library: $COUNT photos"
for b in "FUJI_CULL_SELECT_BENCH=60" "FUJI_CULL_SELECT_BENCH=60 FUJI_CULL_NOGRIDSEL=1" "FUJI_CULL_SCROLL_BENCH=6"; do
    echo "[$b]"
    rm -rf "$WORK/home"; cp -Rp "$WORK/base" "$WORK/home"
    env $b FUJI_CULL_HOME="$WORK/home" FUJI_CULL_DEMO=1 FUJI_CULL_DEMO_COUNT="$COUNT" FUJI_CULL_SNAPSHOT_DELAY=12 FUJI_CULL_SNAPSHOT="$WORK/other" \
        FUJI_CULL_SNAPSHOT_QUIT=1 FUJI_CULL_SNAPSHOT_WIDTH=1360 FUJI_CULL_SNAPSHOT_HEIGHT=900 "$BIN" >"$WORK/other.log" 2>&1 &
    wait_for $! 150
    grep -h "select bench\|bulk bench\|bench:" "$WORK/other.txt" 2>/dev/null || echo "(no report for $b)"
done

# One more run, sampled by the system profiler while many clicks and large selections are made (PROFILE=1).
if [ "${PROFILE:-}" = 1 ]; then
    rm -rf "$WORK/home"; cp -Rp "$WORK/base" "$WORK/home"
    FUJI_CULL_SELECT_BENCH=400 FUJI_CULL_HOME="$WORK/home" FUJI_CULL_DEMO=1 FUJI_CULL_DEMO_COUNT="$COUNT" FUJI_CULL_SNAPSHOT_DELAY=12 FUJI_CULL_SNAPSHOT="$WORK/prof" \
        FUJI_CULL_SNAPSHOT_QUIT=1 FUJI_CULL_SNAPSHOT_WIDTH=1360 FUJI_CULL_SNAPSHOT_HEIGHT=900 "$BIN" >"$WORK/prof.log" 2>&1 &
    pid=$!
    sleep 16
    /usr/bin/sample "$pid" 10 -file "$WORK/sample.txt" >/dev/null 2>&1
    wait_for "$pid" 150
    /usr/bin/python3 "$(dirname "$0")/sample-summary.py" "$WORK/sample.txt"
fi
