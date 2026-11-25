#!/bin/bash
# Next-meeting countdown from ~/.cache/sketchybar/agenda.tsv (written by
# sketchybar-events). Left click = join (Teams/Zoom/Meet link) or agenda,
# right click = agenda popup (on the date item).
source "$HOME/.config/sketchybar/plugins/lib.sh"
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
# fit <var> <n>: cut $var to n chars, ending in an ellipsis (no fork)
fit() { local s="${!1}"; [ ${#s} -gt $2 ] || return 0; s="${s:0:$(($2 - 1))}"; printf -v "$1" '%s…' "${s% }"; }

IFS=$'\x1f' read -r kind start end title url nstart nend ntitle nurl <<< "$(pick)"

if [ "$SENDER" = mouse.clicked ]; then
  if [ "$BUTTON" != right ] && [ -n "$url" ]; then open "$(join_url "$url")"
  else NAME=date SENDER=mouse.clicked "$HOME/.config/sketchybar/plugins/agenda.sh"; fi
  exit 0
fi

if [ -z "$kind" ]; then sketchybar $(anim) --set "$NAME" drawing=off; exit 0; fi
short="$title"; fit short 28
if [ "$kind" = now ]; then
  left=$((end - now)); icon=󰤙
  if [ $left -le 600 ] && [ -n "$nstart" ] && [ $((nstart - end)) -le 900 ]; then
    # back-to-back: both titles share what is left of 56 chars
    a="$title" b="$ntitle" mid=" · ends in $(dur $left) · next " at=" at $(date -r "$nstart" '+%-I:%M')"
    room=$((56 - ${#mid} - ${#at})); half=$((room / 2))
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
