#!/usr/bin/env bash
# Plain output for standalone callers.
exec "$(dirname -- "$0")/tmux-ai-usage-status.sh" plain claude
