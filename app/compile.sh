#!/bin/bash
# app/compile.sh OUTPUT: builds Fuji Import's executable. With the live activity if this Mac's SDK has ActivityKit for
# macOS 27.3; otherwise (an older SDK) without it, and the app works as before. Used by install.sh and CI.
set -u
cd "$(dirname "$0")"
SOURCES=(main.swift Status.swift LiveActivity.swift ImportActivityAttributes.swift)
swiftc -O "${SOURCES[@]}" -o "$1" 2>/dev/null \
    || swiftc -O -DFUJI_NO_LIVE_ACTIVITY "${SOURCES[@]}" -o "$1"
