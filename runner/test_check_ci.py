"""CI health: the check read against a fictional account in fixtures/ci/account.json, then the
routine script run for real against a stub `gh`.

The fixture is one GitHub account, `jordan`, at a fixed moment. Each test copies it and
changes only what its case needs, so the paths check_ci.py asks for are the ones in the file
and a path it should not ask for answers 404, which shows up as an error."""
from __future__ import annotations

import copy
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from datetime import datetime, timedelta
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "checks"))

import check_ci  # noqa: E402
from check_ci import GhError, cron_period, crons_in, say_period  # noqa: E402

FIXTURE = json.loads((HERE / "fixtures" / "ci" / "account.json").read_text())
NOW = datetime.fromisoformat(FIXTURE["now"].replace("Z", "+00:00"))
BILLING = "The job was not started because your account is locked due to a billing issue."


class Fake:
    def __init__(self, doc: dict) -> None:
        self.doc = doc
        self.asked: list[str] = []

    def login(self) -> str:
        if self.doc.get("login") is None:
            raise GhError("api user", 401, "gh: Bad credentials (HTTP 401)")
        return self.doc["login"]

    def repos(self) -> list[dict]:
        return self.doc["repos"]

    def get(self, path: str):
        self.asked.append(path)
        answer = self.doc["api"].get(path, {"_status": 404})
        if isinstance(answer, dict) and "_status" in answer:
            raise GhError("api", answer["_status"], f"gh: error (HTTP {answer['_status']})")
        return copy.deepcopy(answer)


def account() -> dict:
    return copy.deepcopy(FIXTURE)


def orphan(doc: dict, repo: str, branch: str, run_id: int, jobs: list | None = None) -> None:
    """A run GitHub could not build, filed under a workflow id no listed workflow has."""
    run = {"id": run_id, "workflow_id": 99000 + run_id, "status": "completed", "conclusion": "startup_failure",
           "event": "schedule", "created_at": "2026-11-10T06:00:00Z", "run_started_at": "2026-11-10T06:00:00Z"}
    key = f"repos/jordan/{repo}/actions/runs?branch={branch}&per_page=20&exclude_pull_requests=true"
    doc["api"][key]["workflow_runs"].insert(0, run)
    doc["api"][f"repos/jordan/{repo}/actions/runs/{run_id}/jobs?per_page=100"] = {"total_count": 0, "jobs": jobs or []}


class CronTest(unittest.TestCase):
    def test_periods_are_the_longest_wait_between_fires(self) -> None:
        cases = {
            "0 6 * * *": (timedelta(days=1), "daily"),
            "*/15 * * * *": (timedelta(minutes=15), "every 15 minutes"),
            "0 */6 * * *": (timedelta(hours=6), "every 6 hours"),
            "30 3 * * 1": (timedelta(days=7), "weekly"),
            "0 7 * * SUN": (timedelta(days=7), "weekly"),
            "0 0 * * 7": (timedelta(days=7), "weekly"),
            "0 0 1 * *": (timedelta(days=31), "monthly"),
            "0 9 * * 1-5": (timedelta(days=3), "with gaps of up to 3 days"),
            "0 0,12 * * *": (timedelta(hours=12), "every 12 hours"),
            "0 * * * *": (timedelta(hours=1), "hourly"),
        }
        for expr, (period, said) in cases.items():
            with self.subTest(expr):
                self.assertEqual(cron_period(expr), period)
                self.assertEqual(say_period(cron_period(expr)), said)

    def test_an_expression_it_does_not_understand_has_no_period(self) -> None:
        for expr in ("", "@daily", "0 6 * *", "61 * * * *", "0 6 * * fri-mon", "*/0 * * * *", "0 6 31 2 *"):
            with self.subTest(expr):
                self.assertIsNone(cron_period(expr))

    def test_crons_are_read_out_of_a_workflow_file_with_or_without_quotes(self) -> None:
        text = "on:\n  schedule:\n    - cron: '0 3 * * *'  # nightly\n    - cron: \"*/30 * * * *\"\n    - cron: 15 4 * * 1\n"
        self.assertEqual(crons_in(text), ["0 3 * * *", "*/30 * * * *", "15 4 * * 1"])
        self.assertEqual(crons_in("on: push\n"), [])


class CheckTest(unittest.TestCase):
    def verdict(self, doc: dict, now: datetime = NOW) -> check_ci.Verdict:
        return check_ci.check(Fake(doc), now)

    def test_every_kind_of_problem_is_one_line_and_healthy_repos_say_nothing(self) -> None:
        v = self.verdict(account())
        self.assertEqual(v.errors, ())
        self.assertEqual((v.repos, v.with_workflows), (4, 3))
        self.assertEqual(v.lines, [
            'compiler: "CI" failed on main, 3 hours ago',
            'compiler: "Old sweep" was turned off by GitHub after 60 days without activity',
            'compiler: "Nightly" runs daily but last succeeded 4 days ago',
            "keel: Dependabot pull request #7 open 21 days",
            'keel: job "build-ios" queued 3 hours with no runner (self-hosted, macOS, xcode)',
            'keel: self-hosted runner "studio" is offline',
        ])

    def test_archived_repos_and_forks_are_never_read(self) -> None:
        fake = Fake(account())
        check_ci.check(fake, NOW)
        self.assertFalse([p for p in fake.asked if "lisbon-trip" in p or "forked-tool" in p])

    def test_a_billing_lock_collapses_into_one_account_line_over_the_repos_it_explains(self) -> None:
        doc = account()
        doc["api"]["repos/jordan/compiler/check-runs/1001/annotations"] = [{"message": BILLING}]
        orphan(doc, "priya-site", "main", 305)
        # The lock also stopped priya-site's deploy, which is the lock's symptom, not news.
        deploy = "repos/jordan/priya-site/actions/workflows/31/runs?branch=main&per_page=5&exclude_pull_requests=true"
        for key in (deploy, deploy + "&status=success"):
            doc["api"][key]["workflow_runs"][0]["run_started_at"] = "2026-11-07T11:40:00Z"
        v = self.verdict(doc)
        self.assertEqual(v.errors, ())
        self.assertEqual(v.lines[0], "account: GitHub Actions starts no jobs, the account is locked for billing "
                                     "(2 repos: compiler, priya-site)")
        self.assertEqual(sum(line.startswith("account:") for line in v.lines), 1)
        self.assertFalse([line for line in v.lines if line.startswith("priya-site")])
        self.assertNotIn('compiler: "CI" failed on main, 3 hours ago', v.lines)
        self.assertNotIn('compiler: "Nightly" runs daily but last succeeded 4 days ago', v.lines)
        # What the lock does not explain stays: a workflow GitHub turned off, and keel's lines.
        self.assertIn('compiler: "Old sweep" was turned off by GitHub after 60 days without activity', v.lines)
        self.assertIn('keel: self-hosted runner "studio" is offline', v.lines)

    def test_a_job_that_ran_and_failed_stays_the_repos_own_problem_under_a_lock(self) -> None:
        doc = account()
        orphan(doc, "compiler", "main", 105)
        orphan(doc, "keel", "trunk", 205)
        orphan(doc, "priya-site", "main", 305)
        v = self.verdict(doc)
        self.assertEqual(v.lines[0], "account: GitHub Actions starts no jobs in several repos at once, likely an "
                                     "account problem (3 repos: compiler, keel, priya-site)")
        self.assertIn('compiler: "CI" failed on main, 3 hours ago', v.lines)
        self.assertNotIn('compiler: "Nightly" runs daily but last succeeded 4 days ago', v.lines)

    def test_one_repo_whose_runs_cannot_start_is_that_repos_problem(self) -> None:
        doc = account()
        orphan(doc, "priya-site", "main", 305)
        v = self.verdict(doc)
        self.assertFalse([line for line in v.lines if line.startswith("account:")])
        self.assertIn("priya-site: a run could not start on main, no job was created, 6 hours ago", v.lines)

    def test_a_startup_failure_of_a_listed_workflow_is_judged_by_its_jobs(self) -> None:
        doc = account()
        deps = "repos/jordan/compiler/actions/workflows/14/runs?branch=main&per_page=5&exclude_pull_requests=true"
        doc["api"][deps]["workflow_runs"][0].update(conclusion="startup_failure", id=106)
        doc["api"]["repos/jordan/compiler/actions/runs/106/jobs?per_page=100"] = {"jobs": []}
        v = self.verdict(doc)
        self.assertIn('compiler: "Dependabot Updates" could not start on main, no job was created, 1 day ago', v.lines)

    def test_a_new_scheduled_workflow_is_not_stale_before_it_has_had_the_chance(self) -> None:
        doc = account()
        wf = doc["api"]["repos/jordan/compiler/actions/workflows?per_page=100"]["workflows"][1]
        wf["created_at"] = "2026-11-09T12:00:00Z"
        nightly = "repos/jordan/compiler/actions/workflows/12/runs?branch=main&per_page=5&exclude_pull_requests=true"
        doc["api"][nightly + "&status=success"] = {"workflow_runs": []}
        self.assertFalse([line for line in self.verdict(doc).lines if "Nightly" in line])
        wf["created_at"] = "2026-11-01T12:00:00Z"
        self.assertIn('compiler: "Nightly" runs daily but has never succeeded', self.verdict(doc).lines)

    def test_a_run_still_going_is_not_judged_and_a_young_queue_is_not_stuck(self) -> None:
        v = self.verdict(account(), NOW - timedelta(hours=2, minutes=30))
        self.assertFalse([line for line in v.lines if "queued" in line])

    def test_the_fingerprint_follows_the_set_of_problems_not_their_ages(self) -> None:
        doc = account()
        # A day on, the half-hourly deploy and keel's fresh queue would be news of their own.
        doc["repos"] = [r for r in doc["repos"] if r["nameWithOwner"] != "jordan/priya-site"]
        doc["api"]["repos/jordan/keel/actions/runs?status=queued&per_page=100"] = {"workflow_runs": []}
        first = self.verdict(doc)
        later = self.verdict(doc, NOW + timedelta(days=1))
        self.assertNotEqual(first.lines, later.lines)
        self.assertEqual(first.fingerprint, later.fingerprint)
        doc["api"]["repos/jordan/keel/actions/runners"]["runners"][0]["status"] = "online"
        self.assertNotEqual(self.verdict(doc).fingerprint, first.fingerprint)

    def test_a_part_that_cannot_be_read_is_an_error_and_the_rest_still_counts(self) -> None:
        doc = account()
        doc["api"]["repos/jordan/keel/actions/runners"] = {"_status": 502}
        del doc["api"]["search/issues?q=is%3Apr%20is%3Aopen%20author%3Aapp/dependabot%20user%3Ajordan&per_page=100"]
        v = self.verdict(doc)
        self.assertEqual(len(v.errors), 2)
        self.assertTrue(v.errors[0].startswith("dependabot:"))
        self.assertTrue(v.errors[1].startswith("keel:"))
        self.assertIn('compiler: "CI" failed on main, 3 hours ago', v.lines)


class MainTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.state = Path(tmp.name)
        patcher = mock.patch.dict(os.environ, {"HELM_STATE": str(self.state)})
        patcher.start()
        self.addCleanup(patcher.stop)
        sys.path.insert(0, str(HERE))
        import status
        self.addCleanup(setattr, status, "STATE", status.STATE)
        status.STATE = self.state

    def run_main(self, doc: dict) -> tuple[int, str, dict]:
        out = io.StringIO()
        with redirect_stdout(out):
            rc = check_ci.main(["--status"], Fake(doc), NOW)
        return rc, out.getvalue(), json.loads((self.state / "status" / "ci-health.json").read_text())

    def test_problems_flag_and_land_in_the_status_one_line_each(self) -> None:
        rc, out, status = self.run_main(account())
        self.assertEqual(rc, 1)
        self.assertEqual((status["result"], status["failures"]), ("flagged", 6))
        self.assertEqual(status["problems"][0], 'compiler: "CI" failed on main, 3 hours ago')
        self.assertEqual(len(status["fingerprint"]), 12)
        self.assertTrue(out.strip().splitlines()[-1].startswith("FLAGGED  6 problem(s)"))

    def test_a_clean_account_passes(self) -> None:
        doc = account()
        doc["repos"] = [r for r in doc["repos"] if r["nameWithOwner"] in ("jordan/priya-site", "jordan/notes")]
        doc["api"]["search/issues?q=is%3Apr%20is%3Aopen%20author%3Aapp/dependabot%20user%3Ajordan&per_page=100"] = {"items": []}
        rc, out, status = self.run_main(doc)
        self.assertEqual((rc, status["result"], status["problems"]), (0, "pass", []))
        self.assertEqual(out.strip(), "PASS  2 repos, 1 with workflows, nothing wrong")

    def test_an_account_it_cannot_read_fails(self) -> None:
        doc = account()
        doc["login"] = None
        rc, out, status = self.run_main(doc)
        self.assertEqual((rc, status["result"], status["failures"]), (2, "fail", 1))
        self.assertIn("HTTP 401", status["problems"][0])
        self.assertTrue(out.startswith("FAIL  could not read the account"))


class FirstContactTest(unittest.TestCase):
    """At boot the routine can start before DNS works: gh's connection error waits, nothing else does."""

    OFFLINE = GhError("api user", None, "check your internet connection or https://githubstatus.com")

    def login_failing(self, *errors: GhError) -> mock.Mock:
        gh = mock.Mock()
        gh.login.side_effect = [*errors, "jordan"]
        return gh

    def test_a_network_that_comes_up_during_the_wait_is_read(self) -> None:
        slept: list[int] = []
        gh = self.login_failing(self.OFFLINE, self.OFFLINE)
        self.assertEqual(check_ci.first_contact(gh, slept.append), "jordan")
        self.assertEqual(slept, [check_ci.NETWORK_POLL_S] * 2)

    def test_a_network_still_down_after_the_wait_fails(self) -> None:
        slept: list[int] = []
        gh = mock.Mock()
        gh.login.side_effect = self.OFFLINE
        with self.assertRaises(GhError):
            check_ci.first_contact(gh, slept.append)
        self.assertEqual(sum(slept), check_ci.NETWORK_WAIT_S)

    def test_a_refused_sign_in_fails_without_waiting(self) -> None:
        slept: list[int] = []
        gh = self.login_failing(GhError("api user", 401, "gh: Bad credentials (HTTP 401)"))
        with self.assertRaises(GhError):
            check_ci.first_contact(gh, slept.append)
        self.assertEqual(slept, [])


GH_STUB = """#!/bin/bash
[ -f "$STUB_GH_FAILS" ] && { echo "gh: Bad credentials (HTTP 401)" >&2; exit 1; }
case "$1 $2" in
	"api user") echo '{"login": "jordan"}' ;;
	"repo list") echo '[]' ;;
	*) echo '{"items": []}' ;;
esac
"""


class RoutineTest(unittest.TestCase):
    """The routine script against a stub gh, in a throwaway engine whose alerts are a stub."""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.engine, self.bin, self.state, self.home = (root / n for n in ("engine", "bin", "state", "home"))
        for p in (self.bin, self.home):
            p.mkdir()
        for rel in ("runner/routines/ci-health.sh", "runner/checks/check_ci.py", "runner/status.py",
                    "runner/claude-token.sh"):
            (self.engine / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(HERE.parent / rel, self.engine / rel)
        (self.engine / "runner" / "alerts.py").write_text("open(__file__ + '.ran', 'w').write('yes')\n")
        (self.bin / "gh").write_text(GH_STUB)
        (self.bin / "gh").chmod(0o755)
        self.fails = root / "gh-fails"
        self.slept = self.stub_boot(86400)  # never the real uptime, or a fresh boot would sleep

    def run_routine(self) -> tuple[int, dict]:
        env = {"HOME": str(self.home), "PATH": f"{self.bin}:{os.environ['PATH']}", "HELM_STATE": str(self.state),
               "STUB_GH_FAILS": str(self.fails)}
        r = subprocess.run(["bash", str(self.engine / "runner/routines/ci-health.sh")], env=env,
                           capture_output=True, text=True, timeout=60)
        self.assertTrue((self.engine / "runner" / "alerts.py.ran").is_file(), r.stderr)
        return r.returncode, json.loads((self.state / "status" / "ci-health.json").read_text())

    def test_a_clean_account_passes_and_alerts_run_after_the_status(self) -> None:
        rc, status = self.run_routine()
        self.assertEqual((rc, status["result"], status["problems"]), (0, "pass", []))

    def test_gh_refusing_fails_the_routine(self) -> None:
        self.fails.touch()
        rc, status = self.run_routine()
        self.assertEqual((rc, status["result"]), (1, "fail"))
        self.assertIn("HTTP 401", status["problems"][0])

    def stub_boot(self, seconds_ago: int) -> Path:
        """A sysctl that says the machine booted that long ago, and a sleep that only records."""
        slept = self.bin.parent / "slept"
        (self.bin / "sysctl").write_text(
            f'#!/bin/bash\necho "{{ sec = $(( $(date +%s) - {seconds_ago} )), usec = 0 }} Mon Dec  7 19:56:08 2026"\n')
        (self.bin / "sleep").write_text(f'#!/bin/bash\necho "$1" >> "{slept}"\n')
        for name in ("sysctl", "sleep"):
            (self.bin / name).chmod(0o755)
        return slept

    def test_a_run_just_after_boot_waits_for_the_machine_to_settle(self) -> None:
        self.stub_boot(60)
        rc, status = self.run_routine()
        self.assertEqual((rc, status["result"]), (0, "pass"))
        self.assertAlmostEqual(int(self.slept.read_text()), 240, delta=5)

    def test_a_run_long_after_boot_does_not_wait(self) -> None:
        self.stub_boot(3600)
        self.assertEqual(self.run_routine()[0], 0)
        self.assertFalse(self.slept.exists())


if __name__ == "__main__":
    unittest.main()
