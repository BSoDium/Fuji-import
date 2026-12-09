#!/bin/bash
# Screenshots of Fuji Cull for design review, from the demo library only (generated photos; nothing real is read or
# moved). Each run draws its own window (see SelfSnapshot in App.swift), so no Screen Recording or Accessibility
# permission is asked. Used by .github/workflows/screenshots.yml; runs on a Mac too.
#   cull/snapshots.sh "path/to/Fuji Cull.app" OUTDIR [hooks]
# hooks: "new" also takes the shots that need hooks added in the macOS 27 design pass (welcome, settings).
set -uo pipefail
APP="$1"; OUT="$2"; HOOKS="${3:-}"
BIN="$APP/Contents/MacOS/Fuji Cull"
mkdir -p "$OUT"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# On a CI runner only (a throwaway Mac): mark the welcome as seen so it doesn't sit over the window shots. Never on
# a real Mac, where it would change the person's own settings.
[ "${CI:-}" = true ] && defaults write local.fuji-cull welcomeSeen -bool true

shot() {   # name appearance [ENV=VALUE ...]
    local name="$1" look="$2"; shift 2
    rm -rf "$WORK/home"; cp -Rp "$WORK/base" "$WORK/home"   # -p: the demo's file times are its shooting times
    env FUJI_CULL_HOME="$WORK/home" FUJI_CULL_SNAPSHOT="$OUT/$name-$look" FUJI_CULL_SNAPSHOT_QUIT=1 \
        FUJI_CULL_SNAPSHOT_APPEARANCE="$look" FUJI_CULL_SNAPSHOT_WIDTH=1280 FUJI_CULL_SNAPSHOT_HEIGHT=820 "$@" \
        "$BIN" >"$WORK/$name-$look.log" 2>&1 &
    local pid=$!
    for _ in $(seq 1 90); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
    cat "$OUT/$name-$look.txt" 2>/dev/null | grep -E "wrote|could not|no " || echo "($name-$look: no report)"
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
    shot details "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_INFO=1
    shot trash "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_TRASH=1
    shot denied "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_TRASH=denied
    shot moving "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_TRASH=moving
    if [ "$HOOKS" = new ]; then
        shot welcome "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_WELCOME=1
        shot settings "$look" FUJI_CULL_DEMO=1 FUJI_CULL_SNAPSHOT_DELAY=8 FUJI_CULL_SNAPSHOT_SETTINGS=1
    fi
done

# On a CI runner only: the grid as macOS puts it on screen (screencapture), once with the grid's baked chips and once
# with live Liquid Glass, which a window that draws itself can't show. For comparing the two; skipped where the
# runner can't capture its screen.
if [ "$HOOKS" = new ] && [ "${CI:-}" = true ]; then
    for chips in baked glass; do
        if [ "$chips" = glass ]; then defaults write local.fuji-cull gridChips glass; else defaults delete local.fuji-cull gridChips 2>/dev/null; fi
        for look in light dark; do
            rm -rf "$WORK/home"; cp -Rp "$WORK/base" "$WORK/home"
            style=(); [ "$look" = dark ] && style=(-AppleInterfaceStyle Dark)
            env FUJI_CULL_HOME="$WORK/home" FUJI_CULL_DEMO=1 "$BIN" "${style[@]}" >"$WORK/live.log" 2>&1 &
            pid=$!
            sleep 20
            screencapture -x "$OUT/live-$chips-$look.png" || echo "(no screen capture here)"
            kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
        done
    done
    defaults delete local.fuji-cull gridChips 2>/dev/null
fi
ls "$OUT"
