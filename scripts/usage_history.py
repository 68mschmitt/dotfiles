"""Local quota history and once-per-cycle low water marks for tmux."""

import os
from pathlib import Path
import sqlite3

from ai_usage import countdown, percent


DAY = 86400
THRESHOLDS = (25, 10, 5, 0)


def connect():
    root = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "tmux-usage"
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    db = sqlite3.connect(root / "history.sqlite3", timeout=0.1)
    db.execute("""CREATE TABLE IF NOT EXISTS samples (
        meter TEXT, stamp REAL, remaining REAL, reset REAL, low REAL,
        PRIMARY KEY (meter, stamp)
    )""")
    db.execute("CREATE INDEX IF NOT EXISTS by_time ON samples(stamp)")
    return db


def meter_name(data, meter):
    return f'{data["provider"]} {meter["short"]}'


def record(db, readings, now):
    """Observe only new, confirmed snapshots, even with several tmux clients."""
    alerts = []
    with db:
        for data in readings:
            if data["stale"]:
                continue
            stamp = data["stamp"]
            for meter in data["meters"]:
                name = meter_name(data, meter)
                value = meter["remaining"]
                previous = db.execute(
                    "SELECT stamp, remaining, reset, low FROM samples WHERE meter=? ORDER BY stamp DESC LIMIT 1",
                    (name,),
                ).fetchone()
                if previous and previous[0] >= stamp:
                    continue
                # A reported reset takes precedence. For budgets with no reset
                # time (e.g. credits), rearm only on a substantial refill.
                low = value
                if previous:
                    _, last, reset, old_low = previous
                    refill = stamp >= reset if reset else value >= last + 25
                    if not refill:
                        low = old_low
                inserted = db.execute(
                    "INSERT OR IGNORE INTO samples VALUES (?,?,?,?,?)",
                    (name, stamp, value, meter["reset"], min(low, value)),
                ).rowcount
                # If a single reading crosses several levels, send one message.
                if inserted and any(value <= threshold < low for threshold in THRESHOLDS):
                    refill_in = countdown(meter, now)
                    suffix = f" · resets in {refill_in}" if refill_in else ""
                    alerts.append(f"{name}: {percent(value)} remaining{suffix}")
        if db.in_transaction:
            db.execute("DELETE FROM samples WHERE stamp < ?", (now - 30 * DAY,))
    return alerts


def chart(db, name, now, days, width=24):
    """Average remaining % and observed consumption, excluding refill jumps."""
    start = now - days * DAY
    rows = db.execute("""
        WITH changes AS (
            SELECT stamp, remaining, low, lag(low) OVER w AS prior,
                   lag(reset) OVER w AS boundary
            FROM samples WHERE meter=? AND stamp BETWEEN ? AND ?
            WINDOW w AS (ORDER BY stamp)
        )
        SELECT CAST((stamp - ?) / ? AS INTEGER), avg(remaining), count(*),
               sum(CASE WHEN stamp >= boundary OR prior IS NULL THEN 0
                        ELSE max(0, prior - low) END)
        FROM changes GROUP BY 1
    """, (name, start, now, start, days * DAY / width))
    cells = ["·"] * width
    count = 0
    consumption = 0
    for index, remaining, samples, spent in rows:
        cells[min(width - 1, index)] = "▁▂▃▄▅▆▇█"[round(remaining * 7 / 100)]
        count += samples
        consumption += spent
    return "".join(cells), count, consumption
