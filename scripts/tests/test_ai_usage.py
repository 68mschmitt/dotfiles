"""Offline checks for the shared model, Claude client and tmux usage UI."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch


SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import ai_usage
import tmux_ai_usage as ui
import usage_history


NOW = 2_000_000_000


def openai(remaining=75, now=NOW, reset=NOW + 9000, **metadata):
    return ai_usage.snapshot("OpenAI", {
        "ts": now * 1000, "meters": {"primary": {
            "remainingPercent": remaining, "windowSeconds": 18000, "resetAtMs": reset * 1000,
        }}, **metadata,
    }, now)


class RenderTests(unittest.TestCase):
    def test_compact_and_waybar_use_real_window_durations_and_tightest_quota(self):
        cache = {"ts": time.time(), "meters": {
            "primary": {"remainingPercent": 21, "windowSeconds": 604800},
            "weekly": {"remainingPercent": 84, "windowSeconds": 18000},
        }}
        data = [ai_usage.snapshot("OpenAI", cache, time.time())]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "sample.json"
            path.write_text(json.dumps(cache))
            result = subprocess.run(
                [sys.executable, str(SCRIPTS / "waybar-openai-status.py"), str(path)],
                capture_output=True, text=True, check=True, env={"HOME": tmp},
            )
        widget = json.loads(result.stdout)
        self.assertIn("7d", widget["text"])
        self.assertEqual(widget["percentage"], 21)
        for width, mode in ((180, "compact"), (100, "auto")):
            text = ui.status(data, NOW, width, mode)
            self.assertIn("7d 21%", text)
            self.assertNotIn("84%", text)
        text = ui.status(data, NOW, 180, "auto")
        self.assertIn("7d ●○○○○ 21%", text)
        self.assertIn("5h ●●●●○ 84%", text)
        self.assertNotIn("0m", text)
        self.assertEqual(ui.status([], NOW, 180, "auto"), "")

    def test_fractional_values_and_boundaries(self):
        for value, expected in ((100, "healthy"), (50, "healthy"), (49, "moderate"),
                                (25, "low"), (10, "critical"), (0.1, "critical"), (0, "empty")):
            self.assertIn(ui.COLORS[expected], ui.status([openai(value)], NOW, 180, "expanded"))
        self.assertIn("<1%", ui.status([openai(0.1)], NOW, 180, "expanded"))
        self.assertIn(">99%", ui.status([openai(99.8)], NOW, 180, "expanded"))

    def test_no_phantom_refill_or_pacing_when_expired_or_paused(self):
        expired = openai(0, reset=NOW - 10)
        text = ui.status([expired], NOW, 180, "expanded")
        self.assertIn("~0% ↻pending", text)
        self.assertNotIn("<1m", text)
        for data in (expired, openai(cooldownUntil=NOW + 600), openai(ts=NOW - 400)):
            self.assertIn(ui.COLORS["stale"], ui.status([data], NOW, 160, "auto"))
            self.assertNotIn("window time left", str(ui.details([data], NOW)))
        self.assertNotIn("75%", ui.status([openai(error="auth_required")], NOW, 160, "auto"))

    def test_pace_and_legacy_claude_spend(self):
        for remaining, hint in ((75, "Comfortable"), (50, "On pace"), (20, "Heavy consumption")):
            self.assertIn(hint, str(ui.details([openai(remaining)], NOW)))
        claude = ai_usage.snapshot("Claude", {"text": "credits $387.99/$750 (52%)", "ts": NOW}, NOW)
        self.assertIn("48% left", str(ui.details([claude], NOW)))
        self.assertIn("$387.99 / $750.00 spent", str(ui.details([claude], NOW)))


class HistoryTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        with patch.dict(os.environ, XDG_STATE_HOME=directory.name):
            self.db = usage_history.connect()
        self.addCleanup(self.db.close)

    def test_once_per_threshold_across_repeated_reads_and_new_cycle(self):
        def sample(i, value, reset=NOW + 100):
            return usage_history.record(self.db, [openai(value, NOW + i, reset)], NOW + i)

        self.assertEqual(sample(0, 42), [])
        for i, value in enumerate((25, 10, 5, 0), 1):
            self.assertEqual(len(sample(i, value)), 1)
            self.assertEqual(sample(i, value), [])
        self.assertEqual(sample(8, 12), [])
        self.assertEqual(sample(9, 4), [])
        self.assertEqual(sample(100, 0), [])  # reset pending
        self.assertEqual(sample(110, 98, NOW + 200), [])
        self.assertEqual(len(sample(115, 9, NOW + 200)), 1)
        chart, count, spent = usage_history.chart(self.db, "OpenAI 5h", NOW + 120, 1)
        self.assertEqual(count, 9)
        self.assertEqual(spent, 42 + 89)  # no extra usage from rebounds or refills
        self.assertIn("·", chart)
        self.assertNotEqual(chart[-1], "·")

    def test_no_stale_records_and_expire_old_samples(self):
        usage_history.record(self.db, [openai(), openai(5, cooldownUntil=NOW + 20)], NOW)
        future = NOW + 31 * usage_history.DAY
        usage_history.record(self.db, [openai(60, future, future + 7200)], future)
        self.assertEqual(self.db.execute("SELECT remaining FROM samples").fetchall(), [(60,)])

    def test_credit_refill_rearms_notifications_without_reset_timestamp(self):
        def sample(i, spent):
            data = ai_usage.snapshot("Claude", {"ts": NOW + i, "credits": {"percent": spent}}, NOW + i)
            return usage_history.record(self.db, [data], NOW + i)

        self.assertEqual(sample(0, 50), [])
        self.assertEqual(sample(1, 75), ["Claude credits: 25% remaining"])
        self.assertEqual(sample(2, 74), [])
        self.assertEqual(sample(3, 80), [])
        self.assertEqual(sample(4, 0), [])
        self.assertEqual(sample(5, 78), ["Claude credits: 22% remaining"])


class ClaudeTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        self.config = self.home / ".claude"
        self.config.mkdir()
        self.auth = self.config / ".credentials.json"
        self.cache = self.config / ".usage-cache.json"
        self.calls = self.home / "calls"
        self.auth.write_text('{"claudeAiOauth":{"accessToken":"fake-test-only"}}')
        self.env = {
            "HOME": str(self.home), "PATH": str(self.home) + os.pathsep + os.environ["PATH"],
            "TMUX_USAGE_CONFIG": str(self.home / "config"), "HTTP_STATUS": "200",
            "RESPONSE": json.dumps({"spend": {
                "used": {"amount_minor": 3900}, "limit": {"amount_minor": 75, "exponent": 0},
            }}),
        }
        # Never consult the real keychain, start a background job or contact a provider.
        self.executable("security", 'test -n "$KEYCHAIN" && echo "$KEYCHAIN"')
        self.executable("nohup", "exit 0")
        self.executable("curl", '''
read -r header
test "$header" = "Authorization: Bearer fake-test-only" || exit 1
echo call >> "$HOME/calls"
printf '%s\\n%s' "$RESPONSE" "$HTTP_STATUS"
''')

    def executable(self, name, script):
        path = self.home / name
        path.write_text("#!/bin/sh\n" + script + "\n")
        path.chmod(0o755)

    def run_script(self, script, *args):
        result = subprocess.run(
            [str(SCRIPTS / script), *args], env=self.env, check=True,
            capture_output=True, text=True, timeout=5,
        )
        self.assertEqual(result.stderr, "")
        return result.stdout

    def refresh(self, *args):
        self.run_script("tmux-claude-refresh.sh", *args)
        return json.loads(self.cache.read_text())

    def test_linux_credits_manual_refresh_and_logout(self):
        data = self.refresh()
        self.assertEqual(data["text"], "credits $39/$75 (52%)")
        self.assertNotIn("fake-test-only", self.cache.read_text())
        self.assertIn("48%", self.run_script("tmux-ai-usage-status.sh"))
        self.refresh("--manual")
        self.assertEqual(self.calls.read_text().splitlines(), ["call"])
        stale = int(time.time()) - 80
        self.cache.write_text(json.dumps(dict(data, ts=stale, attemptedAt=stale)))
        self.assertEqual(self.refresh()["ts"], stale)
        self.assertGreater(self.refresh("--manual")["ts"], stale)
        self.auth.unlink()
        self.assertEqual(self.run_script("tmux-ai-usage-status.sh"), "")

    def test_keychain_and_extra_usage(self):
        self.env["KEYCHAIN"] = self.auth.read_text()
        self.auth.unlink()
        self.env["RESPONSE"] = json.dumps({"extra_usage": {
            "monthly_limit": 40000, "used_credits": 30000, "utilization": 75,
        }})
        self.assertEqual(self.refresh()["credits"]["used"], 300)
        self.assertIn("25%", self.run_script("tmux-claude-status.sh"))

    def test_rate_limit_preserves_last_success_and_login_error_hides_it(self):
        stamp = int(time.time()) - 130
        old = {"ts": stamp, "text": "credits $5/$100 (5%)"}
        self.cache.write_text(json.dumps(old))
        self.env["HTTP_STATUS"] = "429"
        data = self.refresh()
        self.assertGreater(data["cooldownUntil"], time.time() + 850)
        self.assertEqual(data["ts"], stamp)
        self.assertIn("~95%", self.run_script("tmux-ai-usage-status.sh"))
        self.refresh("--manual")
        self.assertEqual(self.calls.read_text().splitlines(), ["call"])
        self.cache.write_text(json.dumps(old))
        self.env["HTTP_STATUS"] = "401"
        self.assertEqual(self.refresh()["ts"], stamp)
        self.assertEqual(self.run_script("tmux-claude-status.sh"), "Claude login required")

    def test_subscription_windows_in_custom_config_dir(self):
        self.config.rename(self.home / "custom")
        self.env["CLAUDE_CONFIG_DIR"] = str(self.home / "custom")
        self.cache = self.home / "custom/.usage-cache.json"
        self.env["RESPONSE"] = json.dumps({
            "five_hour": {"utilization": 12, "resets_at": "2033-01-01T09:00:00Z"},
            "seven_day": {"utilization": 80}, "extra_usage": {"is_enabled": False},
        })
        self.refresh()
        text = self.run_script("tmux-ai-usage-status.sh")
        self.assertIn("88%", text)
        self.assertIn("20%", text)
        self.assertIn("↻", text)


if __name__ == "__main__":
    unittest.main()
