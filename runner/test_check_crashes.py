"""The crash check against fictional reports: the fixtures in `fixtures/crashes/` and reports
written per test. Nothing here reads this machine's own crash folders.

    python3 -m unittest discover -s runner -p 'test_check_crashes.py'
"""
from __future__ import annotations

import contextlib
import io
import json
import sys
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "checks"))

import check_crashes as cc  # noqa: E402

FIXTURES = HERE / "fixtures" / "crashes"
TZ = ZoneInfo("America/New_York")
NOW = datetime(2026, 9, 20, 8, 0, tzinfo=TZ)


def write(folder: Path, process: str, at: datetime, kind: str = "crash", n: int = 0) -> Path:
    """One fictional report of `kind`: crash, slow-exit, memory or fault."""
    name = {"memory": "JetsamEvent", "fault": f"ExcUserFault_{process}"}.get(kind, process)
    path = folder / f"{name}-{at:%Y-%m-%d-%H%M%S}-{n}.ips"
    header = {"app_name": process, "name": process, "timestamp": at.strftime("%Y-%m-%d %H:%M:%S.00 %z"),
              "bug_type": "298" if kind == "memory" else "309",
              "incident_id": f"{process}-{at.isoformat()}-{n}"}
    term = ({"namespace": "LIBXPC", "indicator": "XPC_EXIT_REASON_SIGTERM_TIMEOUT"} if kind == "slow-exit"
            else {"namespace": "SIGNAL", "indicator": "Abort trap: 6"})
    body = {"exception": {"type": "EXC_CRASH", "signal": "SIGKILL" if kind == "slow-exit" else "SIGABRT"},
            "termination": term, "faultingThread": 0, "usedImages": [{"name": process}],
            "threads": [{"frames": [{"imageIndex": 0, "symbol": "main"}]}]}
    path.write_text(json.dumps(header) + "\n" + json.dumps(body, indent=1))
    return path


class Folder(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)

    def crashes(self, process: str, times: list[datetime], kind: str = "crash") -> None:
        for i, at in enumerate(times):
            write(self.dir, process, at, kind, i)

    def judge(self, history: dict | None = None, days: int = 7) -> list[cc.Flag]:
        reports, _ = cc.scan([self.dir])
        return cc.judge(reports, NOW, days, history or {"since": None, "crashes": {}})

    def flagged(self, **kw) -> dict[str, cc.Flag]:
        return {f.process: f for f in self.judge(**kw)}


class ReadTest(unittest.TestCase):
    def test_each_fixture_is_sorted_into_its_kind_and_a_diag_file_is_not_read(self) -> None:
        reports, notes = cc.scan([FIXTURES])
        self.assertEqual(notes, [])
        self.assertEqual(sorted((r.process, r.kind) for r in reports),
                         [("Compiler", "fault"), ("Keel", "crash"), ("kernel", "panic")])

    def test_a_report_with_data_after_its_body_still_parses(self) -> None:
        keel = cc.read_report(FIXTURES / "Keel-2026-09-18-101500.ips")
        self.assertEqual(keel.signature, "EXC_BREAKPOINT SIGTRAP")
        self.assertEqual(keel.at, datetime(2026, 9, 18, 10, 15, tzinfo=TZ))
        self.assertEqual(keel.incident, "00000000-0000-4000-8000-00000000A001")

    def test_a_slow_exit_is_not_a_crash(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            path = write(Path(d), "syncd", NOW, "slow-exit")
            self.assertEqual(cc.read_report(path).kind, "slow-exit")

    def test_a_missing_folder_is_skipped_and_an_unreadable_one_is_named(self) -> None:
        reports, notes = cc.scan([FIXTURES / "nothing-here"])
        self.assertEqual((reports, notes), ([], []))
        with tempfile.TemporaryDirectory() as d:
            locked = Path(d) / "DiagnosticReports"
            locked.mkdir()
            locked.chmod(0)
            try:
                _, notes = cc.scan([locked])
            finally:
                locked.chmod(0o755)
        self.assertEqual(notes, [f"DiagnosticReports in {d} is not readable without sudo"])


class ThresholdTest(Folder):
    def test_a_one_off_crash_and_four_spread_out_are_not_flagged(self) -> None:
        self.crashes("Compiler", [NOW - timedelta(days=2)])
        self.crashes("Keel", [NOW - timedelta(days=d) for d in (1, 2, 3, 4)])
        self.assertEqual(self.judge(), [])

    def test_five_crashes_in_the_window_are_flagged_and_older_ones_do_not_count(self) -> None:
        self.crashes("Keel", [NOW - timedelta(days=d, hours=2) for d in range(5)])
        self.crashes("Compiler", [NOW - timedelta(days=d) for d in (1, 2, 3, 8, 9, 10)])
        flags = self.flagged()
        self.assertEqual(set(flags), {"Keel"})
        self.assertEqual(flags["Keel"].reasons, [])

    def test_three_within_an_hour_is_a_loop_even_below_five(self) -> None:
        start = NOW - timedelta(days=1)
        self.crashes("Keel", [start, start + timedelta(minutes=20), start + timedelta(minutes=55)])
        self.crashes("Compiler", [start, start + timedelta(minutes=40), start + timedelta(minutes=110)])
        flags = self.flagged()
        self.assertEqual(set(flags), {"Keel"})
        self.assertEqual(flags["Keel"].reasons, ["1 loop of 3 or more within an hour"])

    def test_separate_bursts_count_as_separate_loops(self) -> None:
        bursts = [NOW - timedelta(days=d, minutes=m) for d in (1, 3) for m in (0, 5, 10, 15)]
        self.assertEqual(cc.loops([t for t in bursts]), 2)

    def test_slow_exits_and_guard_faults_never_flag_however_many(self) -> None:
        self.crashes("syncd", [NOW - timedelta(minutes=m) for m in range(0, 300, 10)], "slow-exit")
        self.crashes("Keel", [NOW - timedelta(minutes=m) for m in range(0, 60, 10)], "fault")
        self.assertEqual(self.judge(), [])

    def test_a_panic_is_always_flagged_on_its_own(self) -> None:
        reports, _ = cc.scan([FIXTURES])
        flags = cc.judge(reports, datetime(2026, 9, 18, 13, 0, tzinfo=TZ), 7, {"crashes": {}})
        self.assertEqual([(f.process, f.kind) for f in flags], [("kernel", "panic")])
        self.assertIn("1 kernel panic in 7 days", flags[0].line(7))

    def test_memory_reports_flag_only_in_a_cluster(self) -> None:
        self.crashes("memory", [NOW - timedelta(days=d) for d in (1, 3, 5)], "memory")
        self.assertEqual(self.judge(), [])
        self.crashes("memory2", [NOW - timedelta(hours=h) for h in (2, 4, 6)], "memory")
        self.assertEqual([f.kind for f in self.judge()], ["memory"])


class NewCrasherTest(Folder):
    def test_a_new_crasher_is_flagged_only_when_the_history_reaches_back_four_weeks(self) -> None:
        self.crashes("Keel", [NOW - timedelta(days=1), NOW - timedelta(days=3)])
        self.assertEqual(self.judge(), [], "a folder with one week in it cannot say what is new")

        deep = {"since": (NOW - timedelta(days=40)).isoformat(), "crashes": {}}
        flags = self.flagged(history=deep)
        self.assertEqual(flags["Keel"].reasons, ["new: no crash in the 28 days before"])

        deep["crashes"]["old"] = ["Keel", (NOW - timedelta(days=20)).isoformat()]
        self.assertEqual(self.judge(history=deep), [], "it crashed before, so it is not new")

    def test_the_ledger_adds_each_crash_once_and_forgets_past_six_weeks(self) -> None:
        self.crashes("Keel", [NOW - timedelta(days=1)])
        self.crashes("syncd", [NOW - timedelta(days=1)], "slow-exit")
        reports, _ = cc.scan([self.dir])
        old = {"since": "2026-07-01T00:00:00-04:00",
               "crashes": {"gone": ["Compiler", (NOW - timedelta(days=50)).isoformat()]}}
        once = cc.remember(old, reports, NOW)
        self.assertEqual(once["since"], "2026-07-01T00:00:00-04:00")
        self.assertEqual([v[0] for v in once["crashes"].values()], ["Keel"])
        self.assertEqual(cc.remember(once, reports, NOW), once)


class EvidenceTest(unittest.TestCase):
    def test_evidence_names_the_exception_the_notes_and_the_crashed_thread(self) -> None:
        reports, _ = cc.scan([FIXTURES])
        keel = [r for r in reports if r.process == "Keel"]
        text = cc.evidence([cc.Flag("Keel", "crash", keel)])
        self.assertIn("## Keel (crash, 1 reports)", text)
        self.assertIn("1 of 1 reports share this exception and top frame", text)
        self.assertIn('"type": "EXC_BREAKPOINT"', text)
        self.assertIn("Unexpectedly found nil", text)
        self.assertIn("0. _assertionFailure(_:_:file:line:flags:) (libswiftCore.dylib)", text)
        self.assertIn("1. SyncEngine.apply(_:) (Keel)", text)
        self.assertIn("2. +3000 (Keel)", text)
        self.assertNotIn("mach_msg2_trap", text)

    def test_a_panic_shows_its_panic_string(self) -> None:
        reports, _ = cc.scan([FIXTURES])
        panic = [r for r in reports if r.kind == "panic"]
        self.assertIn("watchdog timeout", cc.evidence([cc.Flag("kernel", "panic", panic)]))


class CommandTest(Folder):
    def run_main(self, *extra: str) -> tuple[int, str]:
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = cc.main(["--dir", str(self.dir), "--now", NOW.isoformat(), *extra])
        return rc, out.getvalue()

    def test_a_clean_week_passes_and_says_what_it_did_not_count(self) -> None:
        self.crashes("Keel", [NOW - timedelta(days=2)])
        self.crashes("syncd", [NOW - timedelta(days=2)], "slow-exit")
        rc, out = self.run_main()
        self.assertEqual(rc, 0)
        self.assertEqual(out.splitlines(), [
            "INFO  not counted: 1 one-off crashes below the thresholds, "
            "1 slow exits (launchd killed a daemon that took too long to quit)",
            "PASS  1 crash in 7 days, nothing to flag"])

    def test_a_flagged_week_exits_one_with_a_line_per_flag_and_writes_the_evidence(self) -> None:
        start = NOW - timedelta(days=1)
        self.crashes("Keel", [start + timedelta(minutes=m) for m in (0, 10, 20, 30, 40)])
        evidence = self.dir / "evidence.txt"
        history = self.dir / "state" / "seen.json"
        rc, out = self.run_main("--evidence", str(evidence), "--history", str(history))
        self.assertEqual(rc, 1)
        lines = out.splitlines()
        self.assertEqual(lines[0], "FLAG  Keel: 5 crashes (EXC_CRASH SIGABRT x5) in 7 days, "
                                   "1 loop of 3 or more within an hour, latest 2026-09-19 08:40")
        self.assertEqual(lines[-1], "FAIL  1 flagged, 5 crashes in 7 days")
        self.assertIn("## Keel (crash, 5 reports)", evidence.read_text())
        self.assertEqual(len(json.loads(history.read_text())["crashes"]), 5)

        again = self.run_main("--evidence", str(evidence), "--history", str(history))
        self.assertEqual(again, (rc, out))
        self.assertEqual(len(json.loads(history.read_text())["crashes"]), 5)


if __name__ == "__main__":
    unittest.main()
