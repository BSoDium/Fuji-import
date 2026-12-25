#!/bin/bash
# Screenshots of Fuji Keep for design review, from the demo library only (generated photos; nothing real is read or
# moved). Each run draws its own window (see SelfSnapshot in App.swift), so no Screen Recording or Accessibility
# permission is asked. Used by .github/workflows/screenshots.yml; runs on a Mac too.
#   cull/snapshots.sh "path/to/Fuji Keep.app" OUTDIR [hooks]
# hooks: "new" also takes the shots that need hooks added in the macOS 27 design pass (welcome, settings).
# ONLY="grid loupe": take just those shots (by name, as the files are called without -light/-dark).
set -uo pipefail
APP="$1"; OUT="$2"; HOOKS="${3:-}"
BIN="$(find "$APP/Contents/MacOS" -type f | head -n 1)"   # whatever the base branch called it
mkdir -p "$OUT"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# On a CI runner only (a throwaway Mac): mark the welcome as seen so it doesn't sit over the window shots. Never on
# a real Mac, where it would change the person's own settings.
[ "${CI:-}" = true ] && defaults write local.fuji-cull welcomeSeen -bool true

shot() {   # name appearance [ENV=VALUE ...]
    local name="$1" look="$2"; shift 2
    if [ -n "${ONLY:-}" ] && [[ " $ONLY " != *" $name "* ]]; then return; fi
    rm -rf "$WORK/home"; cp -Rp "$WORK/base" "$WORK/home"   # -p: the demo's file times are its shooting times
    env FUJI_CULL_HOME="$WORK/home" FUJI_CULL_SNAPSHOT="$OUT/$name-$look" FUJI_CULL_SNAPSHOT_QUIT=1 \
        FUJI_CULL_SNAPSHOT_APPEARANCE="$look" FUJI_CULL_SNAPSHOT_WIDTH=1280 FUJI_CULL_SNAPSHOT_HEIGHT=820 "$@" \
        "$BIN" >"$WORK/$name-$look.log" 2>&1 &
    local pid=$!
    for _ in $(seq 1 90); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
    cat "$OUT/$name-$look.txt" 2>/dev/null | grep -E "wrote|could not|no |roundtrip|settling" || echo "($name-$look: no report)"
    cat "$OUT/$name-$look-scrub.txt" 2>/dev/null
}

# Make the demo library once (it takes a while on a CI runner), then start every run from a copy of it.
mkdir -p "$WORK/base"
FUJI_CULL_HOME="$WORK/base" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT="$WORK/warmup" FUJI_CULL_SNAPSHOT_QUIT=1 \
    FUJI_CULL_SNAPSHOT_DELAY=60 "$BIN" >"$WORK/warmup.log" 2>&1 &
pid=$!
for _ in $(seq 1 150); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
echo "demo library: $(find "$WORK/base" -type f | wc -l | tr -d ' ') files"

for look in light dark; do
    shot empty "$look"
    shot grid "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8
    shot marked "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_BENCH_MARKS=0.5
    # The chips the grid shows while it scrolls (CI can't draw real glass, so the "marked" shot above shows a material stand-in).
    defaults write local.fuji-cull gridChips baked
    shot marked-baked "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_BENCH_MARKS=0.5
    defaults delete local.fuji-cull gridChips
    shot scroll-label "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_SCRUB=0.45
    shot loupe-loading "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_LOUPE=loading
    shot details "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_INFO=1
    # Narrow windows: the toolbar, filter bar and status bar when the width runs out (with and without Details).
    shot narrow "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_BENCH_MARKS=0.5 FUJI_CULL_SNAPSHOT_WIDTH=820
    shot details-narrow "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_BENCH_MARKS=0.5 FUJI_CULL_SNAPSHOT_INFO=1 FUJI_CULL_SNAPSHOT_WIDTH=980
    shot selected "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_BULK=select
    if [ "$look" = light ]; then
        shot roundtrip "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_ROUNDTRIP=1
        shot roundtrip-panel "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_INFO=1 FUJI_CULL_ROUNDTRIP=1
    fi
    shot loupe "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_LOUPE=burst
    shot details-burst "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_INFO=1 FUJI_CULL_SNAPSHOT_STACK=closed
    shot trash "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_TRASH=1
    shot denied "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_TRASH=denied
    shot moving "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_TRASH=moving
    if [ "$HOOKS" = new ]; then
        shot welcome "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_WELCOME=1
        shot settings "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_SETTINGS=1
        shot keys "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_KEYS=1
        for f in exact area manual; do   # the focus frame for single-point AF-S, AF-C wide/tracking, and manual focus
            shot "focus-$f" "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=10 FUJI_CULL_SNAPSHOT_LOUPE="focus-$f"
        done
        for v in exact area manual; do   # the viewfinder: brackets and the camera's data line, for the same three focus cases
            shot "viewfinder-$v" "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=10 FUJI_CULL_SNAPSHOT_VIEWFINDER="$v"
        done
        for t in panel manual night auto; do   # the tone panel over the photo: untouched, a hand-set tone, the Night preset, Auto
            shot "tone-$t" "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=10 FUJI_CULL_SNAPSHOT_TONE="$t"
        done
        # The other place for the panel: a section of the details panel (the "toneWhere" setting).
        defaults write local.fuji-cull toneWhere inspector
        shot tone-inspector "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=10 FUJI_CULL_SNAPSHOT_TONE=manual
        defaults delete local.fuji-cull toneWhere
    fi
done

ls "$OUT"
