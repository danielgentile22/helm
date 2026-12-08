"""Helm Pulse (docs/pulse.md): the payload judged from a built world, and the bearer gate.

    python3 -m unittest dashboard/server/test_pulse.py
"""
from __future__ import annotations

import json
import shutil
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import app  # noqa: E402
import auth  # noqa: E402
import helm_pulse  # noqa: E402
import routes  # noqa: E402
import alerts  # noqa: E402  after helm_pulse, which puts the runner on the path
from machine import LaunchdJob  # noqa: E402

NOW = datetime(2026, 12, 7, 13, 0, tzinfo=timezone.utc)
REGISTRY = {
    "routines": {"capture": {"schedule": "every 30m"}, "backup": {"schedule": "daily 09:00"},
                 "digest": {"schedule": "daily 07:00"}},
    "services": {"dashboard": {}, "sync": {}},
}
TAILNET_HOST = "helm.example.ts.net:8643"
DOOR = auth.Origin(host="helm.example.ts.net", port=8643)


class AssessTest(unittest.TestCase):
    def setUp(self) -> None:
        self.state = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.state)
        self.jobs = {f"com.helm.{n}": LaunchdJob(f"com.helm.{n}", None, 0) for n in REGISTRY["routines"]}
        self.jobs["com.helm.dashboard"] = LaunchdJob("com.helm.dashboard", 101, None)
        self.jobs["com.helm.sync"] = LaunchdJob("com.helm.sync", 102, None)
        for name in REGISTRY["routines"]:
            self.status(name, "pass", NOW - timedelta(minutes=10))

    def status(self, name: str, result: str, at: datetime, **extra: object) -> None:
        path = self.state / "status" / f"{name}.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"routine": name, "result": result, "last_run": alerts.stamp(at), **extra}))

    def assess(self, open_alerts: dict | None = None) -> dict:
        w = alerts.World(REGISTRY, self.jobs, self.state, self.state / "vault", NOW, lambda: True)
        return helm_pulse.assess(w, open_alerts)

    def test_all_healthy(self) -> None:
        out = self.assess()
        self.assertTrue(out["ok"])
        self.assertEqual(out["failing"], [])
        self.assertEqual(out["checkedAt"], "2026-12-07T13:00:00Z")
        self.assertEqual([r["name"] for r in out["routines"]], ["capture", "backup", "digest"])
        self.assertTrue(all(r["ok"] and r["state"] == "pass" for r in out["routines"]))
        self.assertEqual(out["routines"][0]["lastRun"], "2026-12-07T12:50:00Z")

    def test_a_failed_routine_names_itself_and_its_alert_dates_it(self) -> None:
        self.status("backup", "fail", NOW - timedelta(hours=2), failures=2)
        opened = alerts.Alert("routine:backup", "background", "backup failed", "2026-12-07T11:00:00Z", "x")
        out = self.assess({"routine:backup": opened})
        self.assertFalse(out["ok"])
        self.assertEqual(out["failing"], [{"name": "backup", "since": "2026-12-07T11:00:00Z",
                                           "detail": "failed: 2 problems"}])
        backup = next(r for r in out["routines"] if r["name"] == "backup")
        self.assertEqual((backup["ok"], backup["state"]), (False, "fail"))

    def test_a_missed_schedule_is_quiet(self) -> None:
        self.status("capture", "pass", NOW - timedelta(hours=3))
        out = self.assess()
        self.assertEqual([(f["name"], f["detail"], f["since"]) for f in out["failing"]],
                         [("capture", "has gone quiet", "2026-12-07T13:00:00Z")])
        capture = next(r for r in out["routines"] if r["name"] == "capture")
        self.assertEqual((capture["ok"], capture["state"]), (False, "quiet"))

    def test_a_service_that_stopped_is_failing(self) -> None:
        self.jobs["com.helm.sync"] = LaunchdJob("com.helm.sync", None, 1)
        out = self.assess()
        self.assertEqual(out["failing"][0]["name"], "sync")
        self.assertEqual(out["failing"][0]["detail"], "is down: not running (last exit 1)")

    def test_a_paused_routine_is_not_failing(self) -> None:
        self.status("digest", "fail", NOW - timedelta(days=3))
        (self.state / "disabled").mkdir()
        (self.state / "disabled" / "com.helm.digest.plist").write_text("")
        out = self.assess()
        self.assertTrue(out["ok"])
        self.assertEqual(next(r for r in out["routines"] if r["name"] == "digest")["state"], "paused")

    def test_a_long_or_pathy_result_never_reaches_the_payload(self) -> None:
        self.status("digest", "failed: could not read /Users/someone/Vault/secret.md", NOW)
        out = self.assess()
        self.assertEqual(out["failing"][0]["detail"], "failed")
        self.assertNotIn("Vault", json.dumps(out))


class GateTest(unittest.TestCase):
    """The `token` reach: a bearer over the tailnet, nothing on loopback, closed with no file."""

    def setUp(self) -> None:
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp)
        self.saved = (helm_pulse.TOKEN_DIR, helm_pulse.TOKEN, helm_pulse.answer)
        helm_pulse.TOKEN_DIR, helm_pulse.TOKEN = tmp / "pulse", tmp / "pulse" / "token"
        helm_pulse.answer = lambda: {"ok": True}
        self.tailnet = app.Tailnet(host=TAILNET_HOST, session_ok=lambda r: False, token_ok=helm_pulse.token_ok)
        self.table = routes.table(DOOR)

    def tearDown(self) -> None:
        helm_pulse.TOKEN_DIR, helm_pulse.TOKEN, helm_pulse.answer = self.saved

    def knock(self, path: str = "/api/pulse", bearer: str | None = None, door: app.Via = "tailnet") -> int:
        headers = {"host": TAILNET_HOST if door == "tailnet" else "127.0.0.1:8642"}
        if bearer is not None:
            headers["authorization"] = f"Bearer {bearer}"
        req = app.Request("GET", path, headers, b"", "127.0.0.1", 8642, door=door)
        try:
            return app.dispatch(req, self.table, self.tailnet).status
        except app.ApiError as e:
            return e.status

    def test_no_token_file_refuses_every_bearer(self) -> None:
        self.assertEqual(self.knock(bearer=""), 401)
        self.assertEqual(self.knock(bearer="anything"), 401)

    def test_the_right_bearer_passes_and_a_wrong_one_does_not(self) -> None:
        token = helm_pulse.rotate()
        self.assertEqual(self.knock(bearer=token), 200)
        self.assertEqual(self.knock(bearer=token + "x"), 401)
        self.assertEqual(self.knock(), 401)

    def test_rotation_retires_the_old_token(self) -> None:
        old = helm_pulse.rotate()
        new = helm_pulse.rotate()
        self.assertNotEqual(old, new)
        self.assertEqual(self.knock(bearer=old), 401)
        self.assertEqual(self.knock(bearer=new), 200)
        self.assertEqual(helm_pulse.TOKEN.stat().st_mode & 0o777, 0o600)

    def test_the_token_opens_nothing_else(self) -> None:
        token = helm_pulse.rotate()
        self.assertEqual(self.knock("/api/alerts", bearer=token), 401)
        self.assertEqual(self.knock("/api/background", bearer=token), 401)

    def test_loopback_needs_no_token(self) -> None:
        self.assertEqual(self.knock(door="loopback"), 200)


if __name__ == "__main__":
    unittest.main()
