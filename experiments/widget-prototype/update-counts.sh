#!/bin/bash
# Prototype only: refresh the numbers and ask macOS to redraw the widget.
cd "$(dirname "$0")" && python3 counts.py && \
    "$HOME/Applications/Fuji Widget Prototype.app/Contents/MacOS/FujiProtoHost" --quiet >/dev/null
