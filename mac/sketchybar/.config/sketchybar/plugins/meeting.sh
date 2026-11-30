#!/bin/bash
# Next-meeting countdown from ~/.cache/sketchybar/agenda.tsv (written by
# sketchybar-events). Left click = join (Teams/Zoom/Meet link) or agenda,
# right click = agenda popup (on the date item).
# Join card (D2): every run looks 180 s ahead (the slowest meeting update_freq, 120 s in Low Power
# Mode, + 60; change with providers.sh) and arms a one-shot sleep for a meeting with a link
# (nudge.<start> marks it), so the card opens on time in every power profile. SENDER=nudge
# re-checks the event, snooze and call mode, opens the card over any open popup and rings the
# island in $ACCENT; both end when the card closes or at start + 2 m.
#   meeting.sh snooze <start>   card once more 2 m later (no Snooze row then)
#   meeting.sh clear            ring off (Join clicked)
# Plug-in warning: a >= 45 m meeting within 15 m on battery at <= 25 % -> one toast per meeting;
# battery.sh draws itself orange while battwarn.<start> (holds the end epoch) is current.
source "$HOME/.config/sketchybar/plugins/lib.sh"
SELF="$HOME/.config/sketchybar/plugins/meeting.sh"
CARD="$STATE_DIR/meeting_card"   # which card the meeting popup shows: "nudge <start>" | catchup
ring() { # on|off: the meeting island's accent border
  if [ "$1" = on ]; then sketchybar --set meeting_island background.border_color=$ACCENT background.border_width=2
  else sketchybar --set meeting_island background.border_color=$ISLAND_BORDER background.border_width=1; fi
}
case "$1" in
  clear) ring off; exit 0 ;;
  snooze)
    [[ $2 =~ ^[0-9]+$ ]] || exit 0
    echo $(( $(date +%s) + 120 )) > "$STATE_DIR/nudge.$2.snooze"
    (sleep 120; NAME=meeting SENDER=nudge START=$2 AGAIN=1 exec "$SELF") > /dev/null &
    ring off; exit 0 ;;
esac
handle_hover && exit 0
AGENDA="$STATE_DIR/agenda.tsv"
now=$(date +%s)

# current (start<=now<end) else next (start>now, within 12h), plus the event after it.
# \x1f-separated: bash read with IFS=tab would collapse an empty title/url.
pick() {
  awk -F'\t' -v now="$now" '
    $1 <= now && now < $2 && !cur { cur = $0 }
    $1 > now { if (!nxt) nxt = $0; else if (!aft) aft = $0 }
    END { OFS = "\x1f"
      if (cur) { k = "now"; ev = cur; af = nxt } else if (nxt && nxt + 0 - now < 43200) { k = "next"; ev = nxt; af = aft } else exit
      split(ev, a, "\t"); split(af, b, "\t")
      print k, a[1], a[2], a[3], a[4], b[1], b[2], b[3], b[4] }' "$AGENDA" 2>/dev/null
}
dur() { local m=$(( ($1 + 59) / 60 )); [ $m -ge 60 ] && printf '%dh %dm' $((m / 60)) $((m % 60)) || printf '%dm' $m; }

IFS=$'\x1f' read -r kind start end title url nstart nend ntitle nurl <<< "$(pick)"

if [ "$SENDER" = mouse.clicked ]; then
  if [ "$BUTTON" != right ] && [ -n "$url" ]; then
    open "$(join_url "$url")"
    [ "$(popup_current)" = meeting ] && { popup_close meeting; ring off; }
  else NAME=date SENDER=mouse.clicked "$HOME/.config/sketchybar/plugins/agenda.sh"; fi
  exit 0
fi

# the join card for event cs/ce/ct/cu (SENDER=nudge)
nudge_card() {
  local left=$((cs - now)) m when svc t1 t2 short="$ct" close_at
  if [ $left -ge 30 ]; then m=$(( (left + 30) / 60 )); when="starts in $m minute"; [ $m -gt 1 ] && when+=s
  elif [ $left -gt -30 ]; then when="starts now"
  else m=$(( (30 - left) / 60 )); when="started $m minute"; [ $m -gt 1 ] && when+=s; when+=" ago"; fi
  case "$cu" in
    *teams.microsoft.com*|msteams:*) svc=Teams ;; *zoom.us*) svc=Zoom ;; *meet.google.com*) svc="Google Meet" ;;
    *) svc="${cu#*://}"; svc="${svc%%/*}" ;;
  esac
  t1=$(date -r "$cs" '+%-I:%M') t2=$(date -r "$ce" '+%-I:%M'); fit short 40
  [ "$(popup_current)" = toast ] && sketchybar --set toast drawing=off   # its close timer goes with it
  { printf '󰤙\t%s · %s\t\th\n' "$short" "$when"
    printf '\t%s · %s–%s\t\tm\n' "$svc" "$t1" "$t2"
    printf "󰌷\tJoin\topen '%s'; %s clear\ta\n" "$(join_url "$cu")" "$SELF"
    [ -z "$AGAIN" ] && printf '󰔟\tSnooze 2 minutes\t%s snooze %s\ta\n' "$SELF" "$cs"
    # "+": agenda.sh's popup_open replaces the card itself
    printf '󰃭\tAgenda\t+NAME=date SENDER=mouse.clicked %s\ta\n' "$HOME/.config/sketchybar/plugins/agenda.sh"
  } | fill_popup meeting 6 on
  echo "nudge $cs" > "$CARD"
  ring on
  close_at=$((cs + 120)); [ $close_at -lt $((now + 60)) ] && close_at=$((now + 60))
  "$BAR_NOTIFY" arm ITEM=meeting DELAY=$((close_at - now))
  # ring off once the card closes (row click, mouse out, another popup or meeting card such as
  # catchup.sh's, which rewrites $CARD) or at start + 2 m; only this card is closed then
  ( iv=2; [ "$(power_profile)" = lowpower ] && iv=5; stop=$((SECONDS + close_at - now)) mine=1
    while [ $SECONDS -lt $stop ]; do
      sleep $iv; p="" c=""; [ -f "$POPUP_STATE" ] && read -r p < "$POPUP_STATE"; [ -f "$CARD" ] && read -r c < "$CARD"
      [ "$p" = meeting ] && [ "$c" = "nudge $cs" ] || { mine=""; break; }
    done
    [ -n "$mine" ] && popup_close meeting
    { [ "$c" = "nudge $cs" ] || [ "${c%% *}" != nudge ]; } && ring off ) > /dev/null &   # a newer nudge keeps it
}

if [ "$SENDER" = nudge ]; then
  cs="" ce="" ct="" cu=""
  if [ "$start" = "$START" ]; then cs=$start ce=$end ct="$title" cu="$url"
  elif [ "$nstart" = "$START" ]; then cs=$nstart ce=$nend ct="$ntitle" cu="$nurl"; fi
  # still on the calendar with a link, not in a call, not stale (asleep past start + 2 m), not snoozed
  [ -n "$cu" ] && ! in_call && [ "$now" -le $((cs + 120)) ] &&
    { [ -n "$AGAIN" ] || [ ! -f "$STATE_DIR/nudge.$cs.snooze" ]; } && nudge_card
fi

# upcoming event: the next one, or the one after the current
if [ "$kind" = next ]; then us=$start ue=$end uu="$url"; else us=$nstart ue=$nend uu="$nurl"; fi
if [ -n "$uu" ] && [ $((us - now)) -le 180 ]; then
  new=""; set -C; { : > "$STATE_DIR/nudge.$us"; } 2>/dev/null && new=1; set +C   # atomic: one sleep per start
  if [ -n "$new" ]; then
    d=$((us - 60 - now)); [ $d -lt 0 ] && d=0
    (sleep $d; NAME=meeting SENDER=nudge START=$us exec "$SELF") > /dev/null &
    for f in "$STATE_DIR"/nudge.* "$STATE_DIR"/battwarn.*; do   # drop marks older than a day
      s="${f##*/}"; s="${s#*.}"; s="${s%%.*}"
      [[ $s =~ ^[0-9]+$ ]] && [ "$s" -lt $((now - 86400)) ] && rm -f "$f"
    done
  fi
fi
# plug-in warning: pmset only inside the 15 m window before a long meeting, off AC, once per meeting
if [ -n "$us" ] && [ $((us - now)) -le 900 ] && [ $((ue - us)) -ge 2700 ] &&
   [ ! -f "$STATE_DIR/battwarn.$us" ] && [ "$(power_profile)" != ac ]; then
  b="$(pmset -g batt)"
  if [[ $b != *"AC Power"* && $b =~ ([0-9]+)% ]] && [ "${BASH_REMATCH[1]}" -le 25 ]; then
    pct=${BASH_REMATCH[1]} new=""
    set -C; { echo "$ue" > "$STATE_DIR/battwarn.$us"; } 2>/dev/null && new=1; set +C
    if [ -n "$new" ]; then
      "$HOME/.config/sketchybar/plugins/toast.sh" post Battery "Plug in: $pct% and a $(( (ue - us) / 60 ))m meeting in $(dur $((us - now)))"
      NAME=battery SENDER=forced "$HOME/.config/sketchybar/plugins/battery.sh"
    fi
  fi
fi

if [ -z "$kind" ]; then   # no event: hide, unless a card (catchup.sh) is open on the item
  p=""; [ -f "$POPUP_STATE" ] && read -r p < "$POPUP_STATE"
  [ "$p" = meeting ] || sketchybar $(anim) --set "$NAME" drawing=off; exit 0
fi
# barsd's squeeze rung `meeting` (a narrow display is short of room, main.swift "Squeeze"):
# titles to 14 chars, and back-to-back drops the current title within 40 chars
sq=""; [ -f "$STATE_DIR/squeeze" ] && read -r sq < "$STATE_DIR/squeeze"
cap=28 total=56; [[ " $sq " == *" meeting "* ]] && cap=14 total=40
short="$title"; fit short $cap
if [ "$kind" = now ]; then
  left=$((end - now)); icon=󰤙
  if [ $left -le 600 ] && [ -n "$nstart" ] && [ $((nstart - end)) -le 900 ]; then
    # back-to-back: both titles share what is left of 56 chars (squeezed: only the next one, 40)
    a="$title" b="$ntitle" mid=" · ends in $(dur $left) · next " at=" at $(date -r "$nstart" '+%-I:%M')"
    [ $cap -lt 28 ] && a="" mid="ends in $(dur $left) · next "
    room=$((total - ${#mid} - ${#at})); half=$((room / 2))
    if [ $((${#a} + ${#b})) -gt $room ]; then
      if [ ${#a} -le $half ]; then fit b $((room - ${#a}))
      elif [ ${#b} -le $((room - half)) ]; then fit a $((room - ${#b}))
      else fit a $half; fit b $((room - half)); fi
    fi
    label="$a$mid$b$at"; col=$ORANGE
  else
    label="$short · $(dur $left) left"; col=$GREEN
  fi
else
  left=$((start - now)); icon=󰃰
  if [ $left -gt 7200 ]; then label="$(date -r "$start" '+%-I:%M') $short"; col=$GREY
  else
    label="$short in $(dur $left)"
    if [ $left -le 300 ]; then col=$RED; elif [ $left -le 900 ]; then col=$ORANGE; else col=$WHITE; fi
  fi
fi
[ -n "$url" ] && icon=󰤙
sketchybar $(anim) --set "$NAME" drawing=on icon="$icon" icon.color="$col" label="$label" label.color="$col"
