#!/usr/bin/python3 -I
"""Auto-assign Rift global workspaces to whatever displays are connected.

  built-in display      -> workspaces 1-3
  1st external (by x)   -> workspaces 4-6
  2nd external          -> workspaces 7-9
  (no matching external -> falls back to the built-in display)

Rewrites the block between the BEGIN/END markers in ~/.config/rift/config.toml
(Rift hot-reloads it). Triggered by sketchybar's display_change event and at
Rift startup.

Plugging a monitor in is already slow (macOS + Rift reconcile every window,
10-30s), so this tries hard not to add a second Rift reload on top:
  - rules are sticky: a monitor stays in its slot's preference list after it is
    unplugged (Rift falls back to "builtin" on its own), so unplugging and
    re-plugging a known monitor never rewrites the config.
  - display_change fires several times per plug; only the last run of a burst
    does anything, and it waits until Rift reports a stable display set.
In the dotfiles repo a git clean filter (see .gitattributes) strips the generated
block, so display changes don't show up as diffs.
"""
import json, os, re, subprocess, sys, time

# realpath: the config is a stow symlink into ~/projects/dotfiles; write through it
# instead of replacing the link with a regular file.
CONFIG = os.path.realpath(os.path.expanduser("~/.config/rift/config.toml"))
RIFT_CLI = "/opt/homebrew/bin/rift-cli"
BAR_NOTIFY = os.path.expanduser("~/.config/sketchybar/helpers/bin/bar_notify")
TOKEN = os.path.expanduser("~/.cache/rift/assign-workspaces.token")
PER_DISPLAY = 3
TOTAL = 9
GROUPS = TOTAL // PER_DISPLAY - 1   # external slots
REMEMBER = 4                        # known monitors kept per slot
BEGIN = "# BEGIN auto workspace_rules"
END = "# END auto workspace_rules"
DEBOUNCE = 1.5   # seconds without a newer display_change before acting
SETTLE_MAX = 40  # give up waiting for Rift after this many seconds

def displays():
    try:
        out = subprocess.run([RIFT_CLI, "query", "displays"], capture_output=True, text=True, timeout=5)
        return json.loads(out.stdout) if out.returncode == 0 else None
    except (subprocess.TimeoutExpired, ValueError, OSError):
        return None   # Rift busy reconciling or restarting

def stable_displays():
    """Rift's display list once two reads a second apart agree."""
    last, deadline = None, time.time() + SETTLE_MAX
    while time.time() < deadline:
        ds = displays()
        key = sorted((d.get("uuid"), d["frame"]["origin"]["x"]) for d in ds) if ds else None
        if key and key == last:
            return ds
        last = key
        time.sleep(1)
    return None

def externals_of(ds):
    return [d["uuid"].upper() for d in sorted(
        (d for d in ds if not (d.get("name") or "").startswith("Built-in")),
        key=lambda d: (d["frame"]["origin"]["x"], d["frame"]["origin"]["y"]))]

def old_groups(block):
    """Remembered monitor UUIDs per external slot, from the current block."""
    groups = [[] for _ in range(GROUPS)]
    for ws, prefs in re.findall(r"workspace\s*=\s*(\d+)\s*,\s*display\s*=\s*\[([^\]]*)\]", block):
        g = int(ws) // PER_DISPLAY - 1
        if 0 <= g < GROUPS and int(ws) % PER_DISPLAY == 0:
            groups[g] = [u.upper() for u in re.findall(r'"([^"]+)"', prefs) if u != "builtin"]
    return groups

def new_groups(old, connected):
    groups = []
    for g in range(GROUPS):
        head = [connected[g]] if g < len(connected) else []
        rest = [u for u in old[g] if u not in connected]   # remembered, not plugged in
        groups.append((head + rest)[:REMEMBER])
    return groups

def build_block(groups, names):
    lines = [BEGIN + " (managed by assign-workspaces.py, do not edit by hand)"]
    lines.append("# built-in: 1-%d" % PER_DISPLAY)
    for g, uuids in enumerate(groups, start=1):
        if uuids:
            label = ", ".join(names.get(u, u[:8]) for u in uuids)
            lines.append("# %d-%d: %s" % (g * PER_DISPLAY + 1, (g + 1) * PER_DISPLAY, label))
    lines.append("workspace_rules = [")
    for ws in range(TOTAL):
        g = ws // PER_DISPLAY - 1
        prefs = (groups[g] if g >= 0 else []) + ["builtin"]
        lines.append("  { workspace = %d, display = [%s] }," % (ws, ", ".join('"%s"' % p for p in prefs)))
    lines.append("]")
    lines.append(END)
    return "\n".join(lines)

def debounce():
    """True if this is the newest invocation once the event burst is over."""
    os.makedirs(os.path.dirname(TOKEN), exist_ok=True)
    me = "%d %f" % (os.getpid(), time.time())
    with open(TOKEN, "w") as f:
        f.write(me)
    time.sleep(DEBOUNCE)
    try:
        return open(TOKEN).read() == me
    except OSError:
        return False

def main():
    if not debounce():
        return
    ds = stable_displays()
    if not ds:
        return
    text = open(CONFIG).read()
    start, end = text.find(BEGIN), text.find(END)
    if start == -1 or end == -1:
        sys.exit("markers not found in " + CONFIG)
    end = text.index("\n", end) if "\n" in text[end:] else len(text)
    old = old_groups(text[start:end])
    names = {d["uuid"].upper(): d.get("name") or d["uuid"][:8] for d in ds}
    groups = new_groups(old, externals_of(ds))
    if groups != old:
        new = text[:start] + build_block(groups, names) + text[end:]
        tmp = CONFIG + ".tmp"
        with open(tmp, "w") as f:
            f.write(new)
        os.replace(tmp, CONFIG)
    if os.access(BAR_NOTIFY, os.X_OK):
        subprocess.run([BAR_NOTIFY, "rift"], timeout=5)

if __name__ == "__main__":
    main()
