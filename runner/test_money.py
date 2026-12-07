"""The money routine (docs/money.md): a run's event stream read, checked and written, and the
whole routine against a fake `claude`. Every account here is the demo cast's.

    HELM_STATE=$(mktemp -d) python3 -m unittest runner/test_money.py
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import money_fetch as money  # noqa: E402

NOW = datetime(2026, 12, 7, 13, 0, tzinfo=timezone.utc)


def account(ident: str, name: str, kind: str = "depository", hidden: bool = False, closed: bool = False) -> dict:
    return {"id": ident, "itemId": f"item-{ident}", "name": name, "mask": "0042", "type": kind,
            "subType": "checking", "balance": 1234.5, "limit": None, "hasLiveBalance": False,
            "isUserHidden": hidden, "isUserClosed": closed, "isManual": False, "owner": None,
            "institution": {"id": "inst-keel", "name": "Keel Credit Union"}}


ACCOUNTS = [account("acct-jordan", "Jordan Checking"),
            account("acct-priya", "Priya Card", kind="credit"),
            account("acct-old", "Sam Old Savings", closed=True),
            account("acct-hide", "Alex Reed Hidden", hidden=True)]
WEEK = [{"date": f"2026-12-0{d}", "balance": 100 + d, "limit": None} for d in range(1, 8)]
MONTH = [{"date": f"2026-11-{d:02d}", "balance": 50 + d, "limit": None} for d in range(8, 31)] + WEEK


class Events:
    """A `claude -p --output-format stream-json` transcript, built call by call."""

    def __init__(self) -> None:
        self.lines: list[dict] = [{"type": "system", "subtype": "init"}]
        self.n = 0

    def call(self, name: str, given: dict, result: object, error: bool = False) -> "Events":
        self.n += 1
        use_id = f"toolu_{self.n}"
        text = result if isinstance(result, str) else json.dumps(result)
        self.lines.append({"type": "assistant", "message": {"content": [
            {"type": "tool_use", "id": use_id, "name": name, "input": given}]}})
        self.lines.append({"type": "user", "message": {"content": [
            {"type": "tool_result", "tool_use_id": use_id, "is_error": error,
             "content": [{"type": "text", "text": text}]}]}})
        return self

    def reply(self, text: str) -> str:
        self.lines.append({"type": "result", "subtype": "success", "result": text, "total_cost_usd": 0.02,
                           "usage": {"input_tokens": 6, "output_tokens": 40,
                                     "cache_read_input_tokens": 16000, "cache_creation_input_tokens": 0}})
        return "\n".join(json.dumps(line) for line in self.lines) + "\n"


def good_run(skip: tuple[str, str] | None = None, reply: str | None = None, accounts: list | None = None) -> str:
    e = Events().call(money.ACCOUNTS_TOOL, {}, {"summary": {}, "accounts": accounts or ACCOUNTS})
    for ident in ("acct-jordan", "acct-priya"):
        for frame, points in (("ONE_WEEK", WEEK), ("ONE_MONTH", MONTH)):
            if skip != (ident, frame):
                e.call(money.HISTORY_TOOL, {"accountId": ident, "itemId": f"item-{ident}", "timeFrame": frame},
                       points)
    return e.reply(reply or json.dumps({"ok": True, "accounts": ["acct-jordan", "acct-priya"]}))


class ValidateTest(unittest.TestCase):
    def test_a_good_run_keeps_the_open_accounts_in_copilots_order(self) -> None:
        out = money.validate(money.read_stream(good_run()))
        self.assertEqual([a["id"] for a in out], ["acct-jordan", "acct-priya"])
        first = out[0]
        self.assertEqual(set(first), {"id", "name", "mask", "type", "subType", "institution", "balance", "history"})
        self.assertEqual((first["name"], first["institution"], first["type"]),
                         ("Jordan Checking", "Keel Credit Union", "depository"))
        self.assertEqual(len(first["history"]["1W"]), 7)
        self.assertEqual(len(first["history"]["1M"]), 30)
        self.assertEqual(first["history"]["1W"][0], {"date": "2026-12-01", "balance": 101})

    def test_a_live_point_replaces_that_days_close(self) -> None:
        live = WEEK + [{"date": "2026-12-07T18:05:52.980Z", "balance": 999.25, "limit": None}]
        e = Events().call(money.ACCOUNTS_TOOL, {}, {"accounts": [account("acct-jordan", "Jordan Checking")]})
        e.call(money.HISTORY_TOOL, {"accountId": "acct-jordan", "timeFrame": "ONE_WEEK"}, live)
        e.call(money.HISTORY_TOOL, {"accountId": "acct-jordan", "timeFrame": "ONE_MONTH"}, MONTH)
        out = money.validate(money.read_stream(e.reply('{"ok": true, "accounts": ["acct-jordan"]}')))
        week = out[0]["history"]["1W"]
        self.assertEqual(week[-1], {"date": "2026-12-07", "balance": 999.25})
        self.assertEqual(len(week), 7)

    def test_real_estate_is_spelled_with_a_hyphen(self) -> None:
        e = Events().call(money.ACCOUNTS_TOOL, {}, {"accounts": [account("acct-home", "Lisbon Flat", "REAL_ESTATE")]})
        for frame in ("ONE_WEEK", "ONE_MONTH"):
            e.call(money.HISTORY_TOOL, {"accountId": "acct-home", "timeFrame": frame}, WEEK)
        out = money.validate(money.read_stream(e.reply('{"ok": true, "accounts": ["acct-home"]}')))
        self.assertEqual(out[0]["type"], "real-estate")

    def assertInvalid(self, stream: str, words: str) -> None:
        with self.assertRaises(money.Invalid) as caught:
            money.validate(money.read_stream(stream))
        self.assertIn(words, str(caught.exception))
        self.assertLessEqual(len(str(caught.exception)), 80)

    def test_a_missing_history_fails(self) -> None:
        self.assertInvalid(good_run(skip=("acct-priya", "ONE_MONTH")), "1 account histories are missing")

    def test_a_reply_that_names_the_wrong_accounts_fails(self) -> None:
        self.assertInvalid(good_run(reply='{"ok": true, "accounts": ["acct-jordan"]}'),
                           "claude named 1 accounts, Copilot lists 2 open")
        self.assertInvalid(good_run(reply='{"ok": true, "accounts": ["acct-jordan", "acct-priya", "acct-old"]}'),
                           "claude named 3")

    def test_a_reply_that_is_not_strict_json_fails(self) -> None:
        self.assertInvalid(good_run(reply='```json\n{"ok": true}\n```'), "not strict JSON")
        self.assertInvalid(good_run(reply='[1, 2]'), "not a JSON object")

    def test_a_reported_failure_passes_its_reason_only_when_plain(self) -> None:
        self.assertInvalid(good_run(reply='{"ok": false, "error": "Copilot returned 401"}'),
                           "claude reported: Copilot returned 401")
        with self.assertRaises(money.Invalid) as caught:
            money.validate(money.read_stream(good_run(reply=json.dumps(
                {"ok": False, "error": "could not read /Users/jordan/secret"}))))
        self.assertEqual(str(caught.exception), "claude reported a failure")

    def test_a_tool_error_is_not_data(self) -> None:
        e = Events().call(money.ACCOUNTS_TOOL, {}, "Unauthorized", error=True)
        self.assertInvalid(e.reply('{"ok": true, "accounts": []}'), "get-accounts never returned")

    def test_a_history_point_without_a_number_fails(self) -> None:
        bad = Events().call(money.ACCOUNTS_TOOL, {}, {"accounts": [account("acct-jordan", "Jordan Checking")]})
        bad.call(money.HISTORY_TOOL, {"accountId": "acct-jordan", "timeFrame": "ONE_WEEK"},
                 [{"date": "2026-12-01", "balance": "lots"}])
        bad.call(money.HISTORY_TOOL, {"accountId": "acct-jordan", "timeFrame": "ONE_MONTH"}, MONTH)
        self.assertInvalid(bad.reply('{"ok": true, "accounts": ["acct-jordan"]}'), "no date or balance")

    def test_no_reply_at_all_fails(self) -> None:
        self.assertInvalid("", "without a reply")


class RecordTest(unittest.TestCase):
    """What a run leaves on disk: the last good fetch survives a failure."""

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        self.saved = (money.BALANCES, money.ATTEMPT)
        money.BALANCES, money.ATTEMPT = self.tmp / "money" / "balances.json", self.tmp / "money" / "attempt.json"

    def tearDown(self) -> None:
        money.BALANCES, money.ATTEMPT = self.saved

    def test_success_writes_both_files_privately(self) -> None:
        error, count = money.record(good_run(), None, NOW)
        self.assertEqual((error, count), (None, 2))
        good = json.loads(money.BALANCES.read_text())
        self.assertEqual(good["fetchedAt"], "2026-12-07T13:00:00Z")
        attempt = json.loads(money.ATTEMPT.read_text())
        self.assertEqual((attempt["lastAttemptAt"], attempt["lastError"]), ("2026-12-07T13:00:00Z", None))
        self.assertEqual(attempt["usage"]["output_tokens"], 40)
        self.assertEqual(money.BALANCES.stat().st_mode & 0o777, 0o600)
        self.assertEqual(money.BALANCES.parent.stat().st_mode & 0o777, 0o700)

    def test_a_failure_keeps_the_last_good_file_and_records_why(self) -> None:
        money.record(good_run(), None, NOW)
        before = money.BALANCES.read_text()
        later = datetime(2026, 12, 7, 13, 30, tzinfo=timezone.utc)
        error, count = money.record(good_run(skip=("acct-jordan", "ONE_WEEK")), None, later)
        self.assertEqual((error, count), ("1 account histories are missing", 0))
        self.assertEqual(money.BALANCES.read_text(), before)
        attempt = json.loads(money.ATTEMPT.read_text())
        self.assertEqual((attempt["lastAttemptAt"], attempt["lastError"]),
                         ("2026-12-07T13:30:00Z", "1 account histories are missing"))

    def test_a_run_that_never_produced_a_stream_records_its_error(self) -> None:
        error, _ = money.record(None, "claude timed out after 300s", NOW)
        self.assertEqual(error, "claude timed out after 300s")
        self.assertFalse(money.BALANCES.exists())

    def test_an_institution_that_is_not_an_object_is_blank(self) -> None:
        stream = good_run(accounts=[{**account("acct-jordan", "Jordan Checking"), "institution": 7},
                                    account("acct-priya", "Priya Card", kind="credit")])
        error, _ = money.record(stream, None, NOW)
        self.assertIsNone(error)
        self.assertEqual(json.loads(money.BALANCES.read_text())["accounts"][0]["institution"], "")


class ArgvTest(unittest.TestCase):
    def test_only_the_two_copilot_tools_are_allowed(self) -> None:
        argv = money.argv("sonnet", "low")
        allowed = argv[argv.index("--allowedTools") + 1].split(",")
        self.assertEqual(allowed, [money.ACCOUNTS_TOOL, money.HISTORY_TOOL])
        self.assertEqual(argv[argv.index("--tools") + 1], "")
        self.assertEqual(argv[argv.index("--permission-mode") + 1], "default")
        self.assertIn("--strict-mcp-config", argv)
        self.assertNotIn(money.ACCOUNTS_TOOL, argv[argv.index("--disallowedTools") + 1].split(","))

    def test_the_registry_entry_is_inside_the_policy(self) -> None:
        model, effort = money.headless.registry("routines", "money")
        self.assertNotEqual(model, "haiku")
        self.assertIn(effort, ("low", "medium", "high"))


class RoutineTest(unittest.TestCase):
    """runner/money.py end to end, with HELM_CLAUDE_BIN pointing at a script that prints a
    canned stream, so no real Claude or Copilot is reached."""

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        self.stream = self.tmp / "stream.jsonl"
        fake = self.tmp / "claude"
        fake.write_text(f"#!/bin/sh\ncat > /dev/null\ncat '{self.stream}'\n")
        fake.chmod(0o755)
        self.env = dict(os.environ, HELM_STATE=str(self.tmp / "state"), HELM_CLAUDE_BIN=str(fake))

    def run_routine(self) -> subprocess.CompletedProcess:
        return subprocess.run([sys.executable, str(HERE / "money_fetch.py")], env=self.env,
                              capture_output=True, text=True, timeout=60)

    def test_pass_then_fail(self) -> None:
        self.stream.write_text(good_run())
        done = self.run_routine()
        self.assertEqual((done.returncode, done.stdout.strip()), (0, "PASS  2 accounts"), done.stderr)
        self.stream.write_text(good_run(reply='{"ok": false, "error": "Copilot is down"}'))
        done = self.run_routine()
        self.assertEqual((done.returncode, done.stdout.strip()), (1, "FAIL  claude reported: Copilot is down"))
        self.assertNotIn("Jordan", done.stdout + done.stderr)
        folder = self.tmp / "state" / "money"
        self.assertEqual(len(json.loads((folder / "balances.json").read_text())["accounts"]), 2)
        self.assertEqual(json.loads((folder / "attempt.json").read_text())["lastError"],
                         "claude reported: Copilot is down")


if __name__ == "__main__":
    unittest.main()
