#!/bin/bash
# Catch-up card after a call: what waited in held.tsv (lib.sh held_log), on the meeting item.
#   catchup.sh <start> <end> [title]   (av.sh call_off, after the 30 s off-debounce)
# Rows: held.tsv rows logged at or after <start> (only holding writes there), one per app in order
# of first arrival (count + the oldest one's title and body, click = its click); GitHub rows (gh.sh
# announce) one per event. Last row: click = open every target, ⌥-click = dismiss.
# Header title: the agenda event that overlapped start..end the most, else [title], else "the call".
# No held rows: no card. It closes SHOW s after opening (paused while hovered, like every popup).
# A focus block (packet 05) that ended during the call left focus.digest_pending (start⇥end): one
# merged card (05 D8), listing from the block's start, header "… · focus block".
source "$HOME/.config/sketchybar/plugins/lib.sh"
HELD="$STATE_DIR/held.tsv" CARD="$STATE_DIR/meeting_card" MAX=8 SHOW=30
start="$1" end="$2" title="$3"
[[ $start =~ ^[0-9]+$ && $end =~ ^[0-9]+$ ]] || exit 0
from="$start" fb="" PENDING="$STATE_DIR/focus.digest_pending"
if [ -f "$PENDING" ]; then   # consumed either way; one that ended before this call is stale
  IFS=$'\t' read -r ps pe < "$PENDING"; rm -f "$PENDING"
  [[ $ps =~ ^[0-9]+$ && $pe =~ ^[0-9]+$ ]] && [ "$pe" -ge "$start" ] &&
    { fb=" · focus block"; [ "$ps" -lt "$start" ] && from=$ps; }
fi
[ -s "$HELD" ] || exit 0

# kind⇥app⇥count⇥title⇥body⇥click, \x1f-separated (IFS=tab would collapse empty fields)
rows=()
while IFS= read -r l; do rows+=("$l"); done < <(awk -F'\t' -v s="$from" '
  BEGIN { OFS = "\x1f" }   # (not "\x1f1": awk reads every hex digit after \x)
  $5 >= s + 0 {
    if ($1 == "GitHub") { gh[++k] = "g" OFS $1 OFS 1 OFS $2 OFS $3 OFS $4; next }
    if (!($1 in n)) { app[++k] = $1; t[$1] = $2; b[$1] = $3; c[$1] = $4 }
    n[$1]++ }
  END { for (i = 1; i <= k; i++)
          if (i in gh) print gh[i]; else { a = app[i]; print "a", a, n[a], t[a], b[a], c[a] } }' "$HELD")
[ ${#rows[@]} -gt 0 ] || exit 0

ev="$(awk -F'\t' -v s="$start" -v e="$end" '{ o = ($2 < e ? $2 : e) - ($1 > s ? $1 : s)
        if (o > best) { best = o; t = $3 } } END { if (best > 0) print t }' "$STATE_DIR/agenda.tsv" 2>/dev/null)"
title="${ev:-${title:-the call}}"; fit title 40
m=$(( (end - start + 30) / 60 )); [ $m -lt 1 ] && m=1
[ $m -ge 60 ] && d="$((m / 60))h $((m % 60))m" || d="${m}m"

# a hidden item draws no popup: show a stand-in until the card closes, then let meeting.sh redo it
hidden=""; [ "$(sketchybar --query meeting | jq -r .geometry.drawing)" = on ] ||
  { hidden=1; sketchybar --set meeting drawing=on icon=󰋚 icon.color=$GREY label="catch-up" label.color=$GREY; }
echo catchup > "$CARD"   # first: a join card's watcher lets go of the popup
source "$HOME/.config/sketchybar/plugins/icon_map.sh"
room=$((MAX - 2)); [ ${#rows[@]} -gt $room ] && room=$((room - 1))   # last slot: "N more"
all="" i=0 q1="“" q2="”"
{ printf '󰋚\tWhile you were in %s · %s%s\t\th\n' "$title" "$d" "$fb"
  for r in "${rows[@]}"; do
    IFS=$'\x1f' read -r kind app n t b c <<< "$r"
    [ -n "$c" ] && [[ $'\n'$all$'\n' != *$'\n'"$c"$'\n'* ]] && all+="${all:+$'\n'}$c"
    i=$((i + 1)); [ $i -gt $room ] && continue
    if [ "$kind" = g ]; then   # "Review requested · repo #1" + " · @who" (body "@who — PR title")
      label="$t"; [[ $b == @*" — "* ]] && label+=" · ${b%% — *}"
      case "$t" in
        "Review requested"*) icon=󰳐 st=y ;; "CI passed"*) icon=󰄬 st=g ;; "CI failed"*) icon=󰅖 st=x ;;
        *) icon=󰊤 st=r ;;
      esac
    else
      __icon_map "$app"; icon="$icon_result" st=r@; [ "$icon" = ":default:" ] && icon=󰍡 st=r
      # (no quotes inside ${b:+…}: bash mangles multibyte text there in UTF-8 locales)
      label="${app#Microsoft } · $n new"; [ -n "$b" ] && t="${t:+$t: }$q1$b$q2"; [ -n "$t" ] && label+=" — $t"
    fi
    fit label 72
    printf '%s\t%s\t%s\t%s\n' "$icon" "$label" "$c" "$st"
  done
  [ $i -gt $room ] && printf '\t+ %d more\t\tm\n' $((i - room))
  if [ -n "$all" ]; then printf '󰏌\tOpen each · Dismiss\t[ "$MODIFIER" = alt ] || { %s; }\ta\n' "${all//$'\n'/; }"
  else printf '󰅖\tDismiss\t\ta\n'; fi
} | fill_popup meeting $MAX on
"$BAR_NOTIFY" arm ITEM=meeting DELAY=$SHOW
[ -n "$hidden" ] && ( iv=2; [ "$(power_profile)" = lowpower ] && iv=5
  while sleep $iv; do
    p="" c=""; [ -f "$POPUP_STATE" ] && read -r p < "$POPUP_STATE"; [ -f "$CARD" ] && read -r c < "$CARD"
    [ "$p" = meeting ] && [ "$c" = catchup ] || break
  done
  NAME=meeting SENDER=forced exec "$HOME/.config/sketchybar/plugins/meeting.sh" ) > /dev/null 2>&1 &
exit 0
