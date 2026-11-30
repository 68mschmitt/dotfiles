#!/bin/bash
# AI usage island: Claude credits (from ~/.claude/.usage-cache.json, refreshed
# through the existing tmux refresh script, which throttles + backs off) and
# Codex rate-limit windows (opencode's OpenAI usage cache, when fresh).
# Popup: credit meter + burn rate, limits with reset times (+ " · full ~h:mm" when the window
# fills before it resets at the rate since it started), Codex windows, refresh, usage pages.
# Every run samples a new cache ts into ai_samples.tsv; a window crossing 80/90 % posts one toast.
source "$HOME/.config/sketchybar/plugins/lib.sh"
handle_hover && exit 0
SCRIPTS="$HOME/projects/dotfiles/scripts"
CLAUDE="${AI_CACHE:-$HOME/.claude/.usage-cache.json}"   # AI_CACHE: fixture override
CODEX="${AI_CODEX_CACHE:-$HOME/.local/share/opencode/.openai-usage-cache.json}"   # likewise
CODEX_FRESH=86400   # ignore Codex data older than a day
SAMPLES="$STATE_DIR/ai_samples.tsv"   # ts⇥used⇥limit⇥five_hour⇥seven_day⇥seven_day_opus, 7 days
ALERTED="$STATE_DIR/ai_alerted.tsv"   # window⇥resets_at⇥threshold, one row per toast posted
read -r NOW H M S <<< "$(date '+%s %H %M %S')"
MID=$((NOW - 10#$H * 3600 - 10#$M * 60 - 10#$S))   # local midnight

# load: one jq -> cpct used limit cts, and LIM=("key\x1futilization\x1freset-epoch\x1fraw", ...)
# (utilization as sent, "" when null; epoch "" when resets_at is unparseable)
load() {
  local l; LIM=(); cpct="" used="" limit="" cts=0
  { IFS=$'\x1f' read -r cpct used limit cts; while IFS= read -r l; do LIM+=("$l"); done; } < <(jq -r '
    # resets_at (ISO-8601, any offset, optional fractional seconds) -> epoch
    def epoch: if type == "number" then floor else
        capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\\.[0-9]+)?(Z|(?<s>[+-])(?<h>[0-9]{2}):?(?<m>[0-9]{2}))?$") as $c
        | ($c.d + "Z" | fromdateiso8601) - (if $c.s == null then 0
            else ($c.h | tonumber) * 3600 + ($c.m | tonumber) * 60 | if $c.s == "-" then -. else . end end) end;
    (.text // "") as $t
    | ($t | capture("\\$(?<used>[0-9.]+)/\\$(?<limit>[0-9.]+) \\((?<pct>[0-9]+)%\\)") // {}) as $m
    | ([($m.pct // ""), ($m.used // ""), ($m.limit // ""), (.ts // 0)] | map(tostring) | join("\u001f")),
      (.limits // {} | to_entries[] | (.value.resets_at // "") as $r
       | [.key, (.value.utilization // ""), (if $r == "" then "" else ($r | epoch? // "") end), $r]
       | map(tostring) | join("\u001f"))' "$CLAUDE" 2>/dev/null)
  [[ $cts =~ ^[0-9]+$ ]] || cts=0
}
codex() { # weekly_used primary_used weekly_reset primary_reset ts(s)
  jq -r '[(100 - (.meters.weekly.remainingPercent // 100)), (100 - (.meters.primary.remainingPercent // 100)),
          ((.meters.weekly.resetAtMs // 0) / 1000 | floor), ((.meters.primary.resetAtMs // 0) / 1000 | floor),
          ((.ts // 0) / 1000 | floor)] | map(tostring) | join("\u001f")' "$CODEX" 2>/dev/null
}

# sample: append the cache to ai_samples.tsv when its ts differs from the last sample's; keep 7 days
sample() {
  [ "$cts" -gt 0 ] || return 0
  local l k u last="" first="" u5="" u7="" uo=""
  if [ -f "$SAMPLES" ]; then
    last="$(tail -n 1 "$SAMPLES")"; read -r first _ < "$SAMPLES"
    [ "${last%%$'\t'*}" = "$cts" ] && return 0
  fi
  for l in "${LIM[@]}"; do IFS=$'\x1f' read -r k u _ <<< "$l"
    case "$k" in five_hour) u5=$u ;; seven_day) u7=$u ;; seven_day_opus) uo=$u ;; esac; done
  mkdir -p "$STATE_DIR"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$cts" "$used" "$limit" "$u5" "$u7" "$uo" >> "$SAMPLES"
  [[ $first =~ ^[0-9]+$ ]] && [ "$first" -lt $((NOW - 8 * 86400)) ] &&
    awk -F'\t' -v c=$((NOW - 7 * 86400)) '$1 >= c' "$SAMPLES" > "$SAMPLES.tmp" && mv "$SAMPLES.tmp" "$SAMPLES"
}

# forecast: one awk over the samples -> OK DAY RATE PROJ F5 F7 FO ("-" = none)
#   OK=1 once today's samples (since midnight, or since a drop = a new billing period) span >= 30 min;
#   DAY = $ spent since then, RATE = $ an hour, PROJ = epoch the credit limit is reached at that rate;
#   F5/F7/FO = epoch the 5-hour/weekly/weekly-Opus window reaches 100 % at its rate since the window
#   started (resets_at - length), from samples spanning >= 30 min.
forecast() {
  local l k e st=() i
  for i in five_hour seven_day seven_day_opus; do
    e=""; for l in "${LIM[@]}"; do IFS=$'\x1f' read -r k _ e _ <<< "$l"; [ "$k" = "$i" ] && break; e=""; done
    if [ -z "$e" ]; then st+=(-); elif [ $i = five_hour ]; then st+=($((e - 18000))); else st+=($((e - 604800))); fi
  done
  read -r OK DAY RATE PROJ F5 F7 FO <<< "$(awk -F'\t' -v mid=$MID -v lim="${limit:-0}" -v st="${st[*]}" '
    BEGIN { split(st, S, " ") }
    $2 != "" && $1 >= mid { if (!n++ || $2 + 0 < pu) { t0 = $1; u0 = $2 } pu = $2 + 0; t1 = $1; u1 = $2 }
    { for (i = 1; i <= 3; i++) if (S[i] != "-" && $(i + 3) != "" && $1 >= S[i] + 0) {
        if (!(i in a)) { a[i] = $1; b[i] = $(i + 3) } c[i] = $1; d[i] = $(i + 3) } }
    END {
      ok = n && t1 - t0 >= 1800; r = ok ? (u1 - u0) * 3600 / (t1 - t0) : 0
      printf "%d %.2f %.2f %s", ok, u1 - u0, r, (r > 0 && u1 < lim + 0) ? int(t1 + (lim - u1) / r * 3600) : "-"
      for (i = 1; i <= 3; i++) {
        f = "-"
        if ((i in a) && c[i] - a[i] >= 1800 && d[i] > b[i] && d[i] < 100)
          f = int(c[i] + (100 - d[i]) * (c[i] - a[i]) / (d[i] - b[i]))
        printf " %s", f }
      print "" }' "$SAMPLES" 2>/dev/null)"
}
# full_at <key> <reset-epoch>: the projected full epoch when it comes before the reset, else nothing
full_at() {
  local f; case "$1" in five_hour) f=$F5 ;; seven_day) f=$F7 ;; seven_day_opus) f=$FO ;; *) f=- ;; esac
  [[ $f =~ ^[0-9]+$ && $2 =~ ^[0-9]+$ ]] && [ "$f" -lt "$2" ] && printf '%s' "$f"
}

until_str() { local s=$(( $1 - $(date +%s) )); [ $s -le 0 ] && { echo "now"; return; }
  [ $s -ge 86400 ] && echo "$((s / 86400))d $((s % 86400 / 3600))h" || echo "$((s / 3600))h $((s % 3600 / 60))m"; }
# reset_str <epoch> [raw]: "resets in 2h 46m · 5:00 PM" ("resets in 4d 19h · Mon 9:00 AM" past 24 h)
reset_str() {
  [ -n "$1" ] || { printf 'resets %s' "${2:0:16}"; return; }   # unparseable: raw slice as before
  local s=$(( $1 - $(date +%s) )) f='+%-I:%M %p'
  [ $s -le 0 ] && { printf 'resets now'; return; }
  [ $s -ge 86400 ] && f='+%a %-I:%M %p'
  printf 'resets in %s · %s' "$(until_str "$1")" "$(date -r "$1" "$f")"
}
# Stale = the Claude cache is older than 3x the ai poll interval for the power profile.
stale() { local i; case "$(power_profile)" in battery) i=600 ;; lowpower) i=1800 ;; *) i=300 ;; esac
  [ $(( $(date +%s) - ${1:-0} )) -gt $(( 3 * i )) ]; }
col_for() { if [ "${1:-0}" -ge 90 ]; then echo "$RED x"; elif [ "${1:-0}" -ge 70 ]; then echo "$YELLOW y"; else echo "$WHITE g"; fi; }

# alerts: a window at >= 80 or 90 % that hasn't reset yet posts one toast per (window, resets_at,
# threshold); a jump past both posts only the 90 one. toast.sh holds it in a call or focus block.
alerted() { # window reset threshold (resets within an hour of each other count as the same window)
  local w r t
  [ -f "$ALERTED" ] || return 1
  while IFS=$'\t' read -r w r t; do
    [ "$w" = "$1" ] && [ "$t" = "$3" ] || continue
    [ "$r" = "$2" ] && return 0
    [[ $r =~ ^[0-9]+$ && $2 =~ ^[0-9]+$ ]] && [ $(( r > $2 ? r - $2 : $2 - r )) -lt 3600 ] && return 0
  done < "$ALERTED"
  return 1
}
alerts() {
  local l k u e r t key name body f fmt fc=""
  for l in "${LIM[@]}"; do
    IFS=$'\x1f' read -r k u e r <<< "$l"; u=${u%%.*}; u=${u:-0}
    t=0; [ "$u" -ge 80 ] && t=80; [ "$u" -ge 90 ] && t=90
    [ $t -gt 0 ] && [ -n "$r" ] || continue
    [ -n "$e" ] && [ "$e" -le "$NOW" ] && continue
    key=${e:-$r}
    alerted "$k" "$key" $t && continue
    [ -n "$fc" ] || { forecast; fc=1; }
    case "$k" in five_hour) name="5-hour" ;; seven_day) name="weekly" ;; seven_day_opus) name="weekly Opus" ;; *) name="${k//_/ }" ;; esac
    f="$(full_at "$k" "$e")" body="$(reset_str "$e" "$r")"
    if [ -n "$f" ]; then
      fmt='+%-I:%M %p'; [ $((f - NOW)) -ge 86400 ] && fmt='+%a %-I:%M %p'
      body="resets in $(until_str "$e") · full around $(date -r "$f" "$fmt")"
    fi
    # remember it (a jump to 90 covers 80 too), dropping windows that reset over a day ago
    [ -f "$ALERTED" ] && awk -F'\t' -v c=$((NOW - 86400)) '$2 !~ /^[0-9]+$/ || $2 >= c' "$ALERTED" > "$ALERTED.tmp" &&
      mv "$ALERTED.tmp" "$ALERTED"
    { printf '%s\t%s\t%s\n' "$k" "$key" $t
      [ $t = 90 ] && ! alerted "$k" "$key" 80 && printf '%s\t%s\t80\n' "$k" "$key"; } >> "$ALERTED"
    "$HOME/.config/sketchybar/plugins/toast.sh" post "Claude" "$name window at $t%" "$body" \
      "NAME=ai SENDER=mouse.clicked $HOME/.config/sketchybar/plugins/ai.sh" "Claude"
  done
}

render() {
  load; sample
  IFS=$'\x1f' read -r wk _ _ _ xts <<< "$(codex)"
  # "Claude ▰▱▱▱▱ 16%" (+ "Codex 55%" while its cache is fresh)
  if [ -n "$cpct" ]; then label="Claude $(meter "$cpct" 5) ${cpct}%"; else label="Claude –%"; fi
  [ -n "$xts" ] && [ $(( NOW - xts )) -lt $CODEX_FRESH ] && label+="  Codex ${wk}%"
  # colour by the highest of credits % and every window %
  local l u hi=${cpct:-0}
  for l in "${LIM[@]}"; do IFS=$'\x1f' read -r _ u _ <<< "$l"; u=${u%%.*}; [ "${u:-0}" -gt "$hi" ] && hi=$u; done
  read -r c _ <<< "$(col_for "$hi")"
  stale "$cts" && c=$GREY
  sketchybar $(anim) --set "$NAME" label="$label" label.color="$c"
  alerts
}

popup() {
  load; sample; forecast
  IFS=$'\x1f' read -r wk pr wreset preset xts <<< "$(codex)"
  read -r _ cs <<< "$(col_for "$cpct")"
  refresh="+$HOME/.claude/statusline-usage.sh; NAME=ai SENDER=popup_refresh $0"
  {
    printf '󰚩\tAI usage · Claude updated %s ago\topen https://claude.ai/settings/usage\th\n' "$(human_age "${cts:-0}")"
    printf '\tCLAUDE\t\ts\n'
    if [ -n "$cpct" ]; then
      printf '󰠗\t%s  %s%%  · $%s of $%s credits\topen https://claude.ai/settings/usage\t%s\n' "$(meter "$cpct" 14)" "$cpct" "$used" "$limit" "$cs"
      if [ "$OK" = 1 ]; then
        t="Today +\$$DAY, about \$$RATE an hour"
        [ "$PROJ" != - ] && [ $((PROJ - NOW)) -le $((45 * 86400)) ] && t+=" · \$$limit around $(date -r "$PROJ" '+%b %-d')"
        printf '󱐋\t%s\t\ty\n' "$t"
      else
        printf '󱐋\tBurn rate: collecting samples\t\tm\n'
      fi
    else
      printf '󰠗\tNo Claude usage cached yet\t\tm\n'
    fi
    for l in "${LIM[@]}"; do
      IFS=$'\x1f' read -r k u e r <<< "$l"; u=${u%%.*}; u=${u:-0}
      f="$(full_at "$k" "$e")" sfx=""   # D13: " · full ~12:40", or " · full ~Wed" a day or more ahead
      if [ -n "$f" ]; then fmt='+%-I:%M'; [ $((f - NOW)) -ge 86400 ] && fmt='+%a'; sfx=" · full ~$(date -r "$f" "$fmt")"; fi
      read -r _ st <<< "$(col_for "$u")"
      printf '󰔟\t%s  %s%%  · %s%s\t\t%s\n' "$(meter "$u" 14)" "$u" "${k//_/ }${r:+, $(reset_str "$e" "$r")}" "$sfx" "$st"
    done
    printf '\tCODEX\t\ts\n'
    if [ -n "$xts" ] && [ $(( NOW - xts )) -lt $CODEX_FRESH ]; then
      printf '󰔟\t%s  %s%%  · 5h window, resets in %s\topen https://chatgpt.com/codex/settings/usage\t%s\n' "$(meter "$pr" 14)" "$pr" "$(until_str "$preset")" "$(col_for "$pr" | cut -d' ' -f2)"
      printf '󰃭\t%s  %s%%  · weekly, resets in %s\topen https://chatgpt.com/codex/settings/usage\t%s\n' "$(meter "$wk" 14)" "$wk" "$(until_str "$wreset")" "$(col_for "$wk" | cut -d' ' -f2)"
    elif [ -n "$xts" ] && [ "$xts" -gt 0 ]; then
      printf '󰔟\tCodex data is %s old: use Codex/opencode to refresh it\topen https://chatgpt.com/codex/settings/usage\tm\n' "$(human_age "$xts")"
    else
      printf '󰔟\tNo Codex usage cache\t\tm\n'
    fi
    printf '󰑓\tRefresh Claude usage now\t%s\ta\n' "$refresh"
    printf '󰖟\tOpen Claude usage page\topen https://claude.ai/settings/usage\ta\n'
  } | fill_popup "$NAME" 14 "${1:-toggle}"
}

case "$SENDER" in
  mouse.clicked) popup ;;
  popup_refresh) render; popup keep ;;
  *)
    [ -z "$AI_CACHE" ] && [ -x "$SCRIPTS/tmux-claude-refresh.sh" ] && "$SCRIPTS/tmux-claude-refresh.sh" >/dev/null 2>&1
    render ;;
esac
