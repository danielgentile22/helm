"""The integrity check's service lines, over a catalog and a machine built in the test.

Nothing here runs `launchctl` and nothing opens a socket: the machine's answers are handed
in, so every state can be produced on demand. test_services.py covers the probe itself.

    python3 -m unittest discover -s runner -p 'test_*.py'
"""
from __future__ import annotations

import sys
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE / "checks")]

import check_service  # noqa: E402
import services  # noqa: E402

NOW = datetime(2026, 9, 20, 12, 0, tzinfo=timezone.utc)
SPEC = """
[service.keel]
program = "serve.py"
port = 8700
health = "/health"
"""


class CheckServiceTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        repo = Path(tmp.name) / "keel"
        repo.mkdir()
        (repo / services.SPEC_FILE).write_text(SPEC)
        self.found = services.build([(repo / services.SPEC_FILE, False)], set())
        self.jobs: dict = {"com.helm.keel": services.LaunchdJob(41, None)}
        self.ok = True

    def machine(self) -> services.Machine:
        return services.Machine(agents=Path("/nowhere"), jobs=lambda: self.jobs,
                                reach=lambda h: (self.ok, 200 if self.ok else None, 3, None if self.ok else "ConnectionRefusedError"),
                                serve_status=lambda: None, run=lambda argv: (0, ""), age=lambda pid: 86400)

    def test_installed_and_answering_says_nothing(self) -> None:
        """Silence is the passing case. A routine that writes something every day is a routine
        you stop reading."""
        self.assertEqual(check_service.problems(self.found, self.machine(), NOW), [])

    def test_installed_and_silent_names_the_address(self) -> None:
        self.ok = False
        [line] = check_service.problems(self.found, self.machine(), NOW)
        self.assertTrue(line.startswith("FAIL  keel: running but http://127.0.0.1:8700/health does not answer"))

    def test_named_in_a_spec_but_never_installed_names_the_installer(self) -> None:
        self.jobs = {}
        [line] = check_service.problems(self.found, self.machine(), NOW)
        self.assertIn("runner/services.py install keel", line)

    def test_a_broken_spec_is_a_line_of_its_own(self) -> None:
        broken = services.Catalog((), ("~/Projects/keel/helm-services.toml: service keel: program is required",))
        self.assertEqual(check_service.problems(broken, self.machine(), NOW),
                         ["FAIL  ~/Projects/keel/helm-services.toml: service keel: program is required"])


if __name__ == "__main__":
    unittest.main()
