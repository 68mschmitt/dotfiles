#!/bin/bash
# GitHub island: gh.reviews (PRs waiting for your review) + gh.prs (your open
# PRs, icon coloured by the worst CI state). One GraphQL call via `gh`, cached
# in ~/.cache/sketchybar/gh.json; refresh interval set by providers.sh.
# Popup: review queue, your PRs with CI/review state (click = open, ⌥ = checks),
# unread notifications, refresh.
source "$HOME/.config/sketchybar/plugins/lib.sh"
handle_hover && exit 0
CACHE="$STATE_DIR/gh.json"
SINCE="$STATE_DIR/gh_offline_since"   # epoch of the first failed fetch; removed on success
QUERY='query {
  viewer { login }
  reviews: search(query: "is:pr is:open review-requested:@me archived:false", type: ISSUE, first: 6) {
    issueCount
    nodes { ... on PullRequest { number title url updatedAt isDraft repository { nameWithOwner } author { login } } }
  }
  mine: search(query: "is:pr is:open author:@me archived:false sort:updated-desc", type: ISSUE, first: 6) {
    issueCount
    nodes { ... on PullRequest { number title url updatedAt isDraft reviewDecision
      repository { nameWithOwner }
      commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } } }
  }
}'

fetch() {
  mkdir -p "$STATE_DIR"
  local data notif
  data="$(gh api graphql -f query="$QUERY" 2>/dev/null)" || {
    echo offline > "$STATE_DIR/gh_status"; [ -f "$SINCE" ] || date +%s > "$SINCE"; return 1; }
  notif="$(gh api 'notifications?per_page=100' --jq length 2>/dev/null || echo 0)"
  jq --argjson n "${notif:-0}" --arg ts "$(date +%s)" '.data + {notifications: $n, ts: ($ts | tonumber)}' <<< "$data" > "$CACHE.$$" || return 1
  [ -f "$CACHE" ] && announce "$CACHE" "$CACHE.$$"
  mv "$CACHE.$$" "$CACHE" && echo ok > "$STATE_DIR/gh_status" && rm -f "$SINCE"
}

# freshness <cache ts>: "offline", "old" (older than 3x the poll interval for the
# power profile) or "" when fresh.
freshness() {
  local i; case "$(power_profile)" in battery) i=300 ;; lowpower) i=900 ;; *) i=120 ;; esac
  if [ "$(cat "$STATE_DIR/gh_status" 2>/dev/null)" = offline ]; then echo offline
  elif [ $(( $(date +%s) - ${1:-0} )) -gt $(( 3 * i )) ]; then echo old; fi
}

# status_row <cache ts>: the popup's yellow second row while stale, else nothing.
status_row() {
  local f='+%-I:%M %p' since
  case "$(freshness "$1")" in
    offline) since=$(cat "$SINCE" 2>/dev/null || date +%s)
             [ $(( $(date +%s) - since )) -ge 86400 ] && f='+%a %-I:%M %p'
             printf '󰅤\tOffline since %s · cached %s ago\t\ty' "$(date -r "$since" "$f")" "$(human_age "$1")" ;;
    old)     printf '󰅤\tData is %s old\t\ty' "$(human_age "$1")" ;;
  esac
}

# announce <old> <new>: new review requests and CI state changes on your PRs
# become a notification card (first event shown, "+N" for the rest; in a call or a focus
# block each one is posted singly: toast.sh holds it, except a CI failure during focus, 05 D2).
announce() {
  local events
  events="$(jq -r --slurpfile old "$1" '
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
    | join("\u001f")' "$2" 2>/dev/null)"
  [ -n "$events" ] || return 0
  local n title body url
  if in_call || in_focus; then   # one by one: the catch-up card / focus digest list them singly
    while IFS=$'\x1f' read -r title body url; do
      "$HOME/.config/sketchybar/plugins/toast.sh" post "GitHub" "$title" "$body" "open $url" "GitHub Desktop"
    done <<< "$events"; return 0
  fi
  n=$(printf '%s\n' "$events" | wc -l | tr -d ' ')
  IFS=$'\x1f' read -r title body url <<< "$(printf '%s\n' "$events" | head -1)"
  [ "$n" -gt 1 ] && title="$title (+$((n - 1)))"
  "$HOME/.config/sketchybar/plugins/toast.sh" post "GitHub" "$title" "$body" "open $url" "GitHub Desktop"
}

render() {
  [ -f "$CACHE" ] || { [ "$(freshness 0)" = offline ] && sketchybar --set gh.stale drawing=on; return; }
  IFS=$'\x1f' read -r reviews mine worst ts <<< "$(jq -r '
    [.reviews.issueCount, .mine.issueCount,
     ([.mine.nodes[].commits.nodes[0].commit.statusCheckRollup.state // "NONE"]
      | if index("FAILURE") or index("ERROR") then "FAILURE"
        elif index("PENDING") or index("EXPECTED") then "PENDING" else "SUCCESS" end), (.ts // 0)]
    | map(tostring) | join("\u001f")' "$CACHE")"
  rc=$WHITE; [ "${reviews:-0}" -gt 0 ] && rc=$YELLOW
  case "$worst" in FAILURE) pc=$RED ;; PENDING) pc=$YELLOW ;; *) pc=$GREEN ;; esac
  [ "${mine:-0}" -eq 0 ] && pc=$GREY
  lc=$WHITE sd=off   # stale: grey counts + the cloud-off mark at the island's right end
  [ -n "$(freshness "$ts")" ] && rc=$GREY pc=$GREY lc=$GREY sd=on
  sketchybar $(anim) --set gh.reviews label="${reviews:-0}" icon.color="$rc" label.color="$lc" \
                     --set gh.prs label="${mine:-0}" icon.color="$pc" label.color="$lc" \
                     --set gh.stale drawing=$sd
}

popup() {
  local refresh="+sketchybar --set gh.prs.row.1 label='Refreshing…'; NAME=gh.reviews SENDER=refresh $0" ts
  ts=$(jq -r '.ts // 0' "$CACHE" 2>/dev/null); ts=${ts:-$(date +%s)}
  {
    jq -r --arg now "$(date +%s)" --arg st "$(status_row "$ts")" '
      # compact rows: "repo #123 · @author · 2h — title…" (title gets what is left of ~72 chars)
      def short: split("/") | last;
      def who: sub("-aderant$"; "") | sub("\\[bot\\]$"; "");
      def ago: ((($now | tonumber) - (fromdateiso8601)) | if . < 3600 then "\(. / 60 | floor)m"
               elif . < 86400 then "\(. / 3600 | floor)h" else "\(. / 86400 | floor)d" end);
      def fit($head; $title): $head as $h            # the head is never cut
        | (72 - ($h | length) - 3) as $room
        | if $room < 10 then $h
          else "\($h) — \($title | if length > $room then .[0:$room - 1] + "…" else . end)" end;
      def row($i; $l; $c; $s): [$i, $l, $c, $s] | join("\t");
      row("󰊤"; "\(.viewer.login) · \(.notifications) unread"; "open https://github.com/notifications"; "h"),
      ($st | select(length > 0)),
      row(""; "REVIEW REQUESTED · \(.reviews.issueCount)"; ""; "s"),
      (.reviews.nodes[] | row(if .isDraft then "󰏫" else "󰳐" end;
         fit("\(.repository.nameWithOwner | short) #\(.number) · @\(.author.login | who) · \(.updatedAt | ago)"; .title);
         "open \(.url)"; if .isDraft then "m" else "r" end)),
      (if .reviews.issueCount > (.reviews.nodes | length) then
         row("󰅂"; "\(.reviews.issueCount - (.reviews.nodes | length)) more in your review queue";
             "open https://github.com/pulls/review-requested"; "a") else empty end),
      row(""; "YOUR PULL REQUESTS · \(.mine.issueCount)"; ""; "s"),
      (.mine.nodes[] | (.commits.nodes[0].commit.statusCheckRollup.state // "NONE") as $ci
       | ({"APPROVED": "approved", "CHANGES_REQUESTED": "changes", "REVIEW_REQUIRED": "needs review"}[.reviewDecision // ""]
          // (if .isDraft then "draft" else "open" end)) as $rev
       | row(if $ci == "SUCCESS" then "󰄬" elif $ci == "FAILURE" or $ci == "ERROR" then "󰅖"
             elif $ci == "NONE" then "󰄱" else "󰔟" end;
           fit("\(.repository.nameWithOwner | short) #\(.number) · \($rev)"; .title);
           "[ \"$MODIFIER\" = alt ] && open \(.url)/checks || open \(.url)";
           if $ci == "SUCCESS" then "g" elif $ci == "FAILURE" or $ci == "ERROR" then "x"
           elif $ci == "NONE" then "r" else "y" end))
    ' "$CACHE" 2>/dev/null
    printf '󰑓\tRefresh · updated %s ago\t%s\ta\n' "$(human_age "$ts")" "$refresh"
    printf '󰌌\t⌥-click a PR: open its checks\t\tm\n'
  } | fill_popup gh.prs 20 "${1:-toggle}"
}

case "$SENDER" in
  mouse.clicked) [ -f "$CACHE" ] && popup || { fetch && render && popup; } ;;
  refresh) fetch; render; popup keep ;;
  *) [ "$NAME" = gh.prs ] && { fetch; render; } ;;   # gh.prs owns the polling
esac
