"""The doctor routine: the check run against a fake doctor whose output each test writes, then
the routine script run for real in a throwaway engine, vault and state.

The fake prints whatever is in its `out.txt` and exits with the number in its `code`, the way
the skills repo's doctor prints `== section` lines, one `PASS|FAIL|MANUAL` line per probe and
a summary line."""
from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
ENGINE = HERE.parent
sys.path.insert(0, str(HERE / "checks"))

import check_doctor  # noqa: E402
from check_doctor import DoctorError, fingerprint, parse  # noqa: E402

FAKE = """#!/bin/bash
here=$(cd "$(dirname "$0")" && pwd)
if [ -t 0 ]; then echo "stdin is a terminal"; exit 3; fi
if read -r line; then echo "stdin had input"; exit 3; fi
cat "$here/out.txt"
exit "$(cat "$here/code")"
"""

GIT_ID = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
          "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"}


def doctor_output(fails: list[str] = (), manual: list[str] = (), passes: list[str] = ("keel-guarded",)) -> str:
    lines = ["== repos"]
    lines += [f"{'PASS':<6} {p:<32} fine" for p in passes]
    lines += [f"{'FAIL':<6} {p:<32} {p} is broken" for p in fails]
    lines += ["== global"]
    lines += [f"{'MANUAL':<6} {p:<32} only Jordan can do this" for p in manual]
    lines.append(f"== {len(passes)} pass, {len(fails)} fail, {len(manual)} manual")
    return "\n".join(lines) + "\n"


class ParseTest(unittest.TestCase):
    def test_probes_are_named_by_section(self) -> None:
        probes = parse(doctor_output(fails=["compiler-ci"], manual=["sign-in"]))
        self.assertEqual([(p.verdict, p.name) for p in probes],
                         [("PASS", "repos/keel-guarded"), ("FAIL", "repos/compiler-ci"), ("MANUAL", "global/sign-in")])
        self.assertEqual(probes[1].line, "repos/compiler-ci: compiler-ci is broken")

    def test_a_missing_or_disagreeing_summary_is_an_error(self) -> None:
        with self.assertRaisesRegex(DoctorError, "no summary"):
            parse("== repos\nPASS   keel  fine\n")
        with self.assertRaisesRegex(DoctorError, "lines say 1, 0, 0"):
            parse("== repos\nPASS   keel  fine\n== 2 pass, 0 fail, 0 manual\n")

    def test_batch_mode_s_summary_and_clean_lines_are_read(self) -> None:
        probes = parse("CLEAN  trash  removed 3 folders\n== repos\nPASS   keel  fine\nFAIL   compiler  broken\n"
                       "== 1 pass, 1 fail, 0 manual\ndoctor: 1 pass, 1 fail, 0 manual, 1 cleaned (2026-09-20T12:00:00Z)\n")
        self.assertEqual([p.name for p in probes], ["repos/keel", "repos/compiler"])
        with self.assertRaisesRegex(DoctorError, "lines say 1, 0, 0"):
            parse("== repos\nPASS   keel  fine\n== 1 pass, 0 fail, 0 manual\ndoctor: 2 pass, 0 fail, 0 manual, 0 cleaned (x)\n")

    def test_no_probes_at_all_is_an_error(self) -> None:
        with self.assertRaisesRegex(DoctorError, "ran no probes"):
            parse("== 0 pass, 0 fail, 0 manual\n")


class FingerprintTest(unittest.TestCase):
    def test_nothing_failing_has_no_fingerprint(self) -> None:
        self.assertIsNone(fingerprint(set(), {"failing": ["a"], "fingerprint": "old"}))

    def test_a_subset_of_last_runs_failures_carries_the_fingerprint(self) -> None:
        last = {"failing": ["a", "b"], "fingerprint": "old"}
        self.assertEqual(fingerprint({"a", "b"}, last), "old")
        self.assertEqual(fingerprint({"a"}, last), "old")

    def test_a_new_failure_moves_it(self) -> None:
        new = fingerprint({"a", "c"}, {"failing": ["a", "b"], "fingerprint": "old"})
        self.assertNotEqual(new, "old")
        self.assertEqual(new, fingerprint({"c", "a"}, {}))


class CheckTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.skills, self.vault, self.state = (self.root / n for n in ("skills", "vault", "state"))
        self.doctor = self.skills / "scripts" / "doctor" / "doctor.sh"
        self.doctor.parent.mkdir(parents=True)
        self.doctor.write_text(FAKE)
        self.doctor.chmod(0o755)
        self.vault.mkdir()
        env = mock.patch.dict(os.environ, {"HELM_SKILLS_ROOT": str(self.skills), "HELM_VAULT_ROOT": str(self.vault),
                                           "HELM_STATE": str(self.state)})
        env.start()
        self.addCleanup(env.stop)
        self.day = "2026-12-06"

    def say(self, text: str, code: int) -> None:
        (self.doctor.parent / "out.txt").write_text(text)
        (self.doctor.parent / "code").write_text(str(code))

    def run_check(self, *extra: str) -> tuple[int, str]:
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = check_doctor.main(["--status", "--day", self.day, *extra])
        return rc, buf.getvalue()

    def status(self) -> dict:
        return json.loads((self.state / "status" / "doctor.json").read_text())

    def last(self) -> dict:
        return json.loads((self.state / "doctor" / "last.json").read_text())

    def report(self) -> Path:
        return self.vault / "Inbox" / "runs" / "doctor" / f"{self.day}.md"

    def test_a_clean_run_passes_and_writes_no_report(self) -> None:
        self.report().parent.mkdir(parents=True)
        self.report().write_text("stale")
        self.say(doctor_output(), 0)
        rc, out = self.run_check()
        self.assertEqual(rc, 0)
        self.assertEqual(out, "PASS  1 probes, 0 manual, nothing failing\n")
        s = self.status()
        self.assertEqual((s["result"], s["failures"], s["problems"], s["fingerprint"], s["report"]),
                         ("pass", 0, [], None, None))
        self.assertFalse(self.report().exists())
        self.assertEqual(self.last()["failing"], [])

    def test_a_failure_flags_writes_the_report_and_remembers_it(self) -> None:
        self.say(doctor_output(fails=["compiler-ci"], manual=["sign-in"]), 1)
        rc, out = self.run_check()
        self.assertEqual(rc, 1)
        self.assertIn("FAIL  (new) repos/compiler-ci: compiler-ci is broken\n", out)
        self.assertIn("MANUAL  global/sign-in: only Jordan can do this\n", out)
        s = self.status()
        self.assertEqual((s["result"], s["failures"], s["manual"]), ("flagged", 1, 1))
        self.assertEqual(s["problems"], ["repos/compiler-ci: compiler-ci is broken"])
        self.assertEqual(s["report"], f"Inbox/runs/doctor/{self.day}.md")
        self.assertIsInstance(s["fingerprint"], str)
        self.assertEqual(self.last(), {**self.last(), "failing": ["repos/compiler-ci"], "fingerprint": s["fingerprint"]})
        text = self.report().read_text()
        self.assertIn(f"title: Doctor {self.day}", text)
        self.assertIn("- **new** `repos/compiler-ci`: compiler-ci is broken", text)
        self.assertIn("## Only you can do these\n\n- `global/sign-in`: only Jordan can do this", text)
        self.assertIn("== 1 pass, 1 fail, 1 manual", text)

    def test_the_fingerprint_moves_only_when_a_new_probe_fails(self) -> None:
        self.say(doctor_output(fails=["compiler-ci", "keel-hook"]), 1)
        self.run_check()
        first = self.status()["fingerprint"]

        self.say(doctor_output(fails=["compiler-ci", "keel-hook"]), 1)
        self.run_check()
        self.assertEqual(self.status()["fingerprint"], first, "the same failures alert once")

        self.say(doctor_output(fails=["keel-hook"]), 1)
        rc, out = self.run_check()
        self.assertEqual(self.status()["fingerprint"], first, "a fixed probe is no news")
        self.assertIn("FAIL  repos/keel-hook", out)
        self.assertNotIn("(new)", out)

        self.say(doctor_output(fails=["keel-hook", "lisbon-sync"]), 1)
        self.run_check()
        self.assertNotEqual(self.status()["fingerprint"], first, "a new failure alerts again")
        self.assertIn("**new** `repos/lisbon-sync`", self.report().read_text())
        self.assertNotIn("**new** `repos/keel-hook`", self.report().read_text())

    def test_manual_lines_alone_pass_but_keep_a_report(self) -> None:
        self.say(doctor_output(manual=["sign-in"]), 0)
        rc, out = self.run_check()
        self.assertEqual(rc, 0)
        self.assertEqual(self.status()["result"], "pass")
        self.assertEqual(self.status()["report"], f"Inbox/runs/doctor/{self.day}.md")
        self.assertIn("only Jordan can do this", self.report().read_text())

    def test_a_missing_doctor_fails_with_a_clear_line_and_keeps_the_memory(self) -> None:
        self.say(doctor_output(fails=["compiler-ci"]), 1)
        self.run_check()
        before = self.last()
        self.doctor.unlink()
        rc, out = self.run_check()
        self.assertEqual(rc, 2)
        self.assertRegex(out, r"^FAIL  the doctor is missing: .*scripts/doctor/doctor\.sh \(set HELM_SKILLS_ROOT")
        s = self.status()
        self.assertEqual((s["result"], s["failures"]), ("fail", 1))
        self.assertIn("the doctor is missing", s["problems"][0])
        self.assertEqual(self.last(), before)

    def test_output_that_cannot_be_read_fails(self) -> None:
        self.say("== repos\nsomething went wrong\n", 1)
        rc, out = self.run_check()
        self.assertEqual(rc, 2)
        self.assertIn("no summary line", out)
        self.say(doctor_output(), 1)
        rc, out = self.run_check()
        self.assertEqual(rc, 2)
        self.assertIn("exited 1 with no failing probe", out)

    def test_without_status_nothing_is_written(self) -> None:
        self.say(doctor_output(fails=["compiler-ci"]), 1)
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = check_doctor.main(["--day", self.day])
        self.assertEqual(rc, 1)
        self.assertFalse(self.state.exists())
        self.assertFalse(self.report().exists())


class RoutineTest(unittest.TestCase):
    """doctor.sh for real: the status, the report and a vault commit of only its folder."""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.home, self.vault, self.engine, self.state, self.skills = (
            self.root / n for n in ("home", "vault", "engine", "state", "skills"))
        for p in (self.home, self.vault):
            p.mkdir()
        for rel in ("runner/routines/doctor.sh", "runner/checks/check_doctor.py", "runner/status.py"):
            (self.engine / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ENGINE / rel, self.engine / rel)
        (self.engine / "runner" / "alerts.py").write_text("")
        self.doctor = self.skills / "scripts" / "doctor" / "doctor.sh"
        self.doctor.parent.mkdir(parents=True)
        self.doctor.write_text(FAKE)
        (self.vault / "note.md").write_text("hello\n")
        (self.vault / "Inbox").mkdir()
        (self.vault / "Inbox" / "loose.md").write_text("not the routine's\n")
        self.git("init", "-q", "-b", "main")
        self.git("add", "note.md")
        self.git("commit", "-qm", "v")

    def git(self, *argv: str) -> str:
        return subprocess.run(["git", "-C", str(self.vault), *argv], check=True, capture_output=True, text=True,
                              env={**os.environ, **GIT_ID}).stdout

    def run_routine(self, text: str, code: int) -> subprocess.CompletedProcess:
        (self.doctor.parent / "out.txt").write_text(text)
        (self.doctor.parent / "code").write_text(str(code))
        env = {"HOME": str(self.home), "PATH": os.environ["PATH"], "HELM_VAULT_ROOT": str(self.vault),
               "HELM_STATE": str(self.state), "HELM_SKILLS_ROOT": str(self.skills), **GIT_ID}
        return subprocess.run(["/bin/bash", str(self.engine / "runner" / "routines" / "doctor.sh")],
                              env=env, capture_output=True, text=True, timeout=60)

    def test_a_flagged_run_commits_only_the_report_folder(self) -> None:
        run = self.run_routine(doctor_output(fails=["compiler-ci"]), 1)
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertIn("FLAGGED  1 failing, 1 new", run.stdout)
        status = json.loads((self.state / "status" / "doctor.json").read_text())
        self.assertEqual(status["result"], "flagged")
        [day_file] = self.git("ls-files", "Inbox").split()
        self.assertRegex(day_file, r"^Inbox/runs/doctor/\d{4}-\d{2}-\d{2}\.md$")
        self.assertEqual(self.git("status", "--porcelain").strip(), "?? Inbox/loose.md")

        run = self.run_routine(doctor_output(), 0)
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertEqual(self.git("ls-files", "Inbox").strip(), "", "a clean run clears and commits the report")
        self.assertIn("Clear the", self.git("log", "-1", "--format=%s"))

    def test_a_missing_doctor_is_the_routines_failure(self) -> None:
        self.doctor.unlink()
        run = self.run_routine("", 0)
        self.assertEqual(run.returncode, 1)
        self.assertIn("FAIL  the doctor is missing", run.stdout)
        status = json.loads((self.state / "status" / "doctor.json").read_text())
        self.assertEqual(status["result"], "fail")


if __name__ == "__main__":
    unittest.main()
