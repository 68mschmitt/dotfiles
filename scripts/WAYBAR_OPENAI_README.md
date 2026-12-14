# OpenAI fuel buddy

A little robot with five fuel pips, percentage **remaining**, and the actual
quota-window label. Designed for the Catppuccin Mocha Waybar.

- Lavender at ≥50%, mauve below 50%, peach at ≤25%, rose at ≤10%;
  at zero the robot naps (`zZ`).
- Compact mode follows the lowest remaining percentage when two windows exist.
- Hover for every window, refill countdowns/local times, cache age, and a pacing
  hint comparing remaining quota with remaining time.
- Click to expand/collapse percentages and reset countdowns on all monitors.
- Right-click to request a refresh under the existing tmux refresh/backoff policy.
- Cached/expired readings are muted and prefixed with `~`; a reset never invents
  a full tank. Missing auth hides the widget; expired auth shows `login`.

`waybar-openai-status.sh` uses `tmux-usage-lib.sh` and `tmux-openai-refresh.sh`.
Both bars share the cache, refresh interval, single-flight lock and the
`ai_usage.py` calculations for window labels, remaining percentages, pacing
and freshness. Python 3 renders JSON/Pango using only its standard library.
Expanded mode is stored in `$XDG_CACHE_HOME/waybar/openai-detail`
(default `~/.cache/waybar/openai-detail`).
The launcher also finds Codex in this host's `~/.local/share/pi-node/current/bin`
when Waybar's desktop-session PATH doesn't include the interactive shell tools.

## Waybar wiring

This is an optional addition to an existing JaKooLit/Catppuccin Mocha Waybar.
It uses the same authenticated Codex setup as the tmux metric, plus Python 3
and a Nerd Font. The paths below assume this repo is at `~/projects/dotfiles`,
as in the tmux configuration; adjust the paths in the module file if you clone
elsewhere. This desktop integration is configured separately from `stow-dots.sh`.

1. Include the tracked module definition from `~/.config/waybar/UserModules`
   (the active JaKooLit config already includes `UserModules`). Merge this
   property with any existing modules/includes:

```json
{
  "include": [
    "$HOME/projects/dotfiles/scripts/waybar-openai-module.json"
  ]
}
```

2. In the active `~/.config/waybar/config`, insert these entries in
   `modules-right`, between `tray` and `network#speed`:

```json
"custom/openai-usage",
"custom/separator#dot-line",
```

3. Link the tracked CSS into the widget style directory:

```sh
mkdir -p "$HOME/.config/waybar/style/widgets"
ln -s "$HOME/projects/dotfiles/scripts/waybar-openai-usage.css" \
  "$HOME/.config/waybar/style/widgets/openai-usage.css"
```

4. Add this import after the Catppuccin palette import in the active
   `~/.config/waybar/style.css`:

```css
@import "../waybar/style/widgets/openai-usage.css";
```

5. Reload Waybar:

```sh
pkill -USR2 -x waybar
```

The module definition, renderer and stylesheet now load directly from this
checkout. On the current host, the active layout is `configs/[TOP] Default`
and the active style is `style/[0 VERTICAL] [Catpuccin] Mocha.css`, both selected
by Waybar's existing `config` and `style.css` symlinks.

Signal 8 must agree with the shell script and be unused by other modules.
