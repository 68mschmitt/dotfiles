#!/bin/bash
# Agenda popup on the date item: remaining events today + tomorrow.
# Current meeting in green, upcoming within 15m in yellow; rows with a
# Teams/Zoom/Meet link join on click.
source "$HOME/.config/sketchybar/plugins/lib.sh"
handle_hover && exit 0
[ "$SENDER" = mouse.clicked ] || exit 0
AGENDA="$STATE_DIR/agenda.tsv"
status="$(cat "$STATE_DIR/calendar_status" 2>/dev/null)"
now=$(date +%s); today_end=$(date -v23H -v59M -v59S +%s)
outlook='open -a "Microsoft Outlook"'
dur() { local m=$(( ($1 + 59) / 60 )); [ $m -ge 60 ] && printf '%dh %dm' $((m / 60)) $((m % 60)) || printf '%dm' $m; }

# First gap >= 15m between now and today's remaining events (day ends 6 PM);
# nothing after the last event. Events are sorted by start here, overlaps merged.
free_row() {
  local eod gs ge
  eod=$(date -v18H -v0M -v0S +%s)
  read -r gs ge < <(awk -F'\t' -v now="$now" -v eod="$eod" '
    $2 > now && $1 < eod { n++; s[n] = $1 + 0; e[n] = $2 + 0 }
    END {
      for (i = 2; i <= n; i++) for (j = i; j > 1 && s[j] < s[j-1]; j--) {
        x = s[j]; s[j] = s[j-1]; s[j-1] = x; x = e[j]; e[j] = e[j-1]; e[j-1] = x }
      t = now
      for (i = 1; i <= n; i++) { if (s[i] - t >= 900) { print t, s[i]; exit } if (e[i] > t) t = e[i] }
    }' "$AGENDA" 2>/dev/null)
  [ -n "$gs" ] || return 0
  if [ "$gs" -eq "$now" ]; then
    printf '󰄬\tFree now until %s · %s\t\tg\n' "$(date -r "$ge" '+%-I:%M %p')" "$(dur $((ge - now)))"
  else
    printf '󰄬\tNext free %s–%s · %s\t\tg\n' "$(date -r "$gs" '+%-I:%M')" "$(date -r "$ge" '+%-I:%M')" "$(dur $((ge - gs)))"
  fi
}
{
  printf '󰃭\t%s · week %s\t%s\th\n' "$(date '+%A, %B %-d')" "$(date +%V)" "$outlook"
  [ "$status" = ok ] && free_row
  case "$status" in
    ok|no-calendars) ;;
    pending) printf '\tAllow Calendar access for sketchybar-events\t\ty\n' ;;
    *) printf '\tNo Calendar access — open Privacy settings\topen "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"\tx\n' ;;
  esac
  n=0 section=""
  # awk keeps empty fields (bash read would collapse an empty title/url)
  while IFS=$'\x1f' read -r start end title url; do
    [ -z "$start" ] && continue
    sec=TODAY; [ "$start" -gt "$today_end" ] && sec=TOMORROW
    [ "$sec" != "$section" ] && { section=$sec; printf '\t%s\t\ts\n' "$sec"; }
    when="$(date -r "$start" '+%-I:%M')–$(date -r "$end" '+%-I:%M %p')"
    style=r icon=󰃰
    if [ "$start" -le "$now" ]; then style=g; icon=󰤙; when="now · $(( (end - now + 59) / 60 ))m left"
    elif [ $((start - now)) -le 900 ]; then style=y; when="in $(( (start - now + 59) / 60 ))m"; fi
    click="$outlook"; [ -n "$url" ] && { click="open '$(join_url "$url")'"; icon=󰤙; }
    short="$title"; [ ${#short} -gt 44 ] && short="${short:0:43}…"
    printf '%s\t%-17s %s%s\t%s\t%s\n' "$icon" "$when" "$short" "${url:+   join ›}" "$click" "$style"
    n=$((n + 1)); [ $n -ge 9 ] && break
  done < <(awk -F'\t' -v now="$now" '$2 > now {print $1 "\x1f" $2 "\x1f" $3 "\x1f" $4}' "$AGENDA" 2>/dev/null)
  [ "$n" -eq 0 ] && [ "$status" = ok ] && printf '󰄬\tNo more meetings — enjoy the focus time\t\tg\n'
  [ "$status" = no-calendars ] && printf '\tNo calendars: add your work account in Internet Accounts\topen "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension"\ty\n'
  printf '󰃭\tOpen calendar\t%s\ta\n' "$outlook"
} | fill_popup "$NAME" 14
