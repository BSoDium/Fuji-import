#!/bin/bash
# app/compile.sh OUTPUT: builds Fuji Import's executable. With the live activity if this Mac's SDK has ActivityKit for
# macOS 27.3; otherwise (an older SDK) without it, and the app works as before. Used by install.sh and CI.
set -u
cd "$(dirname "$0")"
SOURCES=(main.swift Status.swift CardViews.swift Motion.swift StageViews.swift LiveActivity.swift Together.swift ImportActivityAttributes.swift)
# ActivityKit is linked weakly: where this SDK has it but the Mac does not (below macOS 27.3), the app still starts.
if ! swiftc -O "${SOURCES[@]}" -Xlinker -weak_framework -Xlinker ActivityKit -o "$1" 2>/tmp/fuji-import-compile.err; then
    echo "app/compile.sh: the live activity did not build with these developer tools; building without it:" >&2
    head -n 3 /tmp/fuji-import-compile.err >&2
    swiftc -O -DFUJI_NO_LIVE_ACTIVITY "${SOURCES[@]}" -o "$1"
fi
