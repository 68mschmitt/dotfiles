#!/bin/bash
# Mic / camera in-use indicators, driven by sketchybar-events (av_update MIC= CAM=).
# barsd draws av.mic (in use, or muted: it watches the default input's mute);
# this script draws av.cam, handles the mic click and runs call mode.
# Call mode (D1): on when the camera is on, or the mic is on during a current calendar event or
# while Zoom runs (dictation and Bella use the mic too, so mic alone is no call). Entry writes
# `call` (start⇥event title; lib.sh in_call: toast.sh holds toasts), greys the badges
# (bar_notify call, D6) and pauses playing media (call.paused_media). It ends 30 s after mic and
# camera are both off (call.off_pending holds the debounce's token; Teams flips devices when
# joining); media resumes only if call mode paused it (D4), and catchup.sh lists what was held.
#   av.sh end <token>   the debounce firing (spawned below)
source "$HOME/.config/sketchybar/plugins/lib.sh"
SELF="$HOME/.config/sketchybar/plugins/av.sh"
CALL="$STATE_DIR/call" PENDING="$STATE_DIR/call.off_pending" PAUSED="$STATE_DIR/call.paused_media"

call_on() { # <now> <event title>
  printf '%s\t%s\n' "$1" "$2" > "$CALL"
  "$BAR_NOTIFY" call ON=1
  [ "$(popup_current)" = toast ] && popup_close toast   # no toast title stays on a shared screen
  sketchybar --set toast drawing=off
  local title playing
  [ -f "$STATE_DIR/media" ] && IFS=$'\x1f' read -r title _ _ playing _ < "$STATE_DIR/media"
  if [ -n "$title" ] && [ "$playing" = true ]; then
    echo "$1" > "$PAUSED"   # media_stream.sh labels it while this exists
    media-control pause 2>/dev/null
    sketchybar $(anim) --set media icon=󰐊 icon.color=$GREY label="paused for the call" label.color=$GREY
  fi
}

call_off() { # <end: when mic and camera went off>, then the catch-up card of what was held
  local start="" title=""
  IFS=$'\t' read -r start title 2>/dev/null < "$CALL"   # before the rm
  rm -f "$CALL" "$PENDING"
  "$BAR_NOTIFY" call ON=0
  if [ -f "$PAUSED" ]; then rm -f "$PAUSED"; media-control play 2>/dev/null; fi
  "$HOME/.config/sketchybar/plugins/catchup.sh" "$start" "$1" "$title"
}

if [ "$1" = end ]; then   # debounce fired: only if no MIC/CAM=on cancelled it (or re-armed it)
  tok=""; read -r tok 2>/dev/null < "$PENDING"
  [ -n "$2" ] && [ "$tok" = "$2" ] && in_call && call_off "$tok"
  exit 0
fi

case "$SENDER" in
  av_update)
    cam=off; [ "$CAM" = on ] && cam=on
    sketchybar $(anim) --set av.cam drawing=$cam
    now=$(date +%s)
    if [ "$CAM" = on ] || [ "$MIC" = on ]; then
      rm -f "$PENDING"
      in_call && exit 0
      title="$(awk -F'\t' -v now="$now" '$1 <= now && now < $2 { print $3; f = 1; exit } END { exit !f }' \
                 "$STATE_DIR/agenda.tsv" 2>/dev/null)"; current=$?
      { [ "$CAM" = on ] || [ $current = 0 ] || pgrep -xq zoom.us; } && call_on "$now" "$title"
    elif in_call; then
      # one debounce at a time; a token older than the debounce is stale (sleeper gone: reboot)
      tok=""; read -r tok 2>/dev/null < "$PENDING"
      if ! [[ $tok =~ ^[0-9]+$ ]] || [ $((now - tok)) -gt 40 ]; then
        echo "$now" > "$PENDING"
        (sleep 30; exec "$SELF" end "$now") > /dev/null &
      fi
    fi ;;
  mouse.clicked)   # D5: system mute of the default input; barsd re-mutes a new default while muted
    command -v SwitchAudioSource >/dev/null && SwitchAudioSource -t input -m toggle >/dev/null
    "$BAR_NOTIFY" mic ;;
esac
