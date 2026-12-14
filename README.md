# Dotfiles

Personal configuration files managed with GNU Stow.

## Overview

This repository contains configuration files for my development environment, including:

- **Neovim** - Modern Vim-based text editor with Lua configuration
- **Tmux** - Terminal multiplexer for managing multiple terminal sessions
- **Waybar** - [OpenAI fuel widget](scripts/WAYBAR_OPENAI_README.md) sharing the tmux usage cache
- **Ghostty** - Terminal emulator configuration
- **Yabai** - Tiling window manager for macOS
- **Skhd** - Simple hotkey daemon for macOS keyboard shortcuts
- **Pi** - Coding agent settings, extensions and prompts
- **Prime Agent** - Agent defaults and status extensions
- **Claude Code** - Global agent settings, statusline and subagents
- **Scripts** - Utility scripts for wallpaper management, Git setup, and QoL improvements
- **Plover** - Stenography dictionary

Package installation (Homebrew, etc.) is intentionally **not** managed by this
repo — it only manages dotfiles/config, deployed via GNU Stow.

## Quick Start

```bash
# Clone the repository
git clone https://github.com/68mschmitt/dotfiles.git ~/.dotfiles
cd ~/.dotfiles

# Deploy dotfiles using GNU Stow
./stow-dots.sh
```

## Installation

Use GNU Stow to symlink configurations into your home directory:

```bash
./stow-dots.sh
```

This creates symlinks for every top-level package in this repo (`neovim`,
`tmux`, `ghostty`, `scripts`, `plover`, `pi`, `prime`, `claude`), plus the macOS-specific
packages under `mac/` (`skhd`, `yabai`) when run on macOS. On first run it
also seeds the wallpaper config (`~/.config/my-wallpapers/`) automatically.
The optional [Waybar widget](scripts/WAYBAR_OPENAI_README.md#waybar-wiring)
has a small integration step for an existing JaKooLit/Catppuccin bar.

Options:
- `--dry-run` - Preview changes without creating symlinks
- `--restow` - Refresh existing symlinks
- `--unstow` - Remove all symlinks
- `--adopt` - Move existing files into the repository (use with caution)
- `--target PATH` - Override target directory (default: `$HOME`)

## Structure

```
dotfiles/
├── mac/                    # macOS-specific configurations
│   ├── skhd/               # Keyboard shortcuts
│   └── yabai/              # Window manager settings
├── neovim/                 # Neovim configuration
│   └── .config/nvim/
│       ├── lua/             # Lua configuration modules
│       ├── snippets/        # Code snippets
│       └── init.lua         # Main config entry point
├── tmux/                   # Tmux configuration
│   └── .tmux.conf
├── ghostty/                # Ghostty terminal configuration
│   └── .config/ghostty/config
├── pi/                     # Pi coding agent configuration
│   └── .pi/
│       ├── agent/
│       │   ├── settings.json    # Core agent settings
│       │   ├── agents/          # Subagent definitions
│       │   ├── extensions/      # Custom TS extensions
│       │   ├── prompts/         # Prompt templates + assets
│       │   └── skills/          # Agent skills
│       └── voice/config.json    # pi-voice TTS settings
├── prime/                  # Prime Agent configuration
│   └── .prime/agent/
│       ├── settings.json          # Core agent settings
│       ├── extensions/            # Custom TS extensions
│       └── harness/               # Continual harness config
├── claude/                 # Claude Code (global) configuration
│   └── .claude/
│       ├── settings.json          # Global agent settings
│       ├── statusline-command.sh  # Statusline renderer
│       ├── statusline-usage.sh    # Background usage/credits fetcher
│       ├── agents/                # Subagent definitions
│       └── commands/              # Custom slash commands
├── scripts/                # Utility scripts
│   └── .scripts/
│       ├── wallpaper-scripts/  # Dynamic wallpaper management
│       ├── git-related/        # Git setup utilities
│       ├── qol/                 # Quality of life scripts
│       └── fun/                 # Entertainment scripts
├── plover/                 # Plover stenography dictionary
└── stow-dots.sh            # GNU Stow deployment script
```

## Key Features

### Neovim

Lua-based configuration featuring:
- LSP support with completion (nvim-cmp)
- GitHub Copilot integration
- DAP debugging
- Snacks.nvim for dashboard, picker, and notifications
- Treesitter syntax highlighting
- Git integration
- Custom statusline
- Personal Knowledge Management (PKM) workflow

### Window Management (macOS)

**Yabai** tiling window manager with:
- BSP layout by default
- Custom padding and gaps
- 50pt top padding, 20pt other sides

**Skhd** keyboard shortcuts:
- `cmd + return` - Open Ghostty terminal
- `cmd + b` - Open Chrome
- `cmd + arrow keys` - Focus windows
- `cmd + ctrl + arrow keys` - Swap windows
- `cmd + shift + space` - Toggle float
- `cmd + shift + e` - Balance window sizes
- `cmd + ctrl + w` - Change wallpaper
- `cmd + ctrl + b` - Blacklist current wallpaper

### Wallpaper Management

Automatic wallpaper rotation with blacklist support, under
`scripts/.scripts/wallpaper-scripts/`:

- `init-wallpaper.sh` - One-time setup: seeds `~/.config/my-wallpapers/`
  from the checked-in defaults (run automatically by `stow-dots.sh` the
  first time; safe to re-run manually too)
- `set-random-wallpaper.sh` - Set random wallpaper from collection
- `blacklist-wallpaper.sh` - Add current wallpaper to blacklist
- `loop-wallpapers.sh` - Automatic rotation daemon
- `pull-wallpapers.sh` - Clone/update configured wallpaper source repos
- macOS only (uses `osascript`)

The checked-in files under `default-configs/` are just templates; your
actual config, blacklist, and current-wallpaper state live untracked in
`~/.config/my-wallpapers/` so day-to-day wallpaper changes never touch git.

### Pi Coding Agent

Only *declarative* pi config is tracked. Machine-local state and secrets stay
out of the repo (see `.gitignore`):

| Tracked | Deliberately untracked |
| --- | --- |
| `agent/settings.json` | `agent/auth.json` — **API credentials** |
| `agent/agents/`, `extensions/`, `prompts/`, `skills/` | `agent/sessions/`, `run-history.jsonl` — transcripts/logs |
| `voice/config.json` | `agent/trust.json` — per-machine trust decisions |
| | `agent/models-store.json`, `.claude-usage-cache.json`, `.openai-usage-cache.json` — caches |
| | `agent/npm/` — pi-managed installs of `settings.json` `packages` |
| | `voice/cache/`, `voice/manifest.json` — ~800MB TTS model weights |
| | `octo-review/` — review history + blind-spot profile (self-healing) |

After cloning, run `./stow-dots.sh`, then start pi once so it reinstalls the
declared `packages` and re-authenticates (`/login`).

### Prime Agent

Only declarative Prime Agent config is tracked. Machine-local state and secrets
stay out of the repo (see `.gitignore`):

| Tracked | Deliberately untracked |
| --- | --- |
| `agent/settings.json` | `agent/auth.json` — **API credentials** |
| `agent/extensions/` | `agent/sessions/`, `agent/session-artifacts/` — transcripts/kernel state |
| `agent/harness/` | `agent/logs/`, `agent/daemon-workers/`, `agent/session-leases/` — runtime state |
| | `agent/kernel-venv/` — generated Python environment |
| | `agent/telemetry.json`, `agent/.openai-usage-cache.json` — machine-local IDs/caches |

After cloning, run `./stow-dots.sh`, then start Prime Agent and authenticate
(`/login`).

### Claude Code

Global (`~/.claude`) config only — per-project `.claude/` dirs stay with their
own repos. `~/.claude` is a *real* directory that Claude Code fills with
runtime state, so this package deliberately does **not** fold it into a single
symlink: stow links only the tracked files below and leaves everything else
alone.

| Tracked | Deliberately untracked |
| --- | --- |
| `settings.json` | `projects/`, `sessions/`, `history.jsonl` — transcripts/state |
| `statusline-command.sh` | `~/.claude.json` — account, per-project history, MCP state |
| `statusline-usage.sh` | `daemon*`, `jobs/`, `shell-snapshots/` — runtime state |
| `agents/` — subagent definitions | `cache/`, `*-cache.json`, `policy-limits.json` — caches |
| `commands/` — custom slash commands | `remote-settings.json`, `settings.local.json` — server/per-machine |

`statusline-usage.sh` uses Claude Code's existing login from the macOS Keychain
or the local `.credentials.json` on Linux and macOS. Run `./stow-dots.sh`
and authenticate in `claude` with `/login`. The tmux integration calls the
tracked helper directly, including on hosts where Claude isn't stowed.

### Tmux

Terminal multiplexer configuration:
- `C-Space` prefix (instead of C-b)
- Vi mode keybindings
- Carbonfox theme with rounded status segments, automatic window icons, and dimmed inactive panes
- Claude/OpenAI usage segments that render only when host auth is present
- Image support for Neovim

Use tmux 3.8+ and a Nerd Font for the pane controls and icons. Press
`Ctrl+Space` then `a` to open the floating dashboard. Its tools start in the
active pane's directory.

| Dashboard key | Action |
| --- | --- |
| `t` / `e` | Open a floating shell or Neovim |
| `g` | Open LazyGit, or show Git status and recent commits if unavailable |
| `b` | Open btop |
| `u` | Show AI usage, pacing, reset times and history |
| `w` | Browse windows and panes |
| `m` / `j` | Toggle the pane mark or bring the marked pane here from another window |
| `q` | Close the dashboard |

**AI usage:** Click the meters or press `Ctrl+Space` then `u`. Inside the
popup, `r` requests a refresh, `h` toggles 24-hour, 7-day and 30-day history,
and `q` closes it. `Ctrl+Space` then `U` cycles automatic, compact and expanded
layouts. Both providers show **percent remaining**; `~` marks cached readings
awaiting confirmation. See [usage setup and alert settings](scripts/CLAUDE_STATUS_README.md).

The OpenAI metric prefers a local **Codex CLI** ChatGPT login when Codex and
Python 3 are installed. Run `codex login` and sign in to the same Plus/Pro account
you use in OpenCode. Quotas come from Codex's `account/rateLimits/read` API, which
refreshes its own OAuth credentials; no model requests are made. OpenCode's native
**Sign in with ChatGPT** token cannot read the legacy quota endpoint, and OpenCode
V2 no longer updates its old `auth.json` file.

Usage is cached in `$CODEX_HOME/.tmux-openai-usage-cache.json` (default
`~/.codex/.tmux-openai-usage-cache.json`) and refreshed in the background every two
minutes while the bar is visible. An expired/rejected login shows **OpenAI login
required** instead of old percentages; run `codex login` again to reconnect.
There are no hard-coded Plus/Pro allowances. Hosts without a Codex login retain
the legacy OpenCode/pi OAuth integration. `OPENAI_AUTH_PATH` or `PI_AUTH_PATH`
explicitly selects that legacy integration; `OPENAI_USAGE_CACHE_PATH` overrides
the cache location for either source.

Offline regression tests: `python3 -m unittest discover -s scripts/tests`.

## Scripts

### Wallpaper Scripts

Located in `scripts/.scripts/wallpaper-scripts/` — see
[Wallpaper Management](#wallpaper-management) above.

### Git Scripts

Located in `scripts/.scripts/git-related/`:
- `git-setup-personal.sh` - Configure personal Git remote/identity for a repo
- `git-autocommit.sh` / `setup-git-autocommit.sh` - AI-generated commit messages via Ollama
- `pull-latest-for-all.sh` - `git pull` across every repo one level deep

### QoL Scripts

Located in `scripts/.scripts/qol/`:
- `ytplay.sh` - Play YouTube videos
- `yt-audio.sh` - Play/download YouTube audio

### Fun Scripts

Located in `scripts/.scripts/fun/`:
- `cowsay-loop.sh` - Endless wisdom from the cow
- `cowfetch` - fastfetch with colorful cowsay ASCII art (via lolcat)
- `fastfetch_demo.sh` - Demo of fastfetch's output styles

## Customization

### Adding New Dotfiles

1. Create a new directory in the repository root
2. Structure it to mirror your home directory
3. Run `./stow-dots.sh --restow` to update symlinks

Example for adding `.gitconfig`:
```bash
mkdir -p git
cp ~/.gitconfig git/.gitconfig
./stow-dots.sh --restow
```

## Requirements

- **GNU Stow**
- **macOS** for the `mac/` packages (skhd, yabai) and the wallpaper scripts
  (they use `osascript`); the rest (neovim, tmux, ghostty, pi, claude, plover,
  git/qol/fun scripts) is platform-agnostic
- **jq** for the Claude Code statusline (`claude/.claude/statusline-*.sh`)

## Maintenance

### Refresh Symlinks

After making changes to the repository:
```bash
./stow-dots.sh --restow
```

## Notes

- The repository uses GNU Stow for symlink management; package installation
  (Homebrew/apt/etc.) is out of scope for this repo
- macOS-specific configs are isolated in the `mac/` directory
- Neovim uses Lazy.nvim for plugin management

## License

Personal use. Feel free to fork and modify for your own setup.
