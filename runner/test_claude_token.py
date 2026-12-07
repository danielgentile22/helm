"""Every routine loads the year-long Claude sign-in from `.env`, and only that value.

    python3 -m unittest discover -s runner -p 'test_claude_token.py'
"""
from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
LOADER = HERE / "claude-token.sh"
FAKE = "sk-ant-oat01-" + "x" * 20  # not a real token


def loaded(dotenv: str | None, inherited: str | None = None) -> tuple[str, str]:
    """What CLAUDE_CODE_OAUTH_TOKEN and HELM_TZ read after sourcing the loader."""
    with tempfile.TemporaryDirectory() as d:
        if dotenv is not None:
            (Path(d) / ".env").write_text(dotenv)
        env = {"PATH": os.environ["PATH"], "ENGINE": d}
        if inherited is not None:
            env["CLAUDE_CODE_OAUTH_TOKEN"] = inherited
        out = subprocess.run(["/bin/bash", "-uc", f'. "{LOADER}"; echo "${{CLAUDE_CODE_OAUTH_TOKEN:-}}|${{HELM_TZ:-}}"'],
                             env=env, capture_output=True, text=True, check=True).stdout.strip()
        token, tz = out.split("|")
        return token, tz


class LoaderTest(unittest.TestCase):
    def test_the_token_is_exported_and_nothing_else_in_env_is(self) -> None:
        self.assertEqual(loaded(f"HELM_TZ=Europe/Lisbon\nCLAUDE_CODE_OAUTH_TOKEN={FAKE}\n"), (FAKE, ""))

    def test_quotes_and_spaces_around_it_are_dropped(self) -> None:
        self.assertEqual(loaded(f'  CLAUDE_CODE_OAUTH_TOKEN = "{FAKE}"\n')[0], FAKE)

    def test_no_env_no_token_or_an_empty_one_changes_nothing(self) -> None:
        for dotenv in (None, "", "CLAUDE_CODE_OAUTH_TOKEN=\n", f"# CLAUDE_CODE_OAUTH_TOKEN={FAKE}\n"):
            with self.subTest(dotenv=dotenv):
                self.assertEqual(loaded(dotenv)[0], "")

    def test_a_token_already_in_the_environment_wins(self) -> None:
        self.assertEqual(loaded(f"CLAUDE_CODE_OAUTH_TOKEN={FAKE}\n", inherited="from-launchd")[0], "from-launchd")

    def test_it_prints_nothing(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / ".env").write_text(f"CLAUDE_CODE_OAUTH_TOKEN={FAKE}\n")
            run = subprocess.run(["/bin/bash", "-uc", f'. "{LOADER}"'], env={"PATH": os.environ["PATH"], "ENGINE": d},
                                 capture_output=True, text=True, check=True)
            self.assertEqual((run.stdout, run.stderr), ("", ""))


class EveryRoutineTest(unittest.TestCase):
    def test_every_routine_script_sources_it_right_after_setting_engine(self) -> None:
        """Any routine's alerts can start a fix session, which runs claude, so none may skip it."""
        for script in sorted((HERE / "routines").glob("*.sh")):
            with self.subTest(script=script.name):
                lines = script.read_text().splitlines()
                at = next(i for i, l in enumerate(lines) if l.startswith("ENGINE="))
                self.assertEqual(lines[at + 2], '. "$ENGINE/runner/claude-token.sh"')


if __name__ == "__main__":
    unittest.main()
