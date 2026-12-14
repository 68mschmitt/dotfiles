#!/usr/bin/env python3
"""Render the shared tmux usage cache as a compact, Catppuccin-friendly widget."""

from html import escape
import json
import os
from pathlib import Path
import sys
import time

from ai_usage import (
    age_text, countdown, duration, filled, level, number, pacing, percent, read_cache,
    reset_text, snapshot,
)

ROBOT = "󰚩"
HINT = "Click to expand / collapse · Right-click to refresh"


def detail_path():
    return Path(os.environ.get("XDG_CACHE_HOME", str(Path.home() / ".cache"))) / "waybar/openai-detail"


def pips(value):
    count = filled(value)
    return (
        '<span size="small" letter_spacing="1024">'
        + "●" * count
        + '<span alpha="25%">' + "●" * (5 - count) + "</span></span>"
    )


def render(cache, now, refresh_seconds=120, detailed=False):
    data = snapshot("OpenAI", cache, now, refresh_seconds)
    plan = data["plan"]
    header = f"<b>{ROBOT}  OpenAI" + (f" · {escape(plan)}" if plan else "") + "</b>"
    if data["message"] == "login required":
        return {
            "text": f"{ROBOT}  login",
            "class": "auth",
            "tooltip": header + "\n\nLogin needs a refresh.\nSign in again with the account used by tmux.\n\n" + HINT,
        }

    meters, cooldown = data["meters"], data["cooldown"]
    if not meters:
        message = (
            f"Usage check cooling down · retry in {duration(cooldown)}"
            if cooldown else "Waking up · waiting for a usage reading…"
        )
        return {"text": f"{ROBOT}  ···", "class": "waiting", "tooltip": header + "\n\n" + message + "\n\n" + HINT}

    # Always foreground the tightest reported budget, even when the API returns
    # a weekly window as 'primary' (as it does for some plans).
    tightest = data["tightest"]
    remaining = tightest["remaining"]
    state, stale = level(remaining), data["stale"]

    approximate = "~" if stale else ""
    if detailed:
        parts = []
        for meter in meters:
            refill = countdown(meter, now)
            parts.append(
                f'<span alpha="65%">{escape(meter["short"])}</span> '
                f'{approximate}{escape(percent(meter["remaining"]))}'
                + (f"  ↻ {refill}" if refill else "")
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
        "moderate": "Cruising · under half a tank",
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

    pace = pacing(tightest, now)
    if not stale and pace:
        lines.extend([pace, ""])
    lines.append("Updated " + age_text(data["age"]) + " · shared with tmux")
    if cooldown:
        lines.append(f"Usage check cooling down · retry in {duration(cooldown)}")
    if stale:
        lines.append("~ marks a cached reading; refills appear after confirmation.")
    if len(meters) > 1:
        lines.append("Compact view follows the lowest remaining percentage.")
    lines.extend(["", HINT])
    return {
        "text": text,
        "tooltip": "\n".join(lines),
        "class": [state] + (["stale"] if stale else []) + (["expanded"] if detailed else []),
        "percentage": int(remaining + 0.5),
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
    cache = read_cache(sys.argv[1])
    refresh_seconds = number(sys.argv[2]) if len(sys.argv) > 2 else None
    output = render(cache, time.time(), refresh_seconds or 120, detail_path().exists())
    print(json.dumps(output, ensure_ascii=False))


if __name__ == "__main__":
    main()
