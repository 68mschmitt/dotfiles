#!/bin/bash
# Mic / camera in-use indicators, driven by sketchybar-events (av_update MIC= CAM=).
# barsd draws av.mic (in use, or muted: it watches the default input's mute);
# this script draws av.cam and handles the mic click.
source "$HOME/.config/sketchybar/plugins/lib.sh"
case "$SENDER" in
  av_update)
    cam=off; [ "$CAM" = on ] && cam=on
    sketchybar $(anim) --set av.cam drawing=$cam ;;
  mouse.clicked)   # D5: system mute of the default input; barsd re-mutes a new default while muted
    command -v SwitchAudioSource >/dev/null && SwitchAudioSource -t input -m toggle >/dev/null
    "$BAR_NOTIFY" mic ;;
esac
