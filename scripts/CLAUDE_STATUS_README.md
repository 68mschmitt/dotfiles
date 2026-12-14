# AI usage in tmux

The Carbonfox bar shows **remaining** quota. A typical expanded reading:

```text
OpenAI 5h ●●●●○ 86% ↻3h42m │ 7d ●●●○○ 64% ↻2d13h  Claude credits ●●○○○ 48%
```

`5h` and `7d` are window lengths; `↻` counts down to a reset. Compact mode
shows the lowest remaining percentage per provider. Cyan means at least 50%,
violet below 50%, orange at 25%, pink at 10% and red at zero. Gray `~` values
are last-known readings. `↻pending` means a reset passed but no new reading
has confirmed the refill.

## Controls

| Control | Action |
| --- | --- |
| Click a usage segment, `Ctrl+Space u` or `Ctrl+Space a u` | Open the usage popup |
| `Ctrl+Space U` | Cycle auto → compact → expanded for this tmux session |
| `r` in the popup | Request a background refresh |
| `h` | Switch between details and history |
| `j` / `k` | Scroll a short popup |
| `q` / `Esc` | Close |

Auto mode switches to compact below 125 columns. Even expanded mode
falls back to compact when the full meters would crowd out the window list.
The popup shows the last successful update, local reset times, and credit
spend when available. Pacing compares percentage remaining with the share
of window time remaining. Within five percentage points is **on pace**;
above is **comfortable**, below is **heavy consumption**. This comparison
requires a fresh reading and a known window length and reset.

## Setup

Use tmux 3.8+, a Nerd Font, Python 3 with SQLite, Bash, jq and curl. The
tmux config assumes a checkout at `~/projects/dotfiles`. After updating,
reload with `tmux source-file ~/.tmux.conf`. Each provider is optional.

- **OpenAI:** Run `codex login`. The [Codex helper](tmux-openai-codex-usage.py)
  reads subscription limits and shares its cache with [Waybar](WAYBAR_OPENAI_README.md).
  See the [main README](../README.md#tmux) for legacy login and cache overrides.
- **Claude:** Use `/login` in Claude Code. The [client](../claude/.claude/statusline-usage.sh)
  checks the default macOS Keychain entry, then the file at
  `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json`. A custom directory
  uses its own file. The adjacent `.usage-cache.json` holds usage, not tokens.
  Claude spend is converted to credits left. When credits aren't available,
  the bar uses any reported five-hour and seven-day subscription windows.

An absent login hides its segment. After `login required`, sign in again
and press `r` in the popup. Standalone `tmux-openai-status.sh` and
`tmux-claude-status.sh` print plain readings with cache age for diagnostics.

## Refresh, alerts and history

The 10-second status redraw reads local caches. Separate background clients
lock per provider, normally refresh every 120 seconds, and pause for 15
minutes after HTTP 429. A manual check can run earlier but still respects
the cooldown and a minimum spacing of 60 seconds or the configured interval,
whichever is shorter. A failed attempt never advances the successful reading
timestamp. A reading becomes stale after three refresh intervals (minimum
five minutes), during a cooldown, or once a reset passes.

Copy [tmux-usage.conf.example](tmux-usage.conf.example) to
`~/.config/tmux-usage/config` to change intervals or set `TMUX_USAGE_NOTIFY=0`
to silence alerts. The first available config wins: `$TMUX_USAGE_CONFIG`,
`$XDG_CONFIG_HOME/tmux-usage/config` (default above), then `scripts/tmux-usage.conf`.
Environment variables override the file.

While the tmux bar is visible, each fresh reading is recorded once in
`${XDG_STATE_HOME:-$HOME/.local/state}/tmux-usage/history.sqlite3`. The first
reading establishes a baseline. Drops through 25%, 10%, 5% and zero trigger
temporary messages once per threshold per cycle. A jump across several
thresholds gives one message. For credits without a reset time, a rise of
at least 25 percentage points starts a new cycle.

The local database keeps 30 days of timestamps, meter labels, percentages,
reset times and low-water marks. Charts average remaining quota per time
bucket; dots mark gaps. “Pts used” sums observed drops in each cycle's
low-water mark, excluding refills. It can exceed 100 across several cycles.
No usage is estimated for missed resets. Delete the database to clear local
history and start new alert baselines.

Offline tests: `python3 -m unittest discover -s scripts/tests`.
