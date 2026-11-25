#!/usr/bin/env python3
"""Render the shared tmux usage cache as a compact, Catppuccin-friendly widget."""

from datetime import datetime
from html import escape
import json
import math
import os
from pathlib import Path
import sys
import time


ROBOT = "󰚩"
HINT = "Click to expand / collapse · Right-click to refresh"


def detail_path():
    return Path(os.environ.get("XDG_CACHE_HOME", str(Path.home() / ".cache"))) / "waybar/openai-detail"


def number(value):
    if isinstance(value, bool):
        return None
    try:
        value = float(value)
        return value if math.isfinite(value) else None
    except (TypeError, ValueError, OverflowError):
        return None


def epoch_seconds(value):
    value = number(value)
    if value is None or value <= 0:
        return None
    return value / 1000 if value > 10_000_000_000 else value


def duration(seconds):
    minutes = max(1, math.ceil(seconds / 60))
    if seconds <= 0:
        return "now"
    if minutes < 60:
        return f"{minutes}m"
    hours, minutes = divmod(minutes, 60)
    if hours < 24:
        return f"{hours}h{minutes:02}m"
    days, hours = divmod(hours, 24)
    return f"{days}d{hours}h" if hours else f"{days}d"


def age_text(seconds):
    # Age rounds down, while reset countdowns round up.
    seconds = max(0, int(seconds))
    if seconds < 60:
        return "just now"
    if seconds < 3600:
        return f"{seconds // 60}m ago"
    if seconds < 86400:
        return f"{seconds // 3600}h {(seconds % 3600) // 60:02}m ago"
    return f"{seconds // 86400}d {(seconds % 86400) // 3600}h ago"


def percent(value):
    # Don't advertise 0% or 100% for a fractional, nearly empty/full window.
    if 0 < value < 1:
        return "<1%"
    if 99 < value < 100:
        return ">99%"
    return f"{math.floor(value + 0.5)}%"


def pips(value):
    filled = 0 if value == 0 else min(5, max(1, math.floor(value / 20 + 0.5)))
    return (
        '<span size="small" letter_spacing="1024">'
        + "●" * filled
        + '<span alpha="25%">' + "●" * (5 - filled) + "</span></span>"
    )


def windows(cache):
    meters = cache.get("meters")
    if not isinstance(meters, dict):
        return []
    result = []
    for key, fallback in (("primary", "Primary"), ("weekly", "Weekly")):
        meter = meters.get(key)
        if not isinstance(meter, dict):
            continue
        remaining = number(meter.get("remainingPercent"))
        if remaining is None:
            continue
        seconds = number(meter.get("windowSeconds"))
        seconds = seconds if seconds and seconds > 0 else None
        if seconds:
            if seconds % 86400 == 0:
                short = f"{seconds / 86400:g}d"
            elif seconds % 3600 == 0:
                short = f"{seconds / 3600:g}h"
            else:
                short = f"{seconds / 60:g}m"
            label = "Weekly" if seconds == 604800 else f"{short} window"
        else:
            short, label = ("7d", "Weekly") if key == "weekly" else ("quota", fallback)
        result.append({
            "remaining": min(100, max(0, remaining)),
            "reset": epoch_seconds(meter.get("resetAtMs")),
            "seconds": seconds,
            "short": short,
            "label": label,
        })
    return result


def reset_text(reset, now):
    if reset is None:
        return "Reset time unavailable"
    if reset <= now:
        return "Reset reached · waiting for a fresh reading"
    try:
        local = datetime.fromtimestamp(reset).strftime("%a %d %b, %H:%M")
    except (OverflowError, OSError, ValueError):
        return "Reset time unavailable"
    return f"Refills in {duration(reset - now)} · {local}"


def render(cache, now, refresh_seconds=120, detailed=False):
    plan = str(cache.get("planType") or "").strip()
    plan = {"prolite": "Pro Lite", "pro": "Pro", "plus": "Plus"}.get(plan, plan.title())
    header = f"<b>{ROBOT}  OpenAI" + (f" · {escape(plan)}" if plan else "") + "</b>"
    if cache.get("error") == "auth_required":
        return {
            "text": f"{ROBOT}  login",
            "class": "auth",
            "tooltip": header + "\n\nLogin needs a refresh.\nSign in again with the account used by tmux.\n\n" + HINT,
        }

    meters = windows(cache)
    cooldown = epoch_seconds(cache.get("cooldownUntil"))
    paused = cooldown is not None and cooldown > now
    if not meters:
        message = (
            f"Usage check cooling down · retry in {duration(cooldown - now)}"
            if paused else "Waking up · waiting for a usage reading…"
        )
        return {"text": f"{ROBOT}  ···", "class": "waiting", "tooltip": header + "\n\n" + message + "\n\n" + HINT}

    # Always foreground the tightest reported budget, even when the API returns
    # a weekly window as 'primary' (as it does for some plans).
    tightest = min(meters, key=lambda meter: meter["remaining"])
    remaining = tightest["remaining"]
    state = "empty" if remaining == 0 else "critical" if remaining <= 10 else "low" if remaining <= 25 else "healthy"
    stamp = epoch_seconds(cache.get("ts"))
    age = max(0, now - stamp) if stamp is not None else None
    expired = any(meter["reset"] is not None and meter["reset"] <= now for meter in meters)
    stale = age is None or age > max(300, 3 * refresh_seconds) or expired or paused

    approximate = "~" if stale else ""
    if detailed:
        parts = []
        for meter in meters:
            reset = meter["reset"]
            countdown = f"  ↻ {duration(reset - now)}" if reset is not None else ""
            parts.append(
                f'<span alpha="65%">{escape(meter["short"])}</span> '
                f'{approximate}{escape(percent(meter["remaining"]))}{countdown}'
            )
        text = ROBOT + "  " + ' <span alpha="35%">│</span> '.join(parts)
    else:
        gauge = '<span size="small">zZ</span>' if remaining == 0 and not stale else pips(remaining)
        text = (
            f'{ROBOT}  {gauge}  {approximate}{escape(percent(remaining))}'
            f' <span size="small" alpha="65%">{escape(tightest["short"])}</span>'
        )

    mood = {
        "healthy": "Cruising · fuel in the tank",
        "low": "Sipping · a little fuel left",
        "critical": "Low fuel · make it count",
        "empty": "Nap time · waiting for a refill",
    }[state]
    if stale:
        mood = "Last known fuel · waiting for an update"
    lines = [header, f'<span alpha="75%">{mood}</span>', ""]
    for meter in meters:
        lines.extend([
            f'<b>{escape(meter["label"])}</b>  {pips(meter["remaining"])}  <b>{escape(percent(meter["remaining"]))} left</b>',
            reset_text(meter["reset"], now),
            "",
        ])

    # Compare remaining budget with remaining time; this is a pacing hint, not a
    # prediction based on an invented burn rate.
    reset, seconds = tightest["reset"], tightest["seconds"]
    if not stale and reset is not None and seconds and 0 < reset - now <= seconds:
        time_left = (reset - now) / seconds * 100
        pace = "Room to roam" if remaining >= time_left else "Easy does it"
        lines.extend([f"{pace} · {time_left:.0f}% of this window's time remains.", ""])
    lines.append("Updated " + (age_text(age) if age is not None else "at an unknown time") + " · shared with tmux")
    if paused:
        lines.append(f"Usage check cooling down · retry in {duration(cooldown - now)}")
    if stale:
        lines.append("~ marks a cached reading; refills appear after confirmation.")
    if len(meters) > 1:
        lines.append("Compact view follows the lowest remaining percentage.")
    lines.extend(["", HINT])
    return {
        "text": text,
        "tooltip": "\n".join(lines),
        "class": [state] + (["stale"] if stale else []) + (["expanded"] if detailed else []),
        "percentage": math.floor(remaining + 0.5),
    }


def main():
    if sys.argv[1:] == ["--toggle"]:
        state = detail_path()
        if state.exists():
            state.unlink()
        else:
            state.parent.mkdir(parents=True, exist_ok=True)
            state.touch()
        return
    try:
        cache = json.loads(Path(sys.argv[1]).read_text())
        if not isinstance(cache, dict):
            cache = {}
    except (OSError, ValueError):
        cache = {}
    refresh_seconds = number(sys.argv[2]) if len(sys.argv) > 2 else None
    output = render(cache, time.time(), refresh_seconds or 120, detail_path().exists())
    print(json.dumps(output, ensure_ascii=False))


if __name__ == "__main__":
    main()
