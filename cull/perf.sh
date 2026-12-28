#!/bin/bash
# Timings of Fuji Keep on its demo library (generated photos; nothing real is read or moved), for CI or a Mac:
#   cull/perf.sh "path/to/Fuji Keep.app" [runs]
# Prints one line per run: the window resized back and forth across a grid that has been scrolled through whole.
set -uo pipefail
APP="$1"; RUNS="${2:-3}"
BIN="$(find "$APP/Contents/MacOS" -type f | head -n 1)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
[ "${CI:-}" = true ] && defaults write local.fuji-cull welcomeSeen -bool true

wait_for() { for _ in $(seq 1 "$2"); do kill -0 "$1" 2>/dev/null || return; sleep 1; done; kill "$1" 2>/dev/null; wait "$1" 2>/dev/null; }

mkdir -p "$WORK/base"
FUJI_CULL_HOME="$WORK/base" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT="$WORK/warmup" FUJI_CULL_SNAPSHOT_QUIT=1 \
    FUJI_CULL_SNAPSHOT_DELAY=60 "$BIN" >"$WORK/warmup.log" 2>&1 &
wait_for $! 150

for i in $(seq 1 "$RUNS"); do
    [ "$RUNS" -gt 0 ] || break
    rm -rf "$WORK/home"; cp -Rp "$WORK/base" "$WORK/home"
    FUJI_CULL_HOME="$WORK/home" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT="$WORK/run$i" FUJI_CULL_SNAPSHOT_QUIT=1 FUJI_CULL_SNAPSHOT_WIDTH=1700 \
        FUJI_CULL_SNAPSHOT_HEIGHT=1000 FUJI_CULL_RESIZE_BENCH=1 "$BIN" >"$WORK/run$i.log" 2>&1 &
    wait_for $! 170
    grep -h "resize bench" "$WORK/run$i.txt" 2>/dev/null || { echo "(run $i: no report)"; tail -5 "$WORK/run$i.log"; }
done

# One more run, sampled by the system's profiler while the window is being resized (CI only; prints the busiest stacks).
if [ "${PROFILE:-}" = 1 ]; then
    rm -rf "$WORK/home"; cp -Rp "$WORK/base" "$WORK/home"
    FUJI_CULL_HOME="$WORK/home" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT="$WORK/prof" FUJI_CULL_SNAPSHOT_QUIT=1 \
        FUJI_CULL_SNAPSHOT_WIDTH=1700 FUJI_CULL_SNAPSHOT_HEIGHT=1000 FUJI_CULL_RESIZE_BENCH=1 "$BIN" >"$WORK/prof.log" 2>&1 &
    pid=$!
    sleep 13
    /usr/bin/sample "$pid" 8 -file "$WORK/sample.txt" >/dev/null 2>&1
    wait_for "$pid" 150
    echo "== sample (main thread, heaviest first)"
    cp "$WORK/sample.txt" "${SAMPLE_OUT:-/tmp/sample.txt}" 2>/dev/null
    grep -n "Call graph:\|Sort by top of stack" "$WORK/sample.txt" | head
    # The main thread's call tree, the branches that hold at least 4% of its samples.
    /usr/bin/python3 - "$WORK/sample.txt" <<'PY'
import re, sys
lines = open(sys.argv[1], errors="replace").read().split("\n")
start = next((i for i, l in enumerate(lines) if "main-thread" in l or "Thread_" in l and "DispatchQueue_1" in l), None)
if start is None:
    print("no main thread; sample head:"); print("\n".join(lines[:40])); sys.exit()
total = int(re.search(r"^\s*(\d+)", lines[start]).group(1))
out = []
for l in lines[start:start + 6000]:
    if l.startswith("    Thread_") and out: break
    m = re.match(r"^([ +!:|]*)(\d+) (.*)", l)
    if m and int(m.group(2)) >= total * 0.04 and len(m.group(1)) < 60: out.append(re.sub(r"\s+\(in [^)]*\).*", "", l)[:190])
print("main thread samples:", total); print("\n".join(out[:90]))
# Where the main thread's own time goes: self time per symbol (a line's count less its children's), biggest first,
# with the image each symbol is in.
nodes = []   # (depth, count, name)
for l in lines[start:]:
    if l.startswith("    Thread_") and l is not lines[start]: break
    m = re.match(r"^([ +!:|]*)(\d+) (.*)", l)
    if m: nodes.append((len(m.group(1)), int(m.group(2)), m.group(3)))
selfc = {}
for i, (d, c, n) in enumerate(nodes):
    kids, j = 0, i + 1
    while j < len(nodes) and nodes[j][0] > d:
        if nodes[j][0] == d + 2: kids += nodes[j][1]
        j += 1
    if c - kids > 0: selfc[n] = selfc.get(n, 0) + c - kids
print("--- main thread self time")
for k, v in sorted(selfc.items(), key=lambda kv: -kv[1])[:40]: print(v, k[:190])
# The deepest chain: from each node with >= 3% down, the heaviest child, to show what the update is made of.
print("--- heaviest path")
i = 0
while i < len(nodes):
    d, c, n = nodes[i]
    if c >= total * 0.03: print(" " * ((d - 6) // 2) + str(c), re.sub(r"\s+\(in ", " (in ", n)[:150])
    i += 1
PY
fi


# Selection and scrolling, on the same library (one run each).
for b in "FUJI_CULL_SELECT_BENCH=80" "FUJI_CULL_SCROLL_BENCH=6"; do
    rm -rf "$WORK/home"; cp -Rp "$WORK/base" "$WORK/home"
    env "$b" FUJI_CULL_HOME="$WORK/home" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT="$WORK/other" FUJI_CULL_SNAPSHOT_QUIT=1 \
        FUJI_CULL_SNAPSHOT_WIDTH=1360 FUJI_CULL_SNAPSHOT_HEIGHT=900 "$BIN" >"$WORK/other.log" 2>&1 &
    wait_for $! 120
    grep -h "select bench\|bench:" "$WORK/other.txt" 2>/dev/null || echo "(no report for $b)"
done

# Fit Photos to Window with the details panel open must lay the grid out for the window as it is.
rm -rf "$WORK/home"; cp -Rp "$WORK/base" "$WORK/home"
FUJI_CULL_HOME="$WORK/home" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT="$WORK/refit" FUJI_CULL_SNAPSHOT_QUIT=1 \
    FUJI_CULL_SNAPSHOT_WIDTH=1700 FUJI_CULL_SNAPSHOT_HEIGHT=1000 FUJI_CULL_REFIT_CHECK=1 "$BIN" >"$WORK/refit.log" 2>&1 &
wait_for $! 90
grep -h "refit check" "$WORK/refit.txt" 2>/dev/null || echo "(no refit report)"

# Scores are held back while the grid scrolls: after three flings in a row, started while the first scores are still being
# worked out, every frame of every burst must still end up with one.
rm -rf "$WORK/home"; cp -Rp "$WORK/base" "$WORK/home"
FUJI_CULL_HOME="$WORK/home" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT="$WORK/scores" FUJI_CULL_SNAPSHOT_QUIT=1 \
    FUJI_CULL_SNAPSHOT_WIDTH=1360 FUJI_CULL_SNAPSHOT_HEIGHT=900 FUJI_CULL_SCORE_CHECK=1 "$BIN" >"$WORK/scores.log" 2>&1 &
wait_for $! 200
grep -h "before fling\|score check" "$WORK/scores.txt" 2>/dev/null || echo "(no score report)"
# The same without holding scores back, to see how many frames get one when nothing waits.
rm -rf "$WORK/home"; cp -Rp "$WORK/base" "$WORK/home"
FUJI_CULL_HOME="$WORK/home" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT="$WORK/scores2" FUJI_CULL_SNAPSHOT_QUIT=1 \
    FUJI_CULL_SNAPSHOT_WIDTH=1360 FUJI_CULL_SNAPSHOT_HEIGHT=900 FUJI_CULL_SCORE_CHECK=1 FUJI_CULL_SCORE_NODEFER=1 "$BIN" >"$WORK/scores2.log" 2>&1 &
wait_for $! 200
echo "without waiting:"; grep -h "score check" "$WORK/scores2.txt" 2>/dev/null || echo "(no score report)"
