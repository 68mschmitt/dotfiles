#!/usr/bin/env bash
# Cache Claude Code usage from its existing login. This script can also run
# standalone from ~/.claude. --check only checks for a login, never fetches.
set -uo pipefail

CONFIG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
CACHE="$CONFIG/.usage-cache.json"
LOCK="$CONFIG/.usage-cache.lock"
USAGE_URL="https://api.anthropic.com/api/oauth/usage"
OAUTH_BETA="oauth-2025-04-20"

read_token() {
  local query='.claudeAiOauth.accessToken | strings | select(length > 0)' keychain
  if [ "$CONFIG" = "$HOME/.claude" ] && command -v security >/dev/null 2>&1; then
    if keychain=$(security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null |
        jq -er "$query" 2>/dev/null); then
      printf '%s' "$keychain"
      return
    fi
  fi
  [ -f "$CONFIG/.credentials.json" ] && jq -er "$query" "$CONFIG/.credentials.json" 2>/dev/null
}

if [ "${1:-}" = --check ]; then
  read_token >/dev/null
  exit $?
fi

umask 077
now=$(date +%s)
interval="${TMUX_USAGE_CLAUDE_REFRESH_SECONDS:-120}"
if ! [[ "$interval" =~ ^[1-9][0-9]*$ ]]; then interval=120; fi
minimum=60
if [ "$interval" -lt "$minimum" ]; then minimum="$interval"; fi
if [ "${1:-}" = --manual ]; then interval="$minimum"; fi
[ -d "$CONFIG" ] || exit 0

if ! mkdir "$LOCK" 2>/dev/null; then
  lock_ts=$(stat -c %Y "$LOCK" 2>/dev/null || stat -f %m "$LOCK" 2>/dev/null || echo 0)
  if [ $((now - lock_ts)) -lt 60 ]; then exit 0; fi
  rmdir "$LOCK" 2>/dev/null || exit 0
  mkdir "$LOCK" 2>/dev/null || exit 0
fi
trap 'rm -f "$CACHE.$$"; rmdir "$LOCK" 2>/dev/null' EXIT

# Check freshness under the lock, including attempts that failed. ts always
# refers to the last successful reading, never the start of a cooldown.
previous=$(jq -ce 'select(type == "object")' "$CACHE" 2>/dev/null) || previous='{}'
if jq -e --argjson now "$now" --argjson interval "$interval" --argjson min "$minimum" '
  def seconds: (tonumber? // 0) | if . > 10000000000 then . / 1000 else . end;
  (.cooldownUntil | seconds) > $now or
  ($now - ((.attemptedAt // .ts) | seconds) < $min) or
  ($now - (.ts | seconds) < $interval and (.text != null or .meters != null))
' <<<"$previous" >/dev/null; then exit 0; fi

write_cache() {
  [ -n "$1" ] && printf '%s\n' "$1" >"$CACHE.$$" && mv "$CACHE.$$" "$CACHE"
}

record_attempt() {
  write_cache "$(jq -c --argjson now "$now" --argjson cooldown "${1:-0}" --arg error "${2:-}" '
    . + {attemptedAt: $now, cooldownUntil: $cooldown}
    | if $error != "" then .error = $error else . end' <<<"$previous")"
}

token=$(read_token) || exit 0
record_attempt || exit 0
response=$(curl -s --max-time 8 -w '\n%{http_code}' "$USAGE_URL" \
  -H @- -H "anthropic-beta: $OAUTH_BETA" -H "Accept: application/json" \
  -H "Content-Type: application/json" 2>/dev/null <<<"Authorization: Bearer $token") || exit 0
case "${response##*$'\n'}" in
  429) record_attempt "$((now + 900))"; exit 0 ;;
  401|403) record_attempt 0 auth_required; exit 0 ;;
  200) ;;
  *) exit 0 ;;
esac

# Keep the old spend text for other readers. Reported subscription windows
# give accounts without a credits budget a usable meter as well.
next=$(jq -ce --argjson now "$now" '
  def money:
    (. * 100 | round) as $c | ($c / 100 | floor) as $d | ($c % 100) as $r
    | if $r == 0 then "$\($d)"
      else "$\($d).\(if $r < 10 then "0" else "" end)\($r)" end;
  def amount: .amount_minor / pow(10; .exponent // 2);
  def credits:
    if .spend.used and .spend.limit then
      .spend | {used: (.used | amount), limit: (.limit | amount),
        percent, resetAt: .resets_at, enabled: (.enabled != false)}
    elif .extra_usage then
      .extra_usage | pow(10; .decimal_places // 2) as $scale |
      {used: ((.used_credits // 0) / $scale), limit: ((.monthly_limit // 0) / $scale),
        percent: .utilization, resetAt: .resets_at, enabled: (.is_enabled != false)}
    else null end
    | if .percent == null and .limit > 0 then .percent = (100 * .used / .limit) else . end;
  def window($seconds):
    if (.utilization | type) == "number" then
      {remainingPercent: (100 - .utilization), windowSeconds: $seconds, resetsAt: .resets_at}
    else null end;
  {ts: $now, attemptedAt: $now, cooldownUntil: 0, credits: credits,
    meters: ({primary: (.five_hour | window(18000)), weekly: (.seven_day | window(604800))}
             | with_entries(select(.value != null)))}
  | if .credits.enabled == false then .text = "credits off"
    elif (.credits.percent | type) == "number" then
      .text = "credits \(.credits.used | money)/\(.credits.limit | money) (\(.credits.percent | round)%)"
    elif (.meters | length) == 0 then empty
    else . end' <<<"${response%$'\n'*}" 2>/dev/null) || exit 0
write_cache "$next"
