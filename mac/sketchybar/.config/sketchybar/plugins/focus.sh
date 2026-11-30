#!/bin/bash
# Focus blocks (packet 05), routed from the clock. Bar-only (05 D5): a block never
# turns on a macOS Focus. barsd owns the clock: it draws the ring and the minutes
# left on its minute timer, runs the end timer, writes focus.done, shows "· done"
# for 60 s and spawns this script with SENDER=focus_end.
#   click on the clock: left = the focus menu, right = the agenda (05 D1; the date
#   item and the menu's last row open it too)
#   focus.sh start <min> | extend <min> | stop | held (the held list) | digest (the last block's)
#   the `held` pill (toast.sh shows "N held" while toasts are held): a click opens the held
#   list; it comes back after a reload.
# Digest (05 #37): at the end (SENDER=focus_end) the clock popup lists what the block held, if
# no other popup is open (it closes SHOW s later, paused while hovered); else the pill reads
# "Focus done · N" and a click opens it. Nothing held: no card. During a call (05 D8) no card
# either: focus.digest_pending (start⇥end) makes catchup.sh's card cover the block too.
# A block that ends while away (asleep or locked: barsd passes AWAY=1) is a row on the away
# card (away.sh) instead.
# A macOS Focus (05 #41): barsd writes focus with source macos while one is on (moon, toasts
# held) and ends it like a block when it turns off: same digest. A manual block wins.
# State: $STATE_DIR/focus = start⇥end⇥source (manual; macos = a macOS Focus, end 0);
# focus.done (barsd) = the last finished block, same format.
source "$HOME/.config/sketchybar/plugins/lib.sh"
handle_hover && exit 0
FOCUS="$STATE_DIR/focus" DONE="$STATE_DIR/focus.done" PENDING="$STATE_DIR/focus.digest_pending"
PLUGINS="$HOME/.config/sketchybar/plugins" MAX=16 SHOW=60

start="" end="" src="" ROWS=() HN=0
[ -f "$FOCUS" ] && IFS=$'\t' read -r start end src < "$FOCUS"
read -r now H M S <<< "$(date '+%s %H %M %S')"
running() { [ "$src" = manual ] && [[ $start =~ ^[0-9]+$ && $end =~ ^[0-9]+$ ]] && [ "$end" -gt "$now" ]; }
write_focus() { # start end: atomic for barsd, then tell it
  printf '%s\t%s\tmanual\n' "$1" "$2" > "$FOCUS.tmp" && mv -f "$FOCUS.tmp" "$FOCUS"
  "$BAR_NOTIFY" focus
}

# hm <var> <epoch>: local "h:mm AM" of a time within a day of now, no fork
hm() {
  local m=$(( ((10#$H * 3600 + 10#$M * 60 + 10#$S + $2 - now) % 86400 + 86400) % 86400 / 60 )) ap=AM
  [ $m -ge 720 ] && ap=PM
  printf -v "$1" '%d:%02d %s' $(( (m / 60 + 11) % 12 + 1 )) $((m % 60)) "$ap"
}

menu() {
  local t n held vip v apps b i l
  if running; then
    hm t "$end"
    printf '󰓾\tFocus · %dm left · until %s\t\th\n' $(( (end - now + 59) / 60 )) "$t"
    held=$(held_count "$start"); t=""; [ "${held:-0}" -gt 0 ] && t="+$PLUGINS/focus.sh held"
    printf '󰂛\t%s held so far\t%s\tr\n' "${held:-0}" "$t"
    printf '󰐕\t+15 min\t%s extend 15\ta\n' "$PLUGINS/focus.sh"
    printf '󰓛\tEnd now\t+%s stop\ta\n' "$PLUGINS/focus.sh"   # +: the digest takes the popup over
  elif [ "$src" = macos ] && [[ $start =~ ^[0-9]+$ ]]; then   # barsd follows it: no lengths, no End
    hm t "$start"                                              # (the bar never sets a Focus, 05 D5)
    printf '󰖔\tmacOS Focus · since %s\t\th\n' "$t"
    held=$(held_count "$start"); t=""; [ "${held:-0}" -gt 0 ] && t="+$PLUGINS/focus.sh held"
    printf '󰂛\t%s held so far\t%s\tr\n' "${held:-0}" "$t"
    printf '󰗠\tThe digest shows when it turns off\t\tm\n'
  else
    printf '󰓾\tFocus block\t\th\n'
    for n in 25 50 90; do
      hm t $((now + n * 60))
      printf '󰔛\t%d min   until %s\t%s start %d\tr\n' $n "$t" "$PLUGINS/focus.sh" $n
    done
  fi
  # exactly what toast.sh lets through (focus_rules.sh); the Join card isn't a toast (packet 01)
  printf '\tSTILL GETS THROUGH\t\ts\n'
  printf '󰃰\tMeetings: the Join card, a minute before\t\tg\n'
  focus_rules
  for i in "${!FOCUS_PASS_TITLE_PREFIXES[@]}"; do   # a label is "<icon> <text>"
    l="${FOCUS_PASS_LABELS[i]}"; [ -n "$l" ] || l="󰅖 Toasts starting ${FOCUS_PASS_TITLE_PREFIXES[i]}"
    printf '%s\t%s\t\tg\n' "${l%% *}" "${l#* }"
  done
  for v in "${FOCUS_VIP[@]}"; do [ -n "$v" ] && vip+="${vip:+, }$v"; done
  if [ -n "$vip" ] && [ ${#FOCUS_VIP_APPS[@]} -gt 0 ]; then   # omitted while the list is empty
    for b in "${FOCUS_VIP_APPS[@]}"; do apps+="${apps:+ or }$(app_name "$b")"; done
    printf '󰍡\tDirect messages from %s in %s\t\tg\n' "$vip" "$apps"
  fi
  # only while barsd can follow it (focus_sync = watch, or watch (sketchybar-events) when the agent
  # sends it; else it says why, e.g. no Full Disk Access)
  t=""; [ -f "$STATE_DIR/focus_sync" ] && read -r t < "$STATE_DIR/focus_sync"
  [[ $t == watch* ]] && printf '󰖔\tSame rules when a macOS Focus is on\t\tm\n'
  printf '󰃭\tAgenda\tNAME=date SENDER=mouse.clicked %s\ta\n' "$PLUGINS/agenda.sh"
}

# gather <from> <to>: held.tsv rows logged in from..to -> HN (count) and ROWS (\x1f-separated;
# IFS=tab would collapse empty fields): "n⇥N⇥rows needed", then per app by count (ties: first
# arrival) "s⇥app⇥APP · n⇥rows⇥n" and its newest two "r⇥app⇥title⇥body⇥click⇥k more",
# then "o⇥click" per distinct click.
gather() {
  local l; ROWS=() HN=0
  while IFS= read -r l; do ROWS+=("$l"); done < <(awk -F'\t' -v f="$1" -v t="$2" '
    BEGIN { OFS = "\x1f" }   # (not "\x1f1": awk reads every hex digit after \x)
    $5 >= f + 0 && $5 <= t + 0 {
      N++; a = $1; if (!(a in n)) o[++k] = a
      n[a]++; T[a, n[a]] = $2; B[a, n[a]] = $3; C[a, n[a]] = $4
      if ($4 != "" && !($4 in seen)) { seen[$4]; clk[++m] = $4 } }
    END {
      for (i = 2; i <= k; i++) { x = o[i]; for (j = i - 1; j > 0 && n[o[j]] < n[x]; j--) o[j + 1] = o[j]; o[j + 1] = x }
      for (i = 1; i <= k; i++) { c = n[o[i]]; need += 1 + (c < 2 ? c : 2) }
      print "n", N + 0, need + 0
      for (i = 1; i <= k; i++) {
        a = o[i]; c = n[a]; s = c < 2 ? c : 2; nm = a; sub(/^Microsoft /, "", nm)
        print "s", a, toupper(nm) " · " c, s, c
        for (q = 0; q < s; q++) print "r", a, T[a, c - q], B[a, c - q], C[a, c - q], (q == s - 1 ? c - s : 0) }
      for (i = 1; i <= m; i++) print "o", clk[i] }' "$STATE_DIR/held.tsv" 2>/dev/null)
  [ ${#ROWS[@]} -gt 0 ] && IFS=$'\x1f' read -r _ HN _ <<< "${ROWS[0]}"
  HN=${HN:-0}
}

# render <icon> <header>: ROWS as popup rows (header, sections, rows, "+ k more", then
# "Open each · Dismiss": click = every target, ⌥-click = dismiss, as on the catch-up card)
render() {
  local r kind app t b c k label icon st need room i=0 more=0 full="" all="" q1="“" q2="”"
  IFS=$'\x1f' read -r _ _ need <<< "${ROWS[0]}"
  room=$((MAX - 2)); [ "${need:-0}" -gt $room ] && room=$((room - 1))   # last slot: "+ k more"
  source "$PLUGINS/icon_map.sh"
  printf '%s\t%s\t\th\n' "$1" "$2"
  for r in "${ROWS[@]:1}"; do
    IFS=$'\x1f' read -r kind app t b c k <<< "$r"
    case "$kind" in
      s) # whole groups only (section + its rows), in count order, while they fit
         [ -z "$full" ] && [ $((i + 1 + b)) -le $room ] || { full=1; more=$((more + c)); continue; }
         i=$((i + 1)); printf '\t%s\t\ts\n' "$t" ;;
      r) [ -n "$full" ] && continue
         i=$((i + 1))
         if [ "$app" = GitHub ]; then card_gh "$t" "$b"   # gh.sh: "Review requested · repo #1 · @who"
         else
           __icon_map "$app"; icon="$icon_result" st=r@; [ "$icon" = ":default:" ] && icon=󰍡 st=r
           # (no multibyte text inside ${v:+…}: bash mangles it in UTF-8 locales)
           label="$t"; if [ -n "$b" ]; then [ -n "$t" ] && label+=" — "; label+="$q1$b$q2"; fi
           [ -n "$label" ] || label="$app"
         fi
         fit label 60; [ "${k:-0}" -gt 0 ] && label+="  (+$k)"
         printf '%s\t%s\t%s\t%s\n' "$icon" "$label" "$c" "$st" ;;
      o) all+="${all:+; }$app" ;;
    esac
  done
  [ $more -gt 0 ] && printf '\t+ %d more\t\tm\n' $more
  card_end "$all"
}

# the last finished block or macOS Focus window (focus.done) -> ds de dsrc, false when there is none
done_block() { ds="" de="" dsrc=""; [ -f "$DONE" ] && IFS=$'\t' read -r ds de dsrc < "$DONE"; [[ $ds =~ ^[0-9]+$ && $de =~ ^[0-9]+$ ]]; }
show_digest() { # mode: the finished block's digest (after gather "$ds" "$de") on the clock popup
  local d; card_dur d $((de - ds))
  if [ "$dsrc" = macos ]; then render 󰖔 "macOS Focus off · $d · $HN held"
  else render 󰗠 "Focus done · $d · $HN held"; fi | fill_popup clock $MAX "$1"
}
hide_pill() { in_focus || sketchybar $(anim) --set held drawing=off; }   # a new block keeps its own

case "$1" in
  start) [[ $2 =~ ^[0-9]+$ ]] && [ "$2" -gt 0 ] || exit 1
         write_focus "$now" $((now + $2 * 60)); sketchybar --set held drawing=off   # counts restart
         [ "$(popup_current)" = clock ] && popup_close clock ;;
  extend) [[ $2 =~ ^[0-9]+$ ]] && running || exit 0
          write_focus "$start" $((end + $2 * 60)) ;;
  stop) running || exit 0
        n=$(held_count "$start")
        write_focus "$start" "$now"   # barsd ends it at once (focus.done, "· done", focus_end)
        # from the menu ("+" click: still open) the digest replaces it; with nothing to show, close it
        { in_call || [ "${n:-0}" -eq 0 ]; } && [ "$(popup_current)" = clock ] && popup_close clock ;;
  held) in_focus || exit 0   # the menu's "N held so far" row: the popup is open
        gather "$FOCUS_START" "$now"; render 󰂛 "Held so far · $HN" | fill_popup clock $MAX keep ;;
  digest) done_block || exit 0   # on request (e.g. a card row): open it whatever is showing
          gather "$ds" "$de"; [ "$HN" -gt 0 ] || exit 0
          show_digest on; hide_pill ;;
  *) case "$SENDER" in
       mouse.clicked)
         [ "$BUTTON" = right ] && [ "$NAME" = clock ] && NAME=date exec "$PLUGINS/agenda.sh"
         if [ "$NAME" = held ]; then   # the pill: the held list, or the digest once the block is done
           # "Away · <gap>": the away card that waited for a free popup (away.sh, away.pending)
           [ -f "$STATE_DIR/away.pending" ] &&
             [[ $(sketchybar --query held | jq -r .label.value) == "Away · "* ]] && exec "$PLUGINS/away.sh" show
           if in_focus; then
             gather "$FOCUS_START" "$now"; render 󰂛 "Held so far · $HN" | fill_popup clock $MAX toggle; exit 0
           elif done_block && gather "$ds" "$de" && [ "$HN" -gt 0 ]; then
             show_digest toggle; [ "$(popup_current)" = clock ] && hide_pill; exit 0
           fi
         fi
         menu | fill_popup clock 12 toggle ;;
       focus_end)
         done_block && gather "$ds" "$de"
         if [ "$HN" -eq 0 ]; then hide_pill
         elif in_call; then   # one merged card after the call (05 D8): catchup.sh starts at ds
           p=""; [ -f "$PENDING" ] && IFS=$'\t' read -r p _ < "$PENDING"
           [[ $p =~ ^[0-9]+$ ]] && [ "$p" -lt "$ds" ] && ds=$p   # an earlier block in the same call
           printf '%s\t%s\n' "$ds" "$de" > "$PENDING"; hide_pill
         elif [ -n "$AWAY" ]; then   # ended while asleep or locked (barsd): the away card's row opens
           hide_pill                 # it, or barsd re-runs this without AWAY after a short away
         elif p="$(popup_current)"; [ -z "$p" ] || [ "$p" = clock ]; then   # the clock's own menu gives way
           show_digest on; "$BAR_NOTIFY" arm ITEM=clock DELAY=$SHOW; hide_pill
         else
           sketchybar $(anim) --set held drawing=on label="Focus done · $HN"
           "$BAR_NOTIFY" squeeze   # wider pill: barsd re-checks the room (main.swift "Squeeze")
         fi ;;
       forced) [ "$NAME" = held ] && in_focus && n=$(held_count "$FOCUS_START") && [ "$n" -gt 0 ] &&
                 sketchybar --set held drawing=on label="$n held" ;;   # reload: the pill comes back
     esac ;;            # other senders do nothing
esac
exit 0
