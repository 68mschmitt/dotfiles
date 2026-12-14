"""Carbonfox status segments and the interactive AI usage popup."""

import os
from pathlib import Path
import re
import select
import shutil
import sqlite3
import subprocess
import sys
import termios
import time
import tty

from ai_usage import (
    age_text, countdown, duration, filled, level, pacing, percent, read_cache,
    reset_text, snapshot,
)
import usage_history


COLORS = {
    "healthy": "#3ddbd9", "moderate": "#be95ff", "low": "#ffab70",
    "critical": "#ff7eb6", "empty": "#ff525d", "stale": "#94979f",
}
TEXT = "#bec2ca"
BLUE = "#78a9ff"
SCRIPTS = Path(__file__).resolve().parent


def readings(now):
    result = []
    for name in ("OpenAI", "Claude"):
        prefix = "TMUX_USAGE_" + name.upper()
        path = os.environ.get(prefix + "_CACHE")
        if path:
            result.append(snapshot(name, read_cache(path), now, int(os.environ[prefix + "_SECONDS"])))
    return result


def meter_color(data, meter):
    return COLORS["stale" if data["stale"] else level(meter["remaining"])]


def bar(remaining, size=5):
    full, empty = ("●", "○") if size == 5 else ("█", "░")
    n = filled(remaining, size)
    return full * n + empty * (size - n)


def plain(data, now):
    """Compatibility output for the standalone per-provider shell scripts."""
    parts = [data["provider"]]
    if data["message"]:
        return f'{data["provider"]} {data["message"]}'
    if data["age"] is not None:
        parts.append(f'{int(data["age"] // 60)}m |')
    values = []
    for meter in data["meters"]:
        value = ("~" if data["stale"] else "") + percent(meter["remaining"])
        values.append((value + " " + countdown(meter, now)).rstrip())
    return " ".join(parts + [" | ".join(values)])


def segment(data, now, compact, tiny=False):
    name = data["provider"] if not tiny else ("AI" if data["provider"] == "OpenAI" else "C")
    if data["message"]:
        return f'#[fg={COLORS["stale"]}]{name} {data["message"]}'
    meters = [data["tightest"]] if compact else data["meters"]
    parts = []
    for meter in meters:
        value = ("~" if data["stale"] else "") + percent(meter["remaining"])
        label = "" if tiny else meter["short"] + " "
        gauge = "" if compact else bar(meter["remaining"]) + " "
        refill = countdown(meter, now)
        suffix = f" ↻{refill}" if refill and not compact else ""
        parts.append(f'#[fg={meter_color(data, meter)}]{label}{gauge}{value}{suffix}')
    result = f"#[fg={TEXT}]{name} " + f"#[fg={TEXT}] │ ".join(parts)
    if data["stale"] and not tiny and data["age"] is not None:
        result += f' ({int(data["age"] // 60)}m)'
    return result


def status(data, now, width, mode):
    if not data:
        return ""

    def render(compact, tiny=False):
        return "  ".join(segment(item, now, compact, tiny) for item in data)

    # Budget for the clock, session name and window list before adding detail.
    budget = min(100, width - (34 if mode == "expanded" else 58))
    result = render(mode == "compact" or (mode == "auto" and width < 125))
    if len(re.sub(r"#\[[^]]*]", "", result)) > budget:
        result = render(True, tiny=width < 72)
    return f"{result}#[fg={TEXT}] "


def observe(data, now, client):
    if not any(item["meters"] for item in data):
        return
    try:
        db = usage_history.connect()
        try:
            alerts = usage_history.record(db, data, now)
        finally:
            db.close()
        if alerts and os.environ.get("TMUX_USAGE_NOTIFY") != "0":
            subprocess.run(
                ["tmux", "display-message", "-c", client, "-d", "5500", "-l", "  •  ".join(alerts)],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1,
            )
    except (OSError, sqlite3.Error, subprocess.TimeoutExpired):
        # A busy history database or a detached client must not hide the bar.
        pass


def details(data, now):
    lines = []
    for item in data:
        name = item["provider"]
        if item["plan"]:
            name += " · " + "".join(c for c in item["plan"] if c.isprintable())[:18]
        lines.append((BLUE, name))
        if item["message"]:
            lines.append((COLORS["stale"], item["message"]))
        for meter in item["meters"]:
            value = meter["remaining"]
            prefix = "~" if item["stale"] else ""
            lines.append((meter_color(item, meter),
                          f'{meter["short"]:<8} {bar(value, 20)}  {prefix}{percent(value)} left'))
            if meter["key"] == "credits" and meter["used"] is not None and meter["limit"] is not None:
                lines.append((TEXT, f'  ${meter["used"]:,.2f} / ${meter["limit"]:,.2f} spent'))
            if meter["reset"] or meter["key"] != "credits":
                lines.append((TEXT, "  " + reset_text(meter["reset"], now)))
            pace = pacing(meter, now)
            if pace and not item["stale"]:
                lines.append((TEXT, "  " + pace))
        if item["meters"]:
            prefix = "Cached · " if item["stale"] else ""
            lines.append((COLORS["stale"], prefix + "Updated " + age_text(item["age"])))
        if item["cooldown"] and item["meters"]:
            lines.append((COLORS["low"], "Rate limited · retry in " + duration(item["cooldown"])))
        lines.append((TEXT, ""))
    return lines or [(TEXT, "No usage accounts connected."), (TEXT, "Sign in to Codex or Claude Code, then reopen.")]


def history(data, now):
    lines = [(BLUE, "Remaining quota · oldest → newest"), (TEXT, "Dots = no reading · usage in percentage points")]
    try:
        db = usage_history.connect()
        try:
            for item in data:
                for meter in item["meters"]:
                    name = usage_history.meter_name(item, meter)
                    lines.append((BLUE, name))
                    for days, label in ((1, "24h"), (7, "7d"), (30, "30d")):
                        chart, count, spent = usage_history.chart(db, name, now, days)
                        summary = f"{spent:g} pts used" if count > 1 else "Collecting…"
                        lines.append((COLORS["healthy"], f"  {label:>3}  {chart}   {summary}"))
        finally:
            db.close()
    except (OSError, sqlite3.Error):
        return [(TEXT, "History unavailable. Check the local state directory.")]
    if len(lines) == 2:
        lines.append((TEXT, "Waiting for a confirmed reading."))
    return lines


def ansi(color, text, width):
    rgb = ";".join(str(int(color[i:i + 2], 16)) for i in (1, 3, 5))
    return f"\033[38;2;{rgb}m  {text[:max(0, width - 4)]}\033[0m"


def dashboard():
    fd = sys.stdin.fileno()
    original = termios.tcgetattr(fd)
    show_history = False
    offset = 0
    jobs = []
    note = ""
    try:
        tty.setcbreak(fd)
        print("\033[?25l", end="")
        while True:
            now = time.time()
            data = readings(now)
            if jobs and all(job.poll() is not None for job in jobs):
                jobs = []
                note = "Checked · recent readings and cooldowns are reused."
                subprocess.run(["tmux", "refresh-client", "-S"], stderr=subprocess.DEVNULL)
            width, height = shutil.get_terminal_size()
            lines = history(data, now) if show_history else details(data, now)
            room = max(1, height - 4)
            offset = min(offset, max(0, len(lines) - room))
            keys = "[r] Refresh   [h] " + ("Details" if show_history else "History") + "   [q] Close"
            if len(lines) > room:
                keys += "   j/k scroll"
            visible = lines[offset:offset + room]
            visible += [(TEXT, "")] * (room - len(visible))
            visible += [(TEXT, note), (COLORS["moderate"], keys)]
            screen = "\r\n".join(ansi(color, text, width) for color, text in visible)
            print("\033[H\033[2J\r\n" + screen, end="", flush=True)
            if not select.select([fd], [], [], 1 if jobs else 5)[0]:
                continue
            key = os.read(fd, 1).lower()
            if key in (b"", b"q", b"\x1b"):
                break
            if key == b"h":
                show_history, offset = not show_history, 0
            elif key in (b"j", b"k"):
                offset = max(0, offset + (1 if key == b"j" else -1))
            elif key == b"r" and not jobs:
                for item in data:
                    helper = SCRIPTS / f'tmux-{item["provider"].lower()}-refresh.sh'
                    jobs.append(subprocess.Popen(
                        [str(helper), "--manual"], stdin=subprocess.DEVNULL,
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True,
                    ))
                note = "Checking usage…" if jobs else "Sign in, then reopen the dashboard."
    except KeyboardInterrupt:
        pass
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, original)
        print("\033[?25h", end="", flush=True)


def main():
    command, *args = sys.argv[1:] or ["status"]
    if command == "dashboard":
        dashboard()
        return
    now = time.time()
    data = readings(now)
    if command == "plain":
        if data:
            print(plain(data[0], now), end="")
        return
    width = int(args[0]) if args and args[0].isdigit() else 160
    mode = args[1] if len(args) > 1 else "auto"
    if len(args) > 2 and args[2]:
        observe(data, now, args[2])
    print(status(data, now, width, mode), end="")


if __name__ == "__main__":
    main()
