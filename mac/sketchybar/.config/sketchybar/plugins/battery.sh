#!/bin/bash
# Battery level/charging (event + slow poll).
# Popup: charge meter, time left, health/cycles, power source, top energy users,
# Low Power Mode state, battery settings.
source "$HOME/.config/sketchybar/plugins/lib.sh"
handle_hover && exit 0
BATT="$(pmset -g batt)"
PCT="$(grep -Eo '[0-9]+%' <<< "$BATT" | head -1 | tr -d %)"
[ -z "$PCT" ] && { sketchybar --set "$NAME" drawing=off; exit 0; }

if [ "$SENDER" = mouse.clicked ]; then
  state="$(awk -F'; ' 'NR==2 {print $2}' <<< "$BATT")"
  left="$(grep -Eo '[0-9]+:[0-9]+ remaining' <<< "$BATT")"
  [ "$left" = "0:00 remaining" ] && left=""
  [ -z "$left" ] && grep -qi 'charged' <<< "$BATT" && left="fully charged"
  src="$(head -1 <<< "$BATT" | grep -Eo "'.*'" | tr -d "'")"
  io="$(ioreg -rn AppleSmartBattery)"
  num() { grep -Eo "\"$1\" ?= ?[0-9]+" <<< "$io" | head -1 | grep -Eo '[0-9]+$'; }
  cycles="$(num CycleCount)"; maxc="$(num AppleRawMaxCapacity)"; design="$(num DesignCapacity)"
  health="–"; [ -n "$maxc" ] && [ -n "$design" ] && [ "$design" -gt 0 ] && health="$((maxc * 100 / design))%"
  lpm="off"; [ "$(pmset -g | awk '/lowpowermode/ {print $2}')" = 1 ] && lpm="on"
  st=g; [ "$PCT" -le 50 ] && st=y; [ "$PCT" -le 20 ] && st=x
  settings="open 'x-apple.systempreferences:com.apple.Battery-Settings.extension'"
  # keep awake (plugins/keepawake.sh): a running session shows its countdown and
  # stops on click; otherwise 1 hour, and "until 5:00 PM" while that is >= 30 min
  # away (D5). The 5 PM seconds are computed when the row is clicked.
  ka_sh="$HOME/.config/sketchybar/plugins/keepawake.sh" ka_pid="" ka_end="" now=$(date +%s)
  [ -f "$STATE_DIR/keepawake" ] && IFS=$'\t' read -r ka_pid ka_end < "$STATE_DIR/keepawake"
  if [[ $ka_pid =~ ^[0-9]+$ && $ka_end =~ ^[0-9]+$ ]] && kill -0 "$ka_pid" 2>/dev/null && [ "$ka_end" -gt "$now" ]; then
    m=$(( (ka_end - now - 1) / 60 )); left_ka="$m"m   # -1: same rounding as barsd ("59m" at start)
    [ $m -lt 1 ] && left_ka="<1m"; [ $m -ge 60 ] && { left_ka="$((m / 60))h"; [ $((m % 60)) -gt 0 ] && left_ka+=" $((m % 60))m"; }
    keep="$(printf '󰅶\tKeep awake · %s left — stop\t%s stop\ta' "$left_ka" "$ka_sh")"
  else
    keep="$(printf '󰅶\tKeep awake · 1 hour\t%s start 3600\ta' "$ka_sh")"
    [ $(( $(date -v17H -v0M -v0S +%s) - now )) -ge 1800 ] &&
      keep+=$'\n'"$(printf '󰅶\tKeep awake · until 5:00 PM\t%s start $(( $(date -v17H -v0M -v0S +%%s) - $(date +%%s) ))\ta' "$ka_sh")"
  fi
  rows() { # $1 = energy lines (or a placeholder)
    printf '󰂄\tBattery %s%% · %s\t%s\th\n' "$PCT" "${state:-unknown}" "$settings"
    printf '󰁹\t%s  %s\t\t%s\n' "$(meter "$PCT" 16)" "${left:-no estimate}" "$st"
    printf '󰚥\t%s · Low Power Mode %s · profile %s\t\tm\n' "${src:-?}" "$lpm" "$(power_profile)"
    printf '󰁹\tHealth %s · %s cycles\t\tm\n' "$health" "${cycles:-?}"
    printf '\tUSING SIGNIFICANT ENERGY\t\ts\n'
    printf '%s\n' "$1"
    printf '%s\n' "$keep"
    printf '\tBattery settings\t%s\ta\n' "$settings"
  }
  rows "$(printf '󰔟\tsampling…\t\tm')" | fill_popup "$NAME" 12
  [ "$(sketchybar --query "$NAME" | jq -r .popup.drawing)" = on ] || exit 0
  # top's power column over a 1s sample (second block), skipping top itself
  energy="$(top -l 2 -s 1 -n 10 -o power -stats power,command 2>/dev/null |
    awk '/^POWER/ {blk++; next} blk == 2 && NF >= 2 && $1+0 > 1 && $2 != "top" {printf "󰚥\t%5.1f  %s\topen -a \"Activity Monitor\"\tr\n", $1, $2}' | head -4)"
  rows "${energy:-$(printf '󰄬\tnothing notable\t\tg')}" | fill_popup "$NAME" 12 keep
  exit 0
fi

case "$PCT" in
  9[0-9]|100) ICON=󰁹 ;; [6-8][0-9]) ICON=󰂀 ;; [3-5][0-9]) ICON=󰁾 ;; [1-2][0-9]) ICON=󰁻 ;; *) ICON=󰂃 ;;
esac
COL=$WHITE LCOL=$WHITE
[ "$PCT" -le 20 ] && COL=$RED
LBL=on IPAD=4   # IPAD 4 = the default icon.padding_right (sketchybarrc)
if [[ $BATT == *"AC Power"* ]]; then
  ICON=󰂄; COL=$GREEN
  # full on AC (D4): >= 95 %, "charged", or "not charging" (the 80 % charge cap) -> icon only;
  # the wider icon padding keeps the island edge from going tight. The popup still shows %.
  [[ $PCT -ge 95 || $BATT == *"; charged"* || $BATT == *"not charging"* ]] && { LBL=off; IPAD=10; }
fi
# plug-in warning (meeting.sh): orange while a long meeting it warned about is near or running
if [[ $BATT != *"AC Power"* ]] && [ "$PCT" -le 25 ]; then
  for f in "$STATE_DIR"/battwarn.*; do
    [ -f "$f" ] && read -r e < "$f" && [ "${e:-0}" -gt "$(date +%s)" ] && { COL=$ORANGE LCOL=$ORANGE; break; }
  done
fi
sketchybar --set "$NAME" drawing=on icon="$ICON" icon.color="$COL" icon.padding_right=$IPAD \
  label="${PCT}%" label.color="$LCOL" label.drawing=$LBL
