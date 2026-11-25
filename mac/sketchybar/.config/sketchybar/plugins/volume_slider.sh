#!/bin/bash
# Volume slider in the volume popup: click/drag sets the output volume.
[ "$SENDER" = mouse.clicked ] && [ -n "$PERCENTAGE" ] || exit 0
B="$HOME/.config/sketchybar/helpers/bin/bar_volume"
if [ -x "$B" ]; then "$B" set "${PERCENTAGE%%.*}" >/dev/null; else osascript -e "set volume output volume $PERCENTAGE"; fi
exit 0
