#!/bin/bash
# Output volume. barsd steps it natively on scroll (over volume and media: ±5%,
# ⌥ ±1%) and renders volume_change, through CoreAudio with no fork per tick.
# This script renders on forced (reload) and builds the popup: draggable volume
# slider, mute toggle, output and input device switchers, mic mute. It uses
# helpers/bin/bar_volume, or osascript + SwitchAudioSource when that isn't built.
# A headset output (same pattern as barsd isHeadphones) shows a headphones icon.
source "$HOME/.config/sketchybar/plugins/lib.sh"
handle_hover && exit 0
icon_for() {
  case "$1" in [6-9][0-9]|100) echo 󰕾 ;; [3-5][0-9]) echo 󰖀 ;; [1-9]|[1-2][0-9]) echo 󰕿 ;; *) echo 󰖁 ;; esac
}
vol_state() {   # "<volume> <muted 0|1>"; prints nothing when the output has no settable volume
  if [ -x "$BAR_VOLUME" ]; then "$BAR_VOLUME" get 2>/dev/null; return 0; fi
  local s; s="$(osascript -e 'tell (get volume settings) to return (output volume as text) & " " & (output muted as text)')"
  case "$s" in [0-9]*true) echo "${s% *} 1" ;; [0-9]*false) echo "${s% *} 0" ;; esac
}
devices() {     # "<1 = current|0>\t<name>" per output device
  if [ -x "$BAR_VOLUME" ]; then "$BAR_VOLUME" devices; return; fi
  local cur d; cur="$(SwitchAudioSource -c -t output 2>/dev/null)"
  SwitchAudioSource -a -t output 2>/dev/null | while IFS= read -r d; do
    if [ "$d" = "$cur" ]; then printf '1\t%s\n' "$d"; else printf '0\t%s\n' "$d"; fi
  done
}
inputs() {      # "<1 = current|0>\t<muted 1|0|->\t<uid>\t<name>" per input; none without SwitchAudioSource
  command -v SwitchAudioSource >/dev/null || return 0
  if [ -x "$BAR_VOLUME" ]; then "$BAR_VOLUME" inputs; return; fi
  local cur; cur="$(SwitchAudioSource -c -t input -f json 2>/dev/null | jq -r .uid)"
  SwitchAudioSource -a -t input -f json 2>/dev/null |
    jq -r --arg c "$cur" '[(if .uid == $c then 1 else 0 end), "-", .uid, .name] | @tsv'
}
headset() {     # <output name>: a headset (same pattern as barsd isHeadphones)
  local r=1; shopt -s nocasematch
  [[ $1 =~ Shokz|AirPods|Headphones|BlackShark ]] && r=0
  shopt -u nocasematch; return $r
}
headphones() {  # the default output is a headset
  local def dev
  while IFS=$'\t' read -r def dev; do [ "$def" = 1 ] && { headset "$dev"; return; }; done < <(devices)
  return 1
}
case "$SENDER" in
  volume_change|forced)
    # muted shows a red "muted"; the slider keeps the real level. No settable volume: "–".
    read -r VOLUME muted <<< "$(vol_state)"
    if [ -z "$VOLUME" ]; then icon=󰕾; label=–; lc=$GREY
    elif [ "$muted" = 1 ]; then icon=󰖁; label=muted; lc=$RED
    else icon="$(icon_for "$VOLUME")"; label="$VOLUME%"; lc=$WHITE; headphones && icon=󰋋; fi
    args=(--set "$NAME" icon="$icon" label="$label" label.color="$lc")
    [ -n "$VOLUME" ] && args+=(--set volume.slider slider.percentage="$VOLUME")
    sketchybar "${args[@]}" ;;
  mouse.clicked)
    # header first; bar_volume get + devices start in the background before it, so the rows
    # follow ~80 ms later (first paint ~210 ms, full ~300; osascript + SwitchAudioSource: ~620)
    exec 3< <(devices) 4< <(vol_state) 5< <(inputs)
    sound='open "x-apple.systempreferences:com.apple.Sound-Settings.extension"'
    popup_header "$NAME" 20 $'󰓃\tOutput\t'"$sound"$'\th' || exit 0
    read -r _ muted <&4
    if [ -x "$BAR_VOLUME" ]; then on="\"$BAR_VOLUME\" mute on >/dev/null"; off="\"$BAR_VOLUME\" mute off >/dev/null"
    else on='osascript -e "set volume with output muted"'; off='osascript -e "set volume without output muted"'; fi
    { rows=() cur=""
      while IFS=$'\t' read -r def dev; do
        if [ "$def" = 1 ]; then cur="$dev"; rows+=("$(printf '󰄬\t%s\t\tg' "$dev")")
        else rows+=("$(printf '󰓃\t%s\tSwitchAudioSource -t output -s "%s" >/dev/null\tr' "$dev" "$dev")"); fi
      done <&3
      hi=󰓃; headset "$cur" && hi=󰋋
      printf '%s\t%s\t%s\th\n' "$hi" "${cur:-Output}" "$sound"
      if [ "$muted" = 1 ]; then printf '󰖁\tUnmute\t+%s\ta\n' "$off"
      else printf '󰝟\tMute\t+%s\ta\n' "$on"; fi
      printf '\tOUTPUT DEVICE\t\ts\n'
      [ ${#rows[@]} -gt 0 ] && printf '%s\n' "${rows[@]}"
      # inputs: current ticked, virtual ones (Teams/Zoom loopback, matched by uid) muted
      mic=""; first=1
      while IFS=$'\t' read -r def m uid dev; do
        [ $first = 1 ] && { printf '\tINPUT DEVICE\t\ts\n'; first=0; }
        sw="SwitchAudioSource -t input -s \"$dev\" >/dev/null"
        if [ "$def" = 1 ]; then mic="$m"; printf '󰄬\t%s\t\tg\n' "$dev"
        else case "$uid" in
          MSLoopbackDriverDevice_UID|zoom.us.*|*BlackHole*|*Loopback*) printf '󰍬\t%s  (virtual)\t%s\tm\n' "$dev" "$sw" ;;
          *) printf '󰍬\t%s\t%s\tr\n' "$dev" "$sw" ;;
        esac; fi
      done <&5
      toggle="NAME=av.mic SENDER=mouse.clicked $HOME/.config/sketchybar/plugins/av.sh"
      case "$mic" in
        1) printf '󰍬\tUnmute mic\t%s\ta\n' "$toggle" ;;
        0) printf '󰍭\tMute mic\t%s\ta\n' "$toggle" ;;
      esac
      printf '󰌌\tscroll the icon: ±5%% · ⌥-scroll: ±1%%\t\tm\n'
    } | fill_popup "$NAME" 20 keep ;;
esac
