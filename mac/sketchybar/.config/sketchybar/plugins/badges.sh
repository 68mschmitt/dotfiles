#!/bin/bash
# Click on a notification bubble (badge.N, filled by barsd): preview that app's
# UNREAD notifications, i.e. the ones delivered since you last had the app in
# front (barsd records that in ~/.cache/sketchybar/seen.tsv). Never opens the
# app itself; the header row does that.
# Right-click (packet 05 #38): snooze it for 1 hour or until tomorrow 9 AM, or keep it grey.
#   badges.sh snooze <App> hide|grey|clear <seconds|tomorrow>   (menu rows, the toast card)
# rewrites snooze.tsv (app⇥mode⇥count⇥until, mode hide | grey, grey until 0) and tells barsd,
# which fills in the count (the badge's raw label) on its next poll: a hidden badge comes back
# early when that count grows. toast.sh holds a hidden app's toasts (held.tsv, no card).
source "$HOME/.config/sketchybar/plugins/lib.sh"
SNOOZE="$STATE_DIR/snooze.tsv"

if [ "$1" = snooze ]; then
  app="${2//$'\t'/ }" mode="$3" until=0 l=""; keep=()
  [ -n "$app" ] || exit 0
  case "$mode" in
    hide) if [ "$4" = tomorrow ]; then until=$(date -v+1d -v9H -v0M -v0S +%s)
          elif [[ $4 =~ ^[0-9]+$ ]]; then until=$(( $(date +%s) + $4 )); else exit 0; fi ;;
    grey|clear) ;;
    *) exit 0 ;;
  esac
  [ -f "$SNOOZE" ] && while IFS= read -r l; do [ "${l%%$'\t'*}" = "$app" ] || keep+=("$l"); done < "$SNOOZE"
  [ "$mode" != clear ] && keep+=("$app"$'\t'"$mode"$'\t\t'"$until")
  if [ ${#keep[@]} -gt 0 ]; then printf '%s\n' "${keep[@]}" > "$SNOOZE"; else rm -f "$SNOOZE"; fi
  "$BAR_NOTIFY" snooze
  exit 0
fi

[ "$SENDER" = mouse.clicked ] || exit 0
NOTIFS="$STATE_DIR/notifications.tsv"
IFS=$'\t' read -r app label bundle < "$STATE_DIR/$NAME" 2>/dev/null || exit 0
CARD="$STATE_DIR/badge_card"   # which menu the open badge popup shows: <item>⇥left|right
kind=left; [ "$BUTTON" = right ] && kind=right
mode=toggle   # a click of the other button switches the open popup instead of closing it
[ "$(popup_current)" = "$NAME" ] && [ "$(cat "$CARD" 2>/dev/null)" != "$NAME"$'\t'"$kind" ] && mode=on
printf '%s\t%s\n' "$NAME" "$kind" > "$CARD"

if [ "$kind" = right ]; then
  source "$HOME/.config/sketchybar/plugins/icon_map.sh"
  __icon_map "$app"
  grey=""
  [ -f "$SNOOZE" ] && while IFS=$'\t' read -r a m _; do [ "$a" = "$app" ] && [ "$m" = grey ] && grey=1; done < "$SNOOZE"
  q="\"${app//[\"\$\`\\]/}\""   # double quotes: sketchybar's --query JSON doesn't escape a backslash
  self="$HOME/.config/sketchybar/plugins/badges.sh"
  {
    printf '%s\t%s · %s unread\topen -a "%s"\th@\n' "$icon_result" "$app" "$label" "$app"
    printf '󰒲\tSnooze for 1 hour\t%s snooze %s hide 3600\tr\n' "$self" "$q"
    printf '󰒲\tSnooze until tomorrow, 9 AM\t%s snooze %s hide tomorrow\tr\n' "$self" "$q"
    if [ -n "$grey" ]; then printf '󰂛\tStop keeping %s grey\t%s snooze %s clear 0\tr\n' "$app" "$self" "$q"
    else printf '󰂛\tKeep %s grey\t%s snooze %s grey 0\tr\n' "$app" "$self" "$q"; fi
  } | fill_popup "$NAME" 6 "$mode"
  exit 0
fi

bundle="$(tr 'A-Z' 'a-z' <<< "$bundle")"
since="$(awk -F'\t' -v a="$app" '$1 == a {print $2}' "$STATE_DIR/seen.tsv" 2>/dev/null)"
status="$(cat "$STATE_DIR/notifications_status" 2>/dev/null)"
{
  printf '󰂚\t%s · %s unread\topen -a "%s"\th\n' "$app" "$label" "$app"
  if [ "$status" != ok ]; then
    printf '\tGrant Full Disk Access to sketchybar-notifications for previews\t%s\ty\n' \
      "open 'x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles'"
  else
    rows="$(awk -F'\t' -v b="$bundle" -v since="${since:-0}" -v now="$(date +%s)" -v app="$app" '
      $1 == b && $2 > since && $2 <= now + 5 {
        s = now - $2
        t = (s < 60) ? "now" : (s < 3600) ? int(s / 60) "m" : (s < 86400) ? int(s / 3600) "h" : int(s / 86400) "d"
        text = $3; if ($4 != "") text = text " · " $4; if ($5 != "") text = text " — " $5
        if (length(text) > 70) text = substr(text, 1, 69) "…"
        printf "󰍡\t%-3s %s\topen -a \"%s\"\tr\n", t, text, app
        if (++n >= 6) exit
      }' "$NOTIFS" 2>/dev/null)"
    if [ -n "$rows" ]; then printf '%s\n' "$rows"
    else printf '󰄬\tNo unread notifications since you last opened %s\t\tm\n' "$app"; fi
  fi
  printf '\tOpen %s\topen -a "%s"\ta\n' "$app" "$app"
} | fill_popup "$NAME" 8 "$mode"
