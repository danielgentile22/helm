"""The crash watch routine, run for real against a throwaway engine, vault, state and model.

The script, the real check and the real status writer are copied into a temporary engine
whose alerts are a stub. The crash folder holds fictional reports written per test, dated
from the real clock since the routine's window ends whenever it runs. A stub `claude` on
the PATH records its arguments."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path

from test_check_crashes import write

HERE = Path(__file__).resolve().parent
ENGINE = HERE.parent

CLAUDE = """#!/bin/bash
mkdir -p "$STUB_CALLS"
printf '%s\\0' "$@" > "$STUB_CALLS/call-$$-$RANDOM"
echo "Warning: this sign-in ends soon." >&2
[ -f "$STUB_CLAUDE_FAILS" ] && { echo "stub refused"; exit 1; }
echo "**Keel** crashed in a loop. Try the stub fix."
"""

GIT_ID = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
          "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"}


class CrashWatchTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.home, self.vault, self.engine, self.bin, self.state, self.crashes = (
            self.root / n for n in ("home", "vault", "engine", "bin", "state", "crashes"))
        for p in (self.home, self.vault, self.bin, self.crashes):
            p.mkdir()
        for rel in ("runner/routines/crash-watch.sh", "runner/checks/check_crashes.py", "runner/status.py",
                    "runner/claude-token.sh", "models.json"):
            (self.engine / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ENGINE / rel, self.engine / rel)
        (self.engine / "runner" / "alerts.py").write_text("")
        (self.bin / "claude").write_text(CLAUDE)
        (self.bin / "claude").chmod(0o755)
        (self.vault / "note.md").write_text("hello\n")
        for argv in (["init", "-q", "-b", "main"], ["add", "-A"], ["commit", "-qm", "v"]):
            self.git(*argv)
        self.calls = self.root / "calls.txt"
        self.now = datetime.now().astimezone()
        self.day = self.now.strftime("%Y-%m-%d")

    def env(self) -> dict:
        return {"HOME": str(self.home), "PATH": f"{self.bin}:{os.environ['PATH']}",
                "HELM_VAULT_ROOT": str(self.vault), "HELM_STATE": str(self.state),
                "HELM_CRASH_DIRS": f"{self.crashes}:{self.root / 'absent'}",
                "STUB_CALLS": str(self.calls), "STUB_CLAUDE_FAILS": str(self.root / "claude-fails"), **GIT_ID}

    def git(self, *argv: str) -> str:
        return subprocess.run(["git", "-C", str(self.vault), *argv], check=True, capture_output=True, text=True,
                              env={**os.environ, **GIT_ID}).stdout

    def run_watch(self) -> subprocess.CompletedProcess:
        return subprocess.run(["/bin/bash", str(self.engine / "runner" / "routines" / "crash-watch.sh")],
                              env=self.env(), capture_output=True, text=True, timeout=60)

    def loop(self) -> None:
        start = self.now - timedelta(hours=3)
        for i in range(4):
            write(self.crashes, "Keel", start + timedelta(minutes=5 * i), n=i)

    def status(self) -> dict:
        return json.loads((self.state / "status" / "crash-watch.json").read_text())

    def report(self) -> Path:
        return self.vault / "Inbox" / "runs" / "crash-watch" / f"{self.day}.md"

    def model_calls(self) -> list[list[str]]:
        if not self.calls.exists():
            return []
        return [p.read_text().split("\0")[:-1] for p in sorted(self.calls.iterdir())]

    def test_a_clean_week_passes_silently_with_no_report_and_no_model_call(self) -> None:
        write(self.crashes, "Keel", self.now - timedelta(days=1))
        run = self.run_watch()
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertEqual(run.stdout, "PASS  1 crash in 7 days, nothing to flag\n")
        self.assertEqual(self.status()["result"], "pass")
        self.assertIsNone(self.status()["report"])
        self.assertFalse(self.report().exists())
        self.assertEqual(self.model_calls(), [])

    def test_a_flagged_week_writes_the_report_flags_the_status_and_commits(self) -> None:
        self.loop()
        run = self.run_watch()
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertEqual(run.stdout, f"FLAGGED  1, report written to {self.report()}\n")
        status = self.status()
        self.assertEqual((status["result"], status["failures"], status["report"]), ("flagged", 1, str(self.report())))
        self.assertIsNone(status["last_success"])
        text = self.report().read_text()
        self.assertIn(f"title: Crash watch {self.day}", text)
        self.assertIn("FLAG  Keel: 4 crashes (EXC_CRASH SIGABRT x4) in 7 days, 1 loop of 3 or more", text)
        self.assertIn("## What it means\n\n**Keel** crashed in a loop. Try the stub fix.", text)
        self.assertNotIn("sign-in", text, "claude's notices on stderr stay out of the report")
        self.assertIn("sign-in ends soon", run.stderr)
        self.assertEqual(self.git("status", "--porcelain"), "")
        self.assertEqual(self.git("ls-files", "Inbox").strip(), f"Inbox/runs/crash-watch/{self.day}.md")

        [argv] = self.model_calls()
        self.assertEqual(argv[argv.index("--model") + 1], "sonnet")
        self.assertEqual(argv[argv.index("--effort") + 1], "low")
        self.assertEqual(argv[argv.index("--tools") + 1], "")
        self.assertIn("## Keel (crash, 4 reports)", argv[argv.index("-p") + 1])

    def test_twice_the_same_day_leaves_one_identical_report(self) -> None:
        self.loop()
        self.run_watch()
        first = self.report().read_text()
        self.run_watch()
        self.assertEqual(self.report().read_text(), first)
        self.assertEqual(len(self.git("ls-files", "Inbox").splitlines()), 1)
        self.assertEqual(len(json.loads((self.state / "crash-watch" / "seen.json").read_text())["crashes"]), 4)

    def test_a_clean_run_after_a_flagged_one_clears_the_report(self) -> None:
        self.loop()
        self.run_watch()
        for p in self.crashes.iterdir():
            p.unlink()
        self.assertEqual(self.run_watch().returncode, 0)
        self.assertFalse(self.report().exists())
        self.assertEqual(self.git("ls-files", "Inbox"), "")
        self.assertEqual(self.status()["result"], "pass")

    def test_a_failed_model_call_still_writes_the_findings(self) -> None:
        self.loop()
        (self.root / "claude-fails").write_text("")
        self.assertEqual(self.run_watch().returncode, 0)
        text = self.report().read_text()
        self.assertIn("FLAG  Keel", text)
        self.assertIn("Claude could not write the explanation this run", text)
        self.assertIn("stub refused", text)
        self.assertIn("sign-in ends soon", text, "a failed call keeps what claude said on stderr")
        self.assertEqual(self.status()["result"], "flagged")

    def test_a_broken_check_is_the_routine_s_own_failure(self) -> None:
        (self.engine / "runner" / "checks" / "check_crashes.py").write_text("raise SystemExit('boom')\n")
        run = self.run_watch()
        self.assertEqual(run.returncode, 1)
        self.assertEqual(self.status()["result"], "fail")
        self.assertIn("boom", run.stdout)
        self.assertFalse(self.report().exists())


if __name__ == "__main__":
    unittest.main()
