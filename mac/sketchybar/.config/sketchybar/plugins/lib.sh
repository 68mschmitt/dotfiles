#!/bin/bash
# Shared helpers for plugins: palette, power profile, animation, hover, popups.
export PATH=/opt/homebrew/bin:/usr/sbin:/sbin:$PATH
source "$HOME/.config/sketchybar/colors.sh"
STATE_DIR="$HOME/.cache/sketchybar"

# Power profile written by providers.sh: ac | battery | lowpower
power_profile() { cat "$STATE_DIR/power" 2>/dev/null || echo ac; }

# "--animate tanh N" sized to the power profile (no animation in Low Power Mode).
anim() {
  case "$(power_profile)" in
    ac) echo "--animate tanh 15" ;;
    battery) echo "--animate tanh 8" ;;
    *) echo "" ;;
  esac
}

# Hover, the popup auto-close timer (2s after the mouse leaves bar + popup,
# reset on re-entry) and clicks are handled by barsd; scripts only see clicks
# and their own events. handle_hover stays as a no-op guard for old callers.
handle_hover() { case "$SENDER" in mouse.entered|mouse.exited|mouse.exited.global) return 0 ;; esac; return 1; }

##### Popups: one open at a time, on the clicked monitor #####
POPUP_STATE="$STATE_DIR/popup_open"     # name of the open popup's owner item
BAR_DISPLAY="$HOME/.config/sketchybar/helpers/bin/bar_display"
BAR_NOTIFY="$HOME/.config/sketchybar/helpers/bin/bar_notify"
BAR_VOLUME="$HOME/.config/sketchybar/helpers/bin/bar_volume"

popup_current() { cat "$POPUP_STATE" 2>/dev/null; }

# Popup rows only exist while their popup is open (fill_popup adds them,
# closing removes them): SketchyBar keeps one window per item per display, so
# ~180 idle rows meant ~360 extra windows to rebuild on every monitor change.
popup_hide() { # item: close its popup and drop its rows
  sketchybar --set "$1" popup.drawing=off --remove "/^${1//./\\.}\\.row\\./" 2>/dev/null
}

popup_close() { # [item]  (default: whichever is open)
  local item="${1:-$(popup_current)}"
  [ -n "$item" ] || return 0
  popup_hide "$item"
  [ "$(popup_current)" = "$item" ] && rm -f "$POPUP_STATE"
}

popup_cancel() { "$BAR_NOTIFY" cancel 2>/dev/null; }

# SketchyBar draws popups only on the display with the active menu bar, so
# make the display under the mouse active first: focus it through Rift when
# its workspace has windows, otherwise click its (empty) desktop.
popup_activate_display() {
  [ -x "$BAR_DISPLAY" ] || return 0
  local mx my uuid fx fy fw fh active n
  # the three lookups are independent: run them side by side (~45 ms instead of ~95 ms in a row;
  # this is on every popup's path to its first paint)
  exec 8< <(sketchybar --query displays) 9< <("$BAR_DISPLAY" active)
  read -r mx my <<< "$("$BAR_DISPLAY" where)"
  IFS=$'\x1f' read -r uuid fx fy fw fh <<< "$(jq -r --argjson x "$mx" --argjson y "$my" '
    map(select($x >= .frame.x and $x < .frame.x + .frame.w and $y >= .frame.y and $y < .frame.y + .frame.h))
    | first // empty | [.UUID, (.frame.x|floor), (.frame.y|floor), (.frame.w|floor), (.frame.h|floor)]
    | map(tostring) | join("\u001f")' <&8 2>/dev/null)"
  read -r active <&9; exec 8<&- 9<&-
  [ -n "$uuid" ] || return 0
  [ "$uuid" = "$active" ] && return 0
  n="$(rift-cli query workspaces --display "$uuid" 2>/dev/null | jq '[.[] | select(.is_active) | .window_count] | add // 0')"
  if [ "${n:-0}" -gt 0 ]; then
    "$BAR_DISPLAY" hold 600 & rift-cli execute display focus --uuid "$uuid" >/dev/null 2>&1
  else
    "$BAR_DISPLAY" click $((fx + fw / 2)) $((fy + fh / 2))
  fi
  for _ in 1 2 3 4 5 6 7 8; do [ "$("$BAR_DISPLAY" active)" = "$uuid" ] && break; sleep 0.05; done
}

popup_open() { # item
  local item="$1" prev; prev="$(popup_current)"
  [ -n "$prev" ] && [ "$prev" != "$item" ] && popup_hide "$prev"
  popup_cancel
  case "$SENDER" in mouse.clicked) popup_activate_display ;; esac
  mkdir -p "$STATE_DIR"; echo "$item" > "$POPUP_STATE"
  sketchybar --set "$item" popup.drawing=on
}

popup_toggle() { # item
  if [ "$(popup_current)" = "$1" ] && [ "$(sketchybar --query "$1" | jq -r .popup.drawing)" = on ]; then
    popup_close "$1"
  else
    popup_open "$1"
  fi
}

# popup_header <parent> <max> <header-tsv>: open now with the header + "loading…",
# then the caller gathers and fills every row in keep mode. Returns 1 when this
# click closed the popup instead (caller stops). For popups whose rows take
# > 150 ms to gather; keep the header cheap (<= 1 sketchybar query) and refine
# it in the keep pass:
#   popup_header "$NAME" 7 "$header" || exit 0; { …all rows… } | fill_popup "$NAME" 7 keep
popup_header() { printf '%s\n󰔟\tloading…\t\tm\n' "$3" | fill_popup "$1" "$2" toggle; [ "$(popup_current)" = "$1" ]; }

# Fill popup rows <parent>.row.1..N from stdin, one row per line:
#   icon<TAB>label<TAB>click<TAB>style
# style: h header | s section | r row (default) | m muted | a action |
#        g/y/x green/yellow/red status; append @ for an app-font icon (r@,
#        icon = ":slack:" from __icon_map). A click starting with "+" keeps the
# popup open (e.g. to watch a toggle take effect); otherwise it closes.
# Modes: toggle (close if open, else fill + open) | on (fill + open) |
#        keep (refresh the rows of an open popup; no-op when it is closed).
# Rows are created on demand (template below + the parent's extra properties
# from sketchybarrc's add_rows, in $STATE_DIR/rows.tsv) and removed again
# when the popup closes.
ROW_PROPS=(drawing=on icon.font="Hack Nerd Font:Bold:14.0" label.font="Hack Nerd Font:Regular:13.0"
           icon.padding_left=10 label.padding_right=12 background.height=24 scroll_texts=off
           mach_helper=git.felix.barsd)
row_style() { # sets STYLE=(...) for a style letter; a trailing @ (e.g. r@) = app-font icon (__icon_map ligature)
  local f="Hack Nerd Font" ic=$WHITE lc=$WHITE font=Regular size=13.0 ifont="Hack Nerd Font:Bold:14.0"
  [ "${1: -1}" = @ ] && ifont="sketchybar-app-font:Regular:14.0"
  case "${1%@}" in
    h) ic=$ACCENT; font=Bold ;;
    s) ic=$GREY; lc=$GREY; font=Bold; size=11.0 ;;
    m) ic=$GREY; lc=$GREY; size=12.0 ;;
    a) ic=$ACCENT; lc=$ACCENT ;;
    g) ic=$GREEN ;;
    y) ic=$YELLOW ;;
    x) ic=$RED ;;
  esac
  STYLE=(icon.font="$ifont" icon.color="$ic" label.color="$lc" label.font="$f:$font:$size")
}

row_extra() { # parent -> extra row properties registered by add_rows
  local p e
  while IFS=$'\t' read -r p e; do [ "$p" = "$1" ] && { printf '%s' "$e"; return; }; done < "$STATE_DIR/rows.tsv" 2>/dev/null
}

fill_popup() {
  local parent="$1" max="$2" mode="${3:-toggle}" i=0 j args=() line rest rest2 icon label click cs style tab=$'\t'
  local drawing have extra row
  IFS=$'\t' read -r drawing have <<< "$(sketchybar --query "$parent" 2>/dev/null | jq -r --arg p "$parent.row." \
    '[.popup.drawing, ([.popup.items[]? | select(startswith($p))] | length)] | @tsv')"
  if { [ "$mode" = toggle ] && [ "$drawing" = on ] && [ "$(popup_current)" = "$parent" ]; } ||
     { [ "$mode" = keep ] && [ "$drawing" != on ]; }; then
    cat > /dev/null   # let the producer finish
    [ "$mode" = toggle ] && popup_close "$parent"
    return 0
  fi
  have=${have:-0}; extra="$(row_extra "$parent")"
  while IFS= read -r line; do
    # split by hand: `read` with IFS=tab would collapse empty fields
    icon="${line%%"$tab"*}"; rest="${line#*"$tab"}"; [ "$rest" = "$line" ] && rest=""
    label="${rest%%"$tab"*}"; rest2="${rest#*"$tab"}"; [ "$rest2" = "$rest" ] && rest2=""
    click="${rest2%%"$tab"*}"; style="${rest2#*"$tab"}"; [ "$style" = "$rest2" ] && style=r
    i=$((i + 1)); [ $i -gt "$max" ] && { i=$max; break; }
    row="$parent.row.$i"
    [ $i -gt "$have" ] && args+=(--add item "$row" popup."$parent" --set "$row" "${ROW_PROPS[@]}" $extra
                                 --subscribe "$row" mouse.entered mouse.exited)
    row_style "$style"
    if [ "${click:0:1}" = "+" ]; then cs="${click:1}"
    else cs="${click:+$click; }$HOME/.config/sketchybar/plugins/popup.sh close $parent"; fi
    args+=(--set "$row" icon="$icon" label="$label" "${STYLE[@]}" click_script="$cs")
  done
  for ((j = i + 1; j <= have; j++)); do args+=(--remove "$parent.row.$j"); done
  if [ "$mode" = keep ]; then
    # a click (or another popup) can close this one between the check above and this write, while a
    # popup_header caller was still gathering: the sets then miss removed rows and the adds land in a
    # closed popup, so stay quiet and drop those rows again
    [ ${#args[@]} -gt 0 ] && sketchybar "${args[@]}" 2>/dev/null
    [ "$(popup_current)" = "$parent" ] || popup_hide "$parent"
    return 0
  fi
  [ ${#args[@]} -gt 0 ] && sketchybar "${args[@]}"
  case "$mode" in on|toggle) popup_open "$parent" ;; esac
}

# fit <var> <n>: cut $var to n chars, ending in an ellipsis (no fork)
fit() { local s="${!1}"; [ ${#s} -gt $2 ] || return 0; s="${s:0:$(($2 - 1))}"; printf -v "$1" '%s…' "${s% }"; }

# meter <percent> [width]: text progress bar, e.g. "▰▰▰▱▱▱▱▱▱▱"
meter() {
  local p=${1%%.*} w=${2:-10} n i out=""
  [ -z "$p" ] && p=0; [ "$p" -lt 0 ] && p=0; [ "$p" -gt 100 ] && p=100
  n=$(( (p * w + 50) / 100 ))
  for ((i = 0; i < w; i++)); do [ $i -lt $n ] && out+="▰" || out+="▱"; done
  printf '%s' "$out"
}

# human_age <epoch>: "<1m" / "5m" / "3h" / "2d"
human_age() {
  local s=$(( $(date +%s) - $1 ))
  if [ $s -lt 60 ]; then echo "<1m"; elif [ $s -lt 3600 ]; then echo "$((s / 60))m"
  elif [ $s -lt 86400 ]; then echo "$((s / 3600))h"; else echo "$((s / 86400))d"; fi
}

# app_name <bundle-id>: display name (cached; mdfind never launches the app)
app_name() {
  local b="$1" cache="$STATE_DIR/appnames.tsv" n apppath
  n="$(awk -F'\t' -v b="$b" '$1 == b {print $2; exit}' "$cache" 2>/dev/null)"
  if [ -z "$n" ]; then
    apppath="$(mdfind "kMDItemCFBundleIdentifier == '$b'c" 2>/dev/null | grep -m1 '\.app$')"
    n="$(basename "${apppath:-$b}" .app)"
    mkdir -p "$STATE_DIR"; printf '%s\t%s\n' "$b" "$n" >> "$cache"
  fi
  printf '%s' "$n"
}

##### Meetings #####
# join_url <url>: the URL to open for a meeting link. https://teams.microsoft.com/l/… and
# /meet/<id>?p=… become msteams:/l/… and msteams:/meet/… (opens the Teams app, no browser tab)
# when Teams is installed; anything else is echoed unchanged. The bundle check is a fork-free
# test; open -Ra only when it misses.
join_url() {
  case "$1" in
    https://teams.microsoft.com/l/*|https://teams.microsoft.com/meet/*)
      if [ -d "/Applications/Microsoft Teams.app" ] || open -Ra "Microsoft Teams" 2>/dev/null; then
        printf '%s\n' "msteams:${1#https://teams.microsoft.com}"; return 0
      fi ;;
  esac
  printf '%s\n' "$1"
}

# in_call: call mode is on (av.sh writes $STATE_DIR/call)
in_call() { [ -f "$STATE_DIR/call" ]; }

# in_focus: a focus block (packet 05; focus.sh writes $STATE_DIR/focus = start⇥end⇥source,
# barsd removes it at the end) or a macOS Focus (source macos, end 0) is on. Sets FOCUS_START.
in_focus() {
  local f="$STATE_DIR/focus" s e src
  [ -f "$f" ] && IFS=$'\t' read -r s e src < "$f" && [[ $s =~ ^[0-9]+$ && $e =~ ^[0-9]+$ ]] || return 1
  [ "$src" = macos ] || { [ "$src" = manual ] && [ "$e" -gt "$(date +%s)" ]; } || return 1
  FOCUS_START=$s
}

# focus_rules: load the break-through lists from focus_rules.sh (05 D2; all empty without it)
focus_rules() {
  FOCUS_VIP=() FOCUS_VIP_APPS=() FOCUS_VIP_TITLES=() FOCUS_PASS_TITLE_PREFIXES=() FOCUS_PASS_LABELS=()
  [ -f "$HOME/.config/sketchybar/focus_rules.sh" ] && source "$HOME/.config/sketchybar/focus_rules.sh"
}

# focus_pass <title> [bundle-id]: this toast breaks through a focus block (after focus_rules):
# a pass title prefix, or a VIP's DM (the app's DM title with the name, whole, or plus " · <subtitle>").
focus_pass() {
  local p i v t
  for p in "${FOCUS_PASS_TITLE_PREFIXES[@]}"; do [ -n "$p" ] && [[ $1 == "$p"* ]] && return 0; done
  [ -n "$2" ] || return 1
  for i in "${!FOCUS_VIP_APPS[@]}"; do
    [ "${FOCUS_VIP_APPS[i]}" = "$2" ] || continue
    for v in "${FOCUS_VIP[@]}"; do
      [ -n "$v" ] || continue
      printf -v t "${FOCUS_VIP_TITLES[i]:-%s}" "$v"
      [[ $1 == "$t" || $1 == "$t · "* ]] && return 0
    done
  done
  return 1
}

# held_log <app> <title> <body> <click>: a toast held back during a call or a focus block
# -> held.tsv (app⇥title⇥body⇥click⇥epoch, mode 600, oldest first; tabs/newlines become spaces).
# Rows older than 48 h are pruned on write (only when the oldest one is that old).
held_log() {
  local f="$STATE_DIR/held.tsv" a=("$1" "$2" "$3" "$4") i now first tab=$'\t'
  for i in 0 1 2 3; do a[i]="${a[i]//$'\t'/ }"; a[i]="${a[i]//$'\n'/ }"; done
  now=$(date +%s)
  [ -f "$f" ] || { : > "$f"; chmod 600 "$f"; }
  IFS= read -r first < "$f"; first="${first##*$tab}"
  if [[ $first =~ ^[0-9]+$ ]] && [ "$first" -lt $((now - 172800)) ]; then
    : > "$f.tmp"; chmod 600 "$f.tmp"
    awk -F'\t' -v c=$((now - 172800)) '$5 >= c' "$f" > "$f.tmp" && mv -f "$f.tmp" "$f"
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "${a[@]}" "$now" >> "$f"
}

# held_count <since>: held.tsv rows logged at or after <since> (the focus `held` pill, menus)
held_count() { awk -F'\t' -v s="$1" '$5 >= s + 0 { n++ } END { print n + 0 }' "$STATE_DIR/held.tsv" 2>/dev/null || echo 0; }

# snoozed <app>: its badge is snoozed (badges.sh, snooze.tsv mode hide) and the time hasn't run
# out at $NOW (the caller sets it; no fork). barsd drops the line early when the badge count
# grows, which ends the hold too. toast.sh holds its toasts; the away card skips its row.
snoozed() {
  local a m u
  [ -f "$STATE_DIR/snooze.tsv" ] || return 1
  while IFS=$'\t' read -r a m u; do   # tabs collapse in read: the count may still be empty
    u="${u##*$'\t'}"
    [ "$a" = "$1" ] && [ "$m" = hide ] && [[ $u =~ ^[0-9]+$ ]] && [ "$u" -gt "$NOW" ] && return 0
  done < "$STATE_DIR/snooze.tsv"
  return 1
}

##### Cards: catch-up (catchup.sh), focus digest (focus.sh), while you were away (away.sh) #####
# Same conventions on all three: header (h), app rows with the app-font icon (r@), GitHub rows,
# "+ k more" (m), and the last row "Open each · Dismiss".

# card_dur <var> <seconds>: "53m" / "1h 5m" (rounded, at least 1m; no fork)
card_dur() {
  local m=$(( ($2 + 30) / 60 )); [ $m -lt 1 ] && m=1
  if [ $m -ge 60 ]; then printf -v "$1" '%dh %dm' $((m / 60)) $((m % 60)); else printf -v "$1" '%dm' $m; fi
}

# card_gh <title> <body>: a GitHub event (gh_events: "Review requested · repo #1", body
# "@who — PR title") -> icon, st and label ("… · @who"), set in the caller's scope
card_gh() {
  label="$1"; [[ $2 == @*" — "* ]] && label+=" · ${2%% — *}"
  case "$1" in
    "Review requested"*) icon=󰳐 st=y ;; "CI passed"*) icon=󰄬 st=g ;; "CI failed"*) icon=󰅖 st=x ;;
    *) icon=󰊤 st=r ;;
  esac
}

# card_end <clicks>: the last row. With targets ("; "-joined): "Open each · Dismiss", a click
# opens every one, ⌥-click only dismisses; without: a plain Dismiss.
card_end() {
  if [ -n "$1" ]; then printf '󰏌\tOpen each · Dismiss\t[ "$MODIFIER" = alt ] || { %s; }\ta\n' "$1"
  else printf '󰅖\tDismiss\t\ta\n'; fi
}

# gh_events <old gh.json> <new gh.json>: new review requests and CI state changes on your PRs,
# one "title\x1fbody\x1furl" line each (gh.sh announce after a fetch; the away card against
# gh.sleep.json)
gh_events() {
  jq -r --slurpfile old "$1" '
    def short: split("/") | last;
    def who: sub("-aderant$"; "") | sub("\\[bot\\]$"; "");
    def ci: .commits.nodes[0].commit.statusCheckRollup.state // "NONE";
    ($old[0].reviews.nodes | map(.url)) as $seen
    | ($old[0].mine.nodes | map({key: .url, value: ci}) | from_entries) as $was
    | (.reviews.nodes[] | select(.url as $u | $seen | index($u) | not)
        | ["Review requested · \(.repository.nameWithOwner | short) #\(.number)",
           "@\(.author.login | who) — \(.title)", .url]),
      (.mine.nodes[] | ci as $now | $was[.url] as $before
        | select($before != null and $before != $now and ($now == "FAILURE" or $now == "ERROR"
                 or ($now == "SUCCESS" and $before != "SUCCESS")))
        | [(if $now == "SUCCESS" then "CI passed" else "CI failed" end) + " · \(.repository.nameWithOwner | short) #\(.number)",
           .title, .url])
    | join("\u001f")' "$2" 2>/dev/null
}
