#!/bin/bash
# Focus blocks (packet 05), routed from the clock. Bar-only (05 D5): a block never
# turns on a macOS Focus. barsd owns the clock: it draws the ring and the minutes
# left on its minute timer, runs the end timer, writes focus.done, shows "· done"
# for 60 s and spawns this script with SENDER=focus_end.
#   click on the clock: left = the focus menu, right = the agenda (05 D1; the date
#   item and the menu's last row open it too)
#   focus.sh start <min> | extend <min> | stop
#   the `held` pill (toast.sh shows "N held" while toasts are held): a click opens the focus
#   menu (phase 3: the held list); it hides at the end and comes back after a reload.
# State: $STATE_DIR/focus = start⇥end⇥source (manual; macos = a macOS Focus, end 0).
source "$HOME/.config/sketchybar/plugins/lib.sh"
handle_hover && exit 0
FOCUS="$STATE_DIR/focus" PLUGINS="$HOME/.config/sketchybar/plugins"
FOCUS_VIP=()
[ -f "$HOME/.config/sketchybar/focus_rules.sh" ] && source "$HOME/.config/sketchybar/focus_rules.sh"

start="" end="" src=""
[ -f "$FOCUS" ] && IFS=$'\t' read -r start end src < "$FOCUS"
read -r now H M S <<< "$(date '+%s %H %M %S')"
running() { [ "$src" = manual ] && [[ $start =~ ^[0-9]+$ && $end =~ ^[0-9]+$ ]] && [ "$end" -gt "$now" ]; }
write_focus() { # start end: atomic for barsd, then tell it
  printf '%s\t%s\tmanual\n' "$1" "$2" > "$FOCUS.tmp" && mv -f "$FOCUS.tmp" "$FOCUS"
  "$BAR_NOTIFY" focus
}

# hm <var> <epoch>: local "h:mm AM" of a time later today/tomorrow, no fork
hm() {
  local m=$(( (10#$H * 3600 + 10#$M * 60 + 10#$S + $2 - now) / 60 % 1440 )) ap=AM
  [ $m -ge 720 ] && ap=PM
  printf -v "$1" '%d:%02d %s' $(( (m / 60 + 11) % 12 + 1 )) $((m % 60)) "$ap"
}

menu() {
  local t n held vip v
  if running; then
    hm t "$end"
    printf '󰓾\tFocus · %dm left · until %s\t\th\n' $(( (end - now + 59) / 60 )) "$t"
    held=$(held_count "$start")
    printf '󰂛\t%s held so far\t\tr\n' "${held:-0}"   # phase 3 adds the click: +focus.sh held
    printf '󰐕\t+15 min\t%s extend 15\ta\n' "$PLUGINS/focus.sh"
    printf '󰓛\tEnd now\t%s stop\ta\n' "$PLUGINS/focus.sh"
  else
    printf '󰓾\tFocus block\t\th\n'
    for n in 25 50 90; do
      hm t $((now + n * 60))
      printf '󰔛\t%d min   until %s\t%s start %d\tr\n' $n "$t" "$PLUGINS/focus.sh" $n
    done
  fi
  printf '\tSTILL GETS THROUGH\t\ts\n'
  printf '󰃰\tMeetings: the Join card, a minute before\t\tg\n'
  printf '󰅖\tCI failures on your pull requests\t\tg\n'
  for v in "${FOCUS_VIP[@]}"; do vip+="${vip:+, }$v"; done
  [ -n "$vip" ] && printf '󰍡\tDirect messages from %s\t\tg\n' "$vip"
  printf '󰖔\tSame rules when a macOS Focus is on\t\tm\n'
  printf '󰃭\tAgenda\tNAME=date SENDER=mouse.clicked %s\ta\n' "$PLUGINS/agenda.sh"
}

case "$1" in
  start) [[ $2 =~ ^[0-9]+$ ]] && [ "$2" -gt 0 ] || exit 1
         write_focus "$now" $((now + $2 * 60)); sketchybar --set held drawing=off   # counts restart
         [ "$(popup_current)" = clock ] && popup_close clock ;;
  extend) [[ $2 =~ ^[0-9]+$ ]] && running || exit 0
          write_focus "$start" $((end + $2 * 60)) ;;
  stop) running || exit 0
        write_focus "$start" "$now" ;;   # barsd ends it at once (focus.done, "· done")
  *) case "$SENDER" in
       mouse.clicked)
         [ "$BUTTON" = right ] && [ "$NAME" = clock ] && NAME=date exec "$PLUGINS/agenda.sh"
         menu | fill_popup clock 12 toggle ;;
       focus_end) sketchybar $(anim) --set held drawing=off ;;   # phase 3: the digest first
       forced) [ "$NAME" = held ] && in_focus && n=$(held_count "$FOCUS_START") && [ "$n" -gt 0 ] &&
                 sketchybar --set held drawing=on label="$n held" ;;   # reload: the pill comes back
     esac ;;            # other senders do nothing
esac
exit 0
