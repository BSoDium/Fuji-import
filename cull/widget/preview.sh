#!/bin/bash
# widget/preview.sh STATE | off: shows a made-up state in the real widgets, to check every look without real photos.
#   STATE: normal, few, no-thumbs, imported, stale, all-sorted, all-sorted-bare, nothing-sorted, no-photos, first-run
#   off:   back to your real data. Your real data is never touched: the fake state lives in its own folder
#          (~/Library/Application Support/FujiCull/Widget/preview), which the widgets show while it exists.
set -euo pipefail
cd "$(dirname "$0")"
[ $# -eq 1 ] || { echo "usage: $0 normal|few|no-thumbs|imported|stale|all-sorted|all-sorted-bare|nothing-sorted|no-photos|first-run|off"; exit 2; }
tool="${TMPDIR:-/tmp}/fuji-widget-preview"
swiftc -O -parse-as-library CountsView.swift Preview.swift -o "$tool"
if [ "$1" = off ]; then "$tool" off; else "$tool" write "$1"; fi
# The widgets redraw on their own within minutes; stopping their process makes it immediate.
pkill -x FujiCullWidget 2>/dev/null || true
[ "$1" = off ] && echo "preview off: the widgets show your real photos again" || echo "preview: $1 (run '$0 off' when done)"
