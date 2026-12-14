"""Provider cache interpretation shared by tmux and Waybar. No network I/O."""

from datetime import datetime
import json
import math
from pathlib import Path
import re


def read_cache(path):
    try:
        cache = json.loads(Path(path).read_text())
        return cache if isinstance(cache, dict) else {}
    except (OSError, ValueError):
        return {}


def number(value):
    if isinstance(value, bool):
        return None
    try:
        value = float(value)
        return value if math.isfinite(value) else None
    except (TypeError, ValueError, OverflowError):
        return None


def epoch_seconds(value):
    numeric = number(value)
    if numeric is None and isinstance(value, str):
        try:
            numeric = datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
        except (ValueError, OSError, OverflowError):
            return None
    if numeric is None or numeric <= 0:
        return None
    return numeric / 1000 if numeric > 10_000_000_000 else numeric


def duration(seconds):
    if seconds <= 0:
        return "now"
    minutes = math.ceil(seconds / 60)
    if minutes < 60:
        return f"{minutes}m"
    hours, minutes = divmod(minutes, 60)
    if hours < 24:
        return f"{hours}h{minutes:02}m"
    days, hours = divmod(hours, 24)
    return f"{days}d{hours}h" if hours else f"{days}d"


def age_text(seconds):
    if seconds is None:
        return "at an unknown time"
    seconds = max(0, int(seconds))
    if seconds < 60:
        return "just now"
    if seconds < 3600:
        return f"{seconds // 60}m ago"
    if seconds < 86400:
        return f"{seconds // 3600}h {(seconds % 3600) // 60:02}m ago"
    return f"{seconds // 86400}d {(seconds % 86400) // 3600}h ago"


def percent(value):
    # Don't advertise emptiness or a full refill by rounding.
    if 0 < value < 1:
        return "<1%"
    if 99 < value < 100:
        return ">99%"
    return f"{math.floor(value + 0.5)}%"


def filled(value, size=5):
    return 0 if value == 0 else min(size, max(1, math.floor(value * size / 100 + 0.5)))


def level(remaining):
    if remaining == 0:
        return "empty"
    if remaining <= 10:
        return "critical"
    if remaining <= 25:
        return "low"
    return "moderate" if remaining < 50 else "healthy"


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
            "key": key, "remaining": min(100, max(0, remaining)),
            "reset": epoch_seconds(meter.get("resetAtMs") or meter.get("resetsAt")), "seconds": seconds,
            "short": short, "label": label,
        })
    return result


def claude_credits(cache):
    credits = cache.get("credits")
    if not isinstance(credits, dict):
        # Older statusline-usage.sh caches have only a formatted spend string.
        match = re.fullmatch(r"credits \$([\d.]+)/\$([\d.]+) \(([\d.]+)%\)", str(cache.get("text")))
        if not match:
            return []
        credits = dict(zip(("used", "limit", "percent"), match.groups()))
    if credits.get("enabled") is False:
        return []
    used, limit = number(credits.get("used")), number(credits.get("limit"))
    spent = number(credits.get("percent"))
    if spent is None and used is not None and limit and limit > 0:
        spent = 100 * used / limit
    if spent is None:
        return []
    return [{
        "key": "credits", "label": "Credits", "short": "credits",
        "remaining": min(100, max(0, 100 - spent)), "used": used, "limit": limit,
        "reset": epoch_seconds(credits.get("resetAt")), "seconds": None,
    }]


def snapshot(provider, cache, now, refresh_seconds=120):
    plan = str(cache.get("planType") or "").strip()
    plan = {"prolite": "Pro Lite", "pro": "Pro", "plus": "Plus"}.get(plan, plan.title())
    stamp = epoch_seconds(cache.get("ts"))
    age = max(0, now - stamp) if stamp is not None else None
    cooldown = max(0, (epoch_seconds(cache.get("cooldownUntil")) or 0) - now)
    meters = claude_credits(cache) if provider == "Claude" else []
    meters = meters or windows(cache)
    message = ""
    if cache.get("error") == "auth_required":
        meters, message = [], "login required"
    elif not meters:
        if cooldown:
            message = "retry in " + duration(cooldown)
        elif cache.get("text") == "credits off":
            message = "credits off"
        else:
            message = "loading…"
    expired = any(m["reset"] and m["reset"] <= now for m in meters)
    stale = age is None or age > max(300, 3 * refresh_seconds) or expired or cooldown > 0
    return {
        "provider": provider, "plan": plan, "meters": meters, "message": message,
        "tightest": min(meters, key=lambda m: m["remaining"], default=None),
        "stamp": stamp, "age": age, "cooldown": cooldown, "stale": stale,
    }


def countdown(meter, now):
    reset = meter["reset"]
    if reset is None:
        return ""
    return duration(reset - now) if reset > now else "pending"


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


def pacing(meter, now):
    """Compare quota with time left; never extrapolate from a guessed burn rate."""
    reset, seconds = meter["reset"], meter["seconds"]
    if not reset or not seconds or not 0 < reset - now <= seconds:
        return ""
    time_left = (reset - now) / seconds * 100
    margin = meter["remaining"] - time_left
    pace = "Comfortable" if margin > 5 else "Heavy consumption" if margin < -5 else "On pace"
    return f"{pace} · {time_left:.0f}% of window time left"
