#!/usr/bin/env bash
# Waybar's little AI fuel buddy, backed by the same cache/refresh policy as tmux.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# Waybar doesn't inherit .zshrc's PATH. Use this host's managed Node toolchain
# when Codex isn't otherwise visible, so we resolve the same cache as tmux.
if ! command -v codex >/dev/null 2>&1 && [ -x "$HOME/.local/share/pi-node/current/bin/codex" ]; then
  export PATH="$HOME/.local/share/pi-node/current/bin:$PATH"
fi
# shellcheck source=tmux-usage-lib.sh
. "$SCRIPT_DIR/tmux-usage-lib.sh"

case "${1:-}" in
  toggle)
    python3 "$SCRIPT_DIR/waybar-openai-status.py" --toggle || exit
    # Update every monitor together. Must match waybar-openai-module.json's signal.
    pkill -RTMIN+8 -x waybar 2>/dev/null || true
    exit 0
    ;;
  refresh)
    "$SCRIPT_DIR/tmux-openai-refresh.sh" >/dev/null 2>&1
    pkill -RTMIN+8 -x waybar 2>/dev/null || true
    exit 0
    ;;
esac

if ! tmux_usage_has_openai_auth; then
  printf '{"text":"","class":"unavailable"}\n'
  exit 0
fi

# Rendering never waits for network I/O. The shared refresher owns locking,
# configured intervals, authentication and backoff for both bars.
(nohup "$SCRIPT_DIR/tmux-openai-refresh.sh" >/dev/null 2>&1 &) >/dev/null 2>&1

exec python3 "$SCRIPT_DIR/waybar-openai-status.py" \
  "$(tmux_usage_openai_cache_path)" "$(tmux_usage_refresh_seconds openai)"
