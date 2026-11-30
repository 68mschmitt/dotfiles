#!/bin/bash
# New-notification toast: a pill in the bar plus a small card popup under it
# (app, time, title, body, actions) for a few seconds. Sources:
#   - notifications_update (sketchybar-notifications mirrors Notification Center)
#   - `toast.sh post <app> <title> <body> <click> [icon-app] [bundle-id]` (e.g. gh.sh, 5 args)
# The card only opens when no other popup is open (otherwise just the pill).
# Stack (packet 05 #39): a toast that arrives while the card is showing joins it
# (toast_stack.tsv = app⇥title⇥body⇥click⇥icon-app⇥epoch, newest first, cap 5, mode 600;
# toast_stack.pos = the index shown). The header reads "<App> · now · i of N"; Next / Previous
# (`toast.sh stack next|prev`, "+" clicks) page through it and the pill follows the card. A burst
# of notifications goes onto the stack one by one, oldest first (no "+N" suffix any more).
# Call mode (lib.sh in_call): no card and no title, only "<app> · N new"; each toast goes to
# held.tsv (held_log) for the catch-up card.
# Focus block (lib.sh in_focus, packet 05): no card and no toast pill either; each toast goes
# to held.tsv and the `held` pill counts them ("N held" since the block started). Focus wins
# over a call for the pill; the catch-up card still lists them (it reads held.tsv by time).
# Snoozed app (badges.sh snooze, snooze.tsv mode hide, until in the future; packet 05 #38): held.tsv
# only, no card and no pill, before any of the rules below. The card's "Snooze <App> 1h" row sets it.
# Break-through (focus_rules.sh, lib.sh focus_pass): CI failures and VIP DMs get a normal card
# (onto the stack) during focus, checked per notification; in a call, call mode wins (held, the
# call pill only). Held toasts never join the stack.
# barsd hides both after SHOW seconds (re-armed on each Next/Previous), pauses while hovered,
# 2s after leaving. The pill's label.max_chars is barsd's (squeeze rung 5): never set it here.
# Click on the pill = recent notifications across apps.
source "$HOME/.config/sketchybar/plugins/lib.sh"
source "$HOME/.config/sketchybar/plugins/icon_map.sh"
NOTIFS="$STATE_DIR/notifications.tsv"
LAST="$STATE_DIR/toast_last"
STACK="$STATE_DIR/toast_stack.tsv"
POS="$STATE_DIR/toast_stack.pos"
SELF="$HOME/.config/sketchybar/plugins/toast.sh"
SHOW=6 CAP=5

wrap() { # wrap text into lines of ~52 chars (max 2), "…" if longer
  awk -v w=52 '{ s = $0; n = 0
    while (length(s) > 0 && n < 2) {
      if (length(s) <= w) { print s; s = ""; break }
      cut = w; while (cut > 20 && substr(s, cut, 1) != " ") cut--
      line = substr(s, 1, cut); s = substr(s, cut + 1); sub(/^ +/, "", s); n++
      if (n == 2 && length(s) > 0) line = substr(line, 1, w - 1) "…"
      print line } }'
}

held_pill() { # app [icon-app]: N = the app's held.tsv rows since the call started
  local start=0 n
  IFS=$'\t' read -r start _ 2>/dev/null < "$STATE_DIR/call"
  n=$(awk -F'\t' -v a="$1" -v s="${start:-0}" '$1 == a && $5 >= s + 0 { n++ } END { print n + 0 }' \
        "$STATE_DIR/held.tsv" 2>/dev/null)
  __icon_map "${2:-$1}"
  sketchybar $(anim) --set toast drawing=on icon="$icon_result" label="$1 · ${n:-1} new"
  "$BAR_NOTIFY" arm ITEM=toast DELAY=$SHOW
}

focus_pill() { # after held_log during focus: the `held` pill, N = held.tsv rows since the start
  sketchybar $(anim) --set held drawing=on label="$(held_count "$FOCUS_START") held"
  "$BAR_NOTIFY" squeeze   # barsd re-checks the room (main.swift "Squeeze")
}

# snoozed <app>: its badge is snoozed (hide) and the time hasn't run out (no fork; barsd drops
# the line early when the badge count grows, which ends the hold too)
snoozed() {
  local a m u
  [ -f "$STATE_DIR/snooze.tsv" ] || return 1
  while IFS=$'\t' read -r a m u; do   # tabs collapse in read: the count may still be empty
    u="${u##*$'\t'}"
    [ "$a" = "$1" ] && [ "$m" = hide ] && [[ $u =~ ^[0-9]+$ ]] && [ "$u" -gt "$NOW" ] && return 0
  done < "$STATE_DIR/snooze.tsv"
  return 1
}

# quiet <title> [bundle-id] -> QUIET: focus = held for the digest; call = held, call mode wins
# even for a break-through (05 #36); empty = a normal card. FOCUS_START is set below (in_focus).
quiet() {
  QUIET=""
  if [ -n "$FOCUS_START" ] && ! focus_pass "$1" "$2"; then QUIET=focus; elif in_call; then QUIET=call; fi
}

# push <app> <title> <body> <click> <icon-app>: newest first onto the stack the card is showing
# (cap 5), else a new stack of 1. Later pushes of the same run join the first one's stack (JOIN).
push() {
  local a=("$1" "$2" "$3" "$4" "$5") i l keep=()
  for i in 0 1 2 3 4; do a[i]="${a[i]//$'\t'/ }"; a[i]="${a[i]//$'\n'/ }"; done
  [ -z "$JOIN" ] && [ "$(popup_current)" = toast ] && [ -f "$POS" ] && JOIN=1
  if [ -n "$JOIN" ] && [ -f "$STACK" ]; then
    while [ ${#keep[@]} -lt $((CAP - 1)) ] && IFS= read -r l; do keep+=("$l"); done < "$STACK"
  fi
  JOIN=1
  [ -f "$STACK" ] || { : > "$STACK"; chmod 600 "$STACK"; }
  { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${a[@]}" "$NOW"
    [ ${#keep[@]} -gt 0 ] && printf '%s\n' "${keep[@]}"; } > "$STACK"
  echo 1 > "$POS"
}

# load <i>: N = stack size; APP TITLE BODY CLICK IAPP WHEN of the i-th toast (1 = newest)
load() {
  local l sel=""
  N=0; [ -f "$STACK" ] || return 1
  while IFS= read -r l; do N=$((N + 1)); [ "$N" -eq "$1" ] && sel="$l"; done < "$STACK"
  [ -n "$sel" ] || return 1
  IFS=$'\x1f' read -r APP TITLE BODY CLICK IAPP WHEN <<< "${sel//$'\t'/$'\x1f'}"
}

pill() { # the toast pill shows the loaded toast
  local short="$TITLE"; [ ${#short} -gt 40 ] && short="${short:0:39}…"
  __icon_map "${IAPP:-$APP}"
  sketchybar $(anim) --set toast drawing=on icon="$icon_result" label="$APP · $short"
}

rows() { # <i>: the card rows for the loaded toast (fill_popup toast 10 …)
  local s=$((NOW - ${WHEN:-$NOW})) age hdr l
  if [ $s -lt 60 ]; then age=now; elif [ $s -lt 3600 ]; then age="$((s / 60))m"; else age="$((s / 3600))h"; fi
  hdr="$APP · $age"; [ "$N" -gt 1 ] && hdr="$hdr · $1 of $N"
  printf '󰂚\t%s\t%s\th\n' "$hdr" "$CLICK"
  printf '\t%s\t%s\tr\n' "$TITLE" "$CLICK"
  [ -n "$BODY" ] && printf '%s\n' "$BODY" | wrap | while IFS= read -r l; do printf '\t%s\t%s\tm\n' "$l" "$CLICK"; done
  [ "$1" -lt "$N" ] && printf '󰁔\tNext\t+%s stack next\ta\n' "$SELF"
  [ "$1" -gt 1 ] && printf '󰁍\tPrevious\t+%s stack prev\ta\n' "$SELF"
  [ -n "$CLICK" ] && printf '󰏌\tOpen\t%s\ta\n' "$CLICK"
  printf '󰒲\tSnooze %s 1h\t%s snooze "%s" hide 3600\ta\n' "$APP" "$HOME/.config/sketchybar/plugins/badges.sh" "${APP//[\"\$\`\\]/}"
  printf '󰅖\tDismiss\t%s stack dismiss\ta\n' "$SELF"
}

show_new() { # after the pushes: the pill, and the card at 1 of N when no other popup is open
  load 1 || return 0
  pill
  local open; open="$(popup_current)"
  if [ -z "$open" ] || [ "$open" = toast ]; then rows 1 | SENDER=post fill_popup toast 10 on; fi
  "$BAR_NOTIFY" arm ITEM=toast DELAY=$SHOW
}

post() { # app title body click [icon-app] [bundle-id]
  local app="$1" title="$2" body="$3" click="$4" iapp="${5:-$1}"
  if snoozed "$app"; then held_log "$app" "$title" "$body" "$click"; return; fi
  quiet "$title" "$6"
  if [ -n "$QUIET" ]; then
    held_log "$app" "$title" "$body" "$click"
    [ -n "$FOCUS_START" ] && focus_pill   # its count has this one too
    [ "$QUIET" = call ] && held_pill "$app" "$iapp"
    return
  fi
  push "$app" "$title" "$body" "$click" "$iapp"
  show_new
}

NOW=$(date +%s)
# delivered notifications only (calendar alerts are stored with future dates)
delivered() { awk -F'\t' -v now="$NOW" '$2 <= now + 5' "$NOTIFS" 2>/dev/null; }

if [ "$1" = stack ]; then   # card row clicks: next | prev (the popup stays open) | dismiss
  case "$2" in
    next|prev)
      [ "$(popup_current)" = toast ] || exit 0
      i=1; [ -f "$POS" ] && read -r i < "$POS"; [[ $i =~ ^[0-9]+$ ]] || i=1
      if [ "$2" = next ]; then i=$((i + 1)); else i=$((i - 1)); fi
      load "$i" || exit 0
      echo "$i" > "$POS"
      pill
      rows "$i" | fill_popup toast 10 keep
      "$BAR_NOTIFY" arm ITEM=toast DELAY=$SHOW ;;
    dismiss) rm -f "$STACK" "$POS"; sketchybar $(anim) --set toast drawing=off ;;
  esac
  exit 0
fi

[ "$1" = post ] && SENDER=post
case "$SENDER" in
  post) ;;
  mouse.clicked)
    rm -f "$POS"   # the popup becomes the list: a toast now starts a new stack
    {
      printf '󰂚\tRecent notifications\topen "x-apple.systempreferences:com.apple.Notifications-Settings.extension"\th\n'
      delivered | head -8 | awk -F'\t' -v now="$NOW" '{
          s = now - $2; t = (s < 60) ? "now" : (s < 3600) ? int(s / 60) "m" : (s < 86400) ? int(s / 3600) "h" : int(s / 86400) "d"
          text = $3; if ($5 != "") text = text " — " $5
          if (length(text) > 48) text = substr(text, 1, 47) "…"
          print $1 "\t" t "\t" text }' |
        while IFS=$'\t' read -r b t text; do
          app="$(app_name "$b")"
          printf '󰍡\t%s · %s  %s\topen -a "%s"\tr\n' "$app" "$t" "$text" "$app"
        done
      printf '󰅖\tDismiss\tsketchybar --set toast drawing=off\ta\n'
    } | fill_popup toast 10 toggle
    exit 0 ;;
  notifications_update|forced) ;;
  *) exit 0 ;;
esac
FOCUS_START=""; in_focus; focus_rules

if [ "$SENDER" = post ] || [ "$1" = post ]; then
  shift; post "$@"; exit 0
fi

newest="$(delivered | head -1)"
[ -n "$newest" ] || exit 0
IFS=$'\t' read -r b when _ <<< "$newest"
key="$(printf '%s' "$newest" | cksum | cut -d' ' -f1)"
last_when="$(cut -d' ' -f1 "$LAST" 2>/dev/null)"; last_key="$(cut -d' ' -f2 "$LAST" 2>/dev/null)"
echo "$when $key" > "$LAST"
# first run (no state) or nothing new: just remember, don't toast old stuff
[ "$SENDER" = forced ] || [ -z "$last_when" ] || [ "$key" = "$last_key" ] && exit 0
[ "$when" -lt "${last_when:-0}" ] && exit 0
[ $((NOW - when)) -gt 120 ] && exit 0

# each new one since last_when, oldest first: held (focus or call; a break-through passes in
# focus), else onto the stack (rows older than 120 s only count as held); one card at the end
held="" callapp="" pushed=""
while IFS=$'\x1f' read -r nw nb nt ns nbody; do
  na="$(app_name "$nb")"; [ -n "$ns" ] && nt="$nt · $ns"
  if snoozed "$na"; then held_log "$na" "$nt" "$nbody" "open -a \"$na\""; continue; fi
  quiet "$nt" "$nb"
  if [ -n "$QUIET" ]; then
    held_log "$na" "$nt" "$nbody" "open -a \"$na\""; held=1
    [ "$QUIET" = call ] && callapp="$na"   # the call pill names the newest one's app
  elif [ $((NOW - nw)) -le 120 ]; then
    push "$na" "$nt" "$nbody" "open -a \"$na\"" "$na"; pushed=1
  fi
done < <(delivered | awk -F'\t' -v t="$last_when" '$2 > t { r[++n] = $2 "\x1f" $1 "\x1f" $3 "\x1f" $4 "\x1f" $5 }
                                                   END { while (n) print r[n--] }')
[ -n "$held" ] && [ -n "$FOCUS_START" ] && focus_pill
[ -n "$callapp" ] && held_pill "$callapp"
[ -n "$pushed" ] && show_new
exit 0
