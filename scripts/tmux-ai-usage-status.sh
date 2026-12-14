#!/usr/bin/env bash
# Resolve authenticated providers once. Only cache paths and refresh intervals
# go to the renderer; the clients do their own throttled network I/O.
set -uo pipefail
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/tmux-usage-lib.sh"
tmux_usage_load_config
only=""
if [ "${1:-}" = plain ]; then only="${2:-}"; fi

refresh() {
  (nohup "$SCRIPT_DIR/tmux-$1-refresh.sh" </dev/null >/dev/null 2>&1 &) >/dev/null 2>&1
}

export TMUX_USAGE_OPENAI_CACHE="" TMUX_USAGE_CLAUDE_CACHE="" TMUX_USAGE_NOTIFY
if [ "$only" != claude ] && tmux_usage_has_openai_auth; then
  export TMUX_USAGE_OPENAI_CACHE="$(tmux_usage_openai_cache_path)"
  export TMUX_USAGE_OPENAI_SECONDS="$(tmux_usage_refresh_seconds openai)"
  refresh openai
fi
if [ "$only" != openai ] && tmux_usage_has_claude_auth; then
  export TMUX_USAGE_CLAUDE_CACHE="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.usage-cache.json"
  export TMUX_USAGE_CLAUDE_SECONDS="$(tmux_usage_refresh_seconds claude)"
  refresh claude
fi
if [ -z "$TMUX_USAGE_OPENAI_CACHE$TMUX_USAGE_CLAUDE_CACHE" ] && [ "${1:-}" != dashboard ]; then
  exit 0
fi
exec python3 "$SCRIPT_DIR/tmux_ai_usage.py" "$@"
