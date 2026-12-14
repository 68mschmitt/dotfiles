#!/usr/bin/env bash
# The tracked client owns the lock, refresh interval and cooldown.
set -uo pipefail
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/tmux-usage-lib.sh"
export TMUX_USAGE_CLAUDE_REFRESH_SECONDS="$(tmux_usage_refresh_seconds claude)"
exec "$TMUX_USAGE_CLAUDE_CLIENT" "$@"
