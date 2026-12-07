"""install-routines.sh against a fake launchctl and a temp HOME, so no real job is touched.

The script runs from a copy of the engine whose scripts/check.sh is a stub, so the install's
check gate is exercised without the suites running themselves recursively.

    python3 -m unittest runner/test_install_routines.py
"""
from __future__ import annotations

import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ENGINE = HERE.parent

STUB_CHECK = """#!/bin/bash
echo "$*" >> "$CHECK_LOG"
[ -f "$CHECK_FAILS" ] && { echo "FAIL: runner (fast tier)"; exit 1; }
echo "PASS: fast tier, guard engine"
"""

FAKE_LAUNCHCTL = """#!/bin/bash
echo "$*" >> "$LAUNCHCTL_LOG"
exit 0
"""


class InstallTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.home = root / "home"
        self.state = root / "state"
        self.agents = self.home / "Library" / "LaunchAgents"
        self.disabled = self.state / "disabled"
        bin_dir = root / "bin"
        bin_dir.mkdir()
        fake = bin_dir / "launchctl"
        fake.write_text(FAKE_LAUNCHCTL)
        fake.chmod(0o755)
        self.log = root / "launchctl.log"
        engine = root / "engine"
        shutil.copytree(ENGINE / "runner", engine / "runner", symlinks=True,
                        ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copy(ENGINE / "models.json", engine / "models.json")
        (engine / "scripts").mkdir()
        (engine / "scripts" / "check.sh").write_text(STUB_CHECK)
        (engine / "scripts" / "check.sh").chmod(0o755)
        self.script = engine / "runner" / "install-routines.sh"
        self.check_log, self.check_fails = root / "check.log", root / "check-fails"
        self.env = {**os.environ, "HOME": str(self.home), "HELM_STATE": str(self.state),
                    "PATH": f"{bin_dir}:{os.environ['PATH']}", "LAUNCHCTL_LOG": str(self.log),
                    "CHECK_LOG": str(self.check_log), "CHECK_FAILS": str(self.check_fails)}

    def run_script(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run([str(self.script), *args], env=self.env, capture_output=True, text=True, timeout=120)

    def install(self) -> str:
        done = self.run_script()
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        return done.stdout

    def calls(self) -> list[str]:
        return self.log.read_text().splitlines() if self.log.exists() else []

    def test_a_paused_routine_stays_parked_and_unloaded(self) -> None:
        self.disabled.mkdir(parents=True)
        parked = self.disabled / "com.helm.capture.plist"
        parked.write_text("stale")
        self.agents.mkdir(parents=True)
        (self.agents / "com.helm.capture.plist").write_text("left by an interrupted pause")

        out = self.install()

        self.assertIn("paused com.helm.capture", out)
        self.assertFalse((self.agents / "com.helm.capture.plist").exists())
        self.assertEqual(plistlib.loads(parked.read_bytes())["Label"], "com.helm.capture")
        bootstraps = [c for c in self.calls() if c.startswith("bootstrap")]
        self.assertFalse([c for c in bootstraps if "com.helm.capture" in c], bootstraps)
        self.assertTrue([c for c in bootstraps if "com.helm.backup.plist" in c], bootstraps)
        self.assertTrue((self.agents / "com.helm.backup.plist").is_file())

    def test_with_nothing_paused_every_routine_is_loaded(self) -> None:
        out = self.install()
        self.assertNotIn("paused", out)
        self.assertTrue((self.agents / "com.helm.capture.plist").is_file())
        self.assertTrue([c for c in self.calls() if c.startswith("bootstrap") and "com.helm.capture" in c])

    def test_the_fast_checks_run_first_and_a_failure_installs_nothing(self) -> None:
        self.install()
        self.assertEqual(self.check_log.read_text().split("\n")[0], "--fast --part guard,engine")
        self.check_fails.touch()
        shutil.rmtree(self.agents)
        self.log.unlink()
        done = self.run_script()
        self.assertEqual(done.returncode, 1)
        self.assertIn("FAIL  the checks failed, so nothing was installed", done.stdout)
        self.assertEqual(self.calls(), [])
        self.assertFalse(self.agents.exists())

    def test_uninstalling_runs_no_checks(self) -> None:
        self.check_fails.touch()
        done = self.run_script("--uninstall")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertFalse(self.check_log.exists())


if __name__ == "__main__":
    unittest.main()
