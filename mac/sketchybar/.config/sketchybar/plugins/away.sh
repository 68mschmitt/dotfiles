#!/bin/bash
# While you were away (packet 05 #40, D6): a card on the date item after >= AWAY_MIN
# (focus_rules.sh) of system sleep or screen lock. barsd spawns it 4 s after the wake or the
# unlock (NAME=barsd.events SENDER=away SLEPT=<start> WOKE=<end> FOCUS_END=1 when it held back a
# block's digest; barsd spawns nothing else here);
# `away.sh show` (a click on the held pill, focus.sh) opens one that had to wait.
# Rows, with the catch-up and digest conventions (lib.sh "Cards"):
#   meetings: one red row per agenda.tsv event that started in the gap (click = join), else
#     "No meetings missed · next: <title> at <h:mm>" (the next one today, if any);
#   the focus block (focus.done) whose digest barsd held back, or that ended in the gap:
#     "… · N held", click = that digest;
#   GitHub: gh_events from gh.sleep.json (barsd's copy at the start) to gh.json, only when gh.json
#     was rewritten since (gh.sh refetches on wake; older data is left out): review requests in
#     one row, a row per CI change;
#   notifications.tsv rows delivered since SLEPT: a row per app, top 4 by count, snoozed apps
#     skipped;
#   "+ k more", then "Open each · Dismiss" (missed meetings are not in "each": no surprise joins).
# It closes SHOW s after opening (paused while hovered). In a call: no card (catchup.sh has the
# held rows). Another popup open (a toast card gives way): the held pill reads "Away · <gap>"
# (away.pending = slept⇥woke⇥focus_end) and a click opens the card.
source "$HOME/.config/sketchybar/plugins/lib.sh"
PENDING="$STATE_DIR/away.pending" SNAP="$STATE_DIR/gh.sleep.json" MAX=10 SHOW=60
PLUGINS="$HOME/.config/sketchybar/plugins"
read -r NOW off <<< "$(date '+%s %z')"
if [ "$1" = show ]; then
  [ -f "$PENDING" ] && IFS=$'\t' read -r SLEPT WOKE FOCUS_END < "$PENDING"; rm -f "$PENDING"; mode=toggle
elif [ "$SENDER" = away ]; then mode=on
else exit 0; fi
WOKE=${WOKE:-$NOW}
[[ $SLEPT =~ ^[0-9]+$ && $WOKE =~ ^[0-9]+$ ]] && [ "$WOKE" -gt "$SLEPT" ] || exit 0
card_dur gap $((WOKE - SLEPT))

if [ "$mode" = on ]; then
  in_call && exit 0
  p="$(popup_current)"
  if [ -n "$p" ] && [ "$p" != toast ] && [ "$p" != date ]; then
    printf '%s\t%s\t%s\n' "$SLEPT" "$WOKE" "$FOCUS_END" > "$PENDING"
    sketchybar $(anim) --set held drawing=on label="Away · $gap"
    "$BAR_NOTIFY" squeeze   # wider pill: barsd re-checks the room
    exit 0
  fi
  rm -f "$PENDING"
fi

body=() all="" q1="“" q2="”"
add() { body+=("$1"$'\t'"$2"$'\t'"$3"$'\t'"$4"); }   # icon label click style

# meetings (agenda.tsv: start⇥end⇥title⇥url); h:mm in local time from the %z offset, no fork
offs=$(( 10#${off:1:2} * 3600 + 10#${off:3:2} * 60 )); [ "${off:0:1}" = - ] && offs=$((-offs))
missed=0
while IFS=$'\x1f' read -r kind t at u; do
  fit t 40
  if [ "$kind" = x ]; then
    missed=1 c=""; [ -n "$u" ] && c="open \"$(join_url "$u")\""
    add 󰃰 "Missed: $q1$t$q2 at $at" "$c" x
  elif [ $missed = 0 ]; then add 󰃰 "No meetings missed · next: $t at $at" "" g; missed=2
  fi
done < <(awk -F'\t' -v s="$SLEPT" -v n="$NOW" -v off="$offs" '
  function hm(t,  l, h) { l = t + off; h = int((l % 86400) / 3600) % 12
                          return (h ? h : 12) ":" sprintf("%02d", int((l % 3600) / 60)) }
  BEGIN { OFS = "\x1f"; eod = n - (n + off) % 86400 + 86400 }
  $2 - $1 >= 72000 { next }   # all-day
  $1 >= s + 0 && $1 <= n + 0 { print "x", $3, hm($1), $4; next }
  $1 > n + 0 && $1 < eod && (!nx || $1 < nx) { nx = $1; nt = $3 }
  END { if (nx) print "n", nt, hm(nx) }' "$STATE_DIR/agenda.tsv" 2>/dev/null)
[ $missed = 0 ] && add 󰃰 "No meetings missed" "" g

# a focus block that ended while away (focus.done = start⇥end⇥source)
if [ -f "$STATE_DIR/focus.done" ] && IFS=$'\t' read -r ds de dsrc < "$STATE_DIR/focus.done" &&
   [[ $ds =~ ^[0-9]+$ && $de =~ ^[0-9]+$ ]] && [ "$de" -le $((NOW + 5)) ] &&
   { [ -n "$FOCUS_END" ] || [ "$de" -ge "$SLEPT" ]; }; then
  hn=$(awk -F'\t' -v f="$ds" -v t="$de" '$5 >= f + 0 && $5 <= t + 0 { n++ } END { print n + 0 }' \
         "$STATE_DIR/held.tsv" 2>/dev/null)
  w="Focus block" i=󰗠; [ "$dsrc" = macos ] && w="macOS Focus" i=󰖔   # (barsd follows a macOS Focus too)
  if [ "${hn:-0}" -gt 0 ]; then add $i "$w ended while away · $hn held" "$PLUGINS/focus.sh digest" r
  else add $i "$w ended while away · nothing held" "" m; fi
fi

# GitHub: what changed since the snapshot (only when gh.json was rewritten after it)
nrev=0 revs="" rclk="" ricon="" ci=()
if [ -f "$SNAP" ] && [ "$STATE_DIR/gh.json" -nt "$SNAP" ]; then
  while IFS=$'\x1f' read -r t b u; do
    [ -n "$t" ] || continue
    card_gh "$t" "$b"; all+="${all:+; }open $u"
    if [ "$st" = y ]; then   # review requests: one row, above the CI rows
      nrev=$((nrev + 1)) ricon=$icon rclk+="${rclk:+; }open $u"
      [ $nrev = 1 ] && rone="${label#Review requested · }"; revs+="${revs:+, }${t#Review requested · }"
    else ci+=("$icon"$'\t'"$label"$'\t'"open $u"$'\t'"$st"); fi
  done < <(gh_events "$SNAP" "$STATE_DIR/gh.json")
  if [ $nrev = 1 ]; then add "$ricon" "1 new review request · $rone" "$rclk" y
  elif [ $nrev -gt 1 ]; then label="$nrev new review requests · $revs"; fit label 72; add "$ricon" "$label" "$rclk" y; fi
  [ ${#ci[@]} -gt 0 ] && body+=("${ci[@]}")
fi

# notifications delivered since SLEPT, per app (names from appnames.tsv, else app_name)
an="$STATE_DIR/appnames.tsv" files=("$STATE_DIR/notifications.tsv") apps=0
[ -f "$an" ] && files=("$an" "${files[@]}")
source "$PLUGINS/icon_map.sh"
while IFS=$'\x1f' read -r bid name n; do
  [ $apps -ge 4 ] && break
  [ -n "$name" ] || name="$(app_name "$bid")"
  snoozed "$name" && continue
  apps=$((apps + 1))
  __icon_map "$name"; icon="$icon_result" st=r@; [ "$icon" = ":default:" ] && icon=󰍡 st=r
  all+="${all:+; }open -a \"$name\""
  add "$icon" "${name#Microsoft } · $n new" "open -a \"$name\"" "$st"
done < <(awk -F'\t' -v an="$an" -v s="$SLEPT" -v n="$NOW" '
  BEGIN { OFS = "\x1f" }
  FILENAME == an { nm[$1] = $2; next }
  $2 >= s + 0 && $2 <= n + 5 { if (!($1 in c)) o[++k] = $1; c[$1]++ }   # (calendar alerts: future)
  END {
    for (i = 2; i <= k; i++) { x = o[i]; for (j = i - 1; j > 0 && c[o[j]] < c[x]; j--) o[j + 1] = o[j]; o[j + 1] = x }
    for (i = 1; i <= k; i++) print o[i], nm[o[i]], c[o[i]] }' "${files[@]}" 2>/dev/null)

room=$((MAX - 2)); [ ${#body[@]} -gt $room ] && room=$((room - 1))   # last slot: "+ k more"
{ printf '󰋚\tWhile you were away · %s\t\th\n' "$gap"
  for ((i = 0; i < ${#body[@]} && i < room; i++)); do printf '%s\n' "${body[$i]}"; done
  [ ${#body[@]} -gt $room ] && printf '\t+ %d more\t\tm\n' $((${#body[@]} - room))
  card_end "$all"
} | fill_popup date $MAX $mode
[ "$(popup_current)" = date ] || exit 0
if [ "$mode" = on ]; then "$BAR_NOTIFY" arm ITEM=date DELAY=$SHOW
else   # opened from the pill: it goes back to the focus count, or away
  if in_focus && n=$(held_count "$FOCUS_START") && [ "$n" -gt 0 ]; then sketchybar --set held label="$n held"
  else sketchybar $(anim) --set held drawing=off; fi
fi
exit 0
