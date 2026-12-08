#!/usr/bin/env python3
"""CI health: is GitHub Actions still doing its job on every one of the owner's repos?

    python3 runner/checks/check_ci.py            the verdict, nothing written
    python3 runner/checks/check_ci.py --status   the same, and status/ci-health.json written

GitHub Actions can stop without anyone hearing: a billing lock on the account fails every
job before it starts, a scheduled workflow is turned off after 60 days without activity,
or a job waits forever for a self-hosted runner that is asleep. This reads the account the
way a person would, and says so in one line per problem.

The repos are found at run time with `gh repo list` for the signed-in account, never by
name, and archived repos and forks are skipped. For each repo with workflows, on its
default branch:

- the latest run of each active workflow failed, timed out, or could not start, and the
  latest run filed under no listed workflow (where GitHub puts a run it could not build)
- a failure whose annotation names billing or a locked account is the account's problem,
  not the repo's, and so is a run that never created a job when the lock is seen anywhere
  or in three repos at once: all of them collapse into one `account:` line
- a scheduled workflow with no success in about twice its cron period, or one GitHub
  turned off for inactivity
- a job queued for over an hour, which means no runner took it
- a self-hosted runner registered to the repo that is offline
- a Dependabot pull request open for over 14 days (one search for the whole account)

Exit 0 when nothing is wrong, 1 when something is (the routine's status says `flagged`,
ADR 0050), 2 when the check could not read part of the account. Each problem line starts
with `FLAG`, each read failure with `ERROR`, and the last line is the verdict.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Protocol
from urllib.parse import quote

ROUTINE = "ci-health"
GH_TIMEOUT_S = 30
WORKERS = 6
QUEUED_TOO_LONG = timedelta(hours=1)
DEPENDABOT_TOO_OLD = timedelta(days=14)
SCHEDULE_SLACK = timedelta(hours=1)  # GitHub starts scheduled runs late under load
FAILED = {"failure": "failed", "timed_out": "timed out", "startup_failure": "could not start"}
BILLING = re.compile(r"billing|spending limit|account is locked|payments? (have|has) failed", re.I)
ANNOTATED_JOBS = 2  # failed jobs per run whose annotations are read for an account problem
MAX_LINE = 400
# The routine runs at load, so at boot it can start before DNS works. gh's own words for a
# connection it could not make are retried for this long before the read counts as failed.
NETWORK_WAIT_S = 120
NETWORK_POLL_S = 10
NO_NETWORK = re.compile(r"check your internet connection|error connecting to", re.I)


# --- Reading GitHub -------------------------------------------------------------------------

class GhError(Exception):
    def __init__(self, what: str, status: int | None, detail: str) -> None:
        super().__init__(f"{what}: {detail}")
        self.status = status


class GitHub(Protocol):
    def login(self) -> str: ...
    def repos(self) -> list[dict]: ...
    def get(self, path: str) -> Any: ...


class Gh:
    """The real account, through the `gh` CLI and its stored sign-in."""

    def _run(self, *args: str) -> str:
        what = " ".join(args[:2])
        try:
            r = subprocess.run(["gh", *args], capture_output=True, text=True, timeout=GH_TIMEOUT_S)
        except subprocess.TimeoutExpired as e:
            raise GhError(what, None, f"no answer in {GH_TIMEOUT_S}s") from e
        except OSError as e:
            raise GhError(what, None, f"gh is not runnable ({e})") from e
        if r.returncode != 0:
            detail = (r.stderr.strip() or r.stdout.strip() or f"exit {r.returncode}").splitlines()[-1]
            m = re.search(r"\(HTTP (\d{3})\)", detail)
            raise GhError(what, int(m.group(1)) if m else None, detail)
        return r.stdout

    def _json(self, *args: str) -> Any:
        out = self._run(*args)
        try:
            return json.loads(out)
        except ValueError as e:
            raise GhError(" ".join(args[:2]), None, "the answer is not JSON") from e

    def login(self) -> str:
        return str(self._json("api", "user")["login"])

    def repos(self) -> list[dict]:
        return self._json("repo", "list", "--limit", "1000", "--json",
                          "nameWithOwner,isArchived,isFork,defaultBranchRef")

    def get(self, path: str) -> Any:
        return self._json("api", "-H", "X-GitHub-Api-Version: 2022-11-28", path)


# --- Cron periods ---------------------------------------------------------------------------

_RANGES = ((0, 59), (0, 23), (1, 31), (1, 12), (0, 6))
_NAMES = ({}, {}, {},
          {m: i + 1 for i, m in enumerate("jan feb mar apr may jun jul aug sep oct nov dec".split())},
          {d: i for i, d in enumerate("sun mon tue wed thu fri sat".split())})


def _field(text: str, index: int) -> set[int] | None:
    lo, hi = _RANGES[index]
    top = 7 if index == 4 else hi  # day of week 7 is Sunday again
    out: set[int] = set()
    for part in text.lower().split(","):
        base, slash, step_text = part.partition("/")
        if slash and (not step_text.isdigit() or int(step_text) == 0):
            return None
        step = int(step_text) if slash else 1
        if base == "*":
            a, b = lo, hi
        else:
            ends = [str(_NAMES[index].get(x, x)) for x in base.split("-", 1)]
            if not all(e.isdigit() for e in ends):
                return None
            a = int(ends[0])
            b = int(ends[1]) if len(ends) == 2 else hi if slash else a
        if not lo <= a <= b <= top:
            return None
        out.update(v % 7 if index == 4 else v for v in range(a, b + 1, step))
    return out


def cron_period(expr: str) -> timedelta | None:
    """The longest wait between two fires of a five-field cron expression, read off a year
    of its fires, or None for one this does not understand. Day of month and day of week
    both restricted means either matches, as cron has it."""
    parts = expr.split()
    if len(parts) != 5:
        return None
    fields = [_field(p, i) for i, p in enumerate(parts)]
    if any(f is None for f in fields):
        return None
    minutes, hours, doms, months, dows = fields  # type: ignore[misc]
    times = sorted(h * 60 + m for h in hours for m in minutes)
    either = not parts[2].startswith("*") and not parts[4].startswith("*")
    start = datetime(2027, 1, 1)
    days = [start + timedelta(days=i) for i in range(400)]
    fire_days = [d for d in days if d.month in months and (
        (d.day in doms or (d.isoweekday() % 7) in dows) if either else (d.day in doms and (d.isoweekday() % 7) in dows))]
    if not times or len(fire_days) < 2:
        return None
    within = max((b - a for a, b in zip(times, times[1:])), default=0)
    across = max((b - a).days * 1440 + times[0] - times[-1] for a, b in zip(fire_days, fire_days[1:]))
    return timedelta(minutes=max(within, across))


def crons_in(workflow_text: str) -> list[str]:
    """Every `cron:` value in a workflow file, without a YAML parser."""
    return [m.group(2).strip() for m in re.finditer(r"""^\s*-?\s*cron:\s*(['"]?)([^'"#\n]+)\1""", workflow_text, re.M)]


def say_period(period: timedelta) -> str:
    minutes = round(period.total_seconds() / 60)
    if minutes < 60:
        return f"every {minutes} minutes"
    if minutes == 60:
        return "hourly"
    if minutes < 1440:
        return f"every {round(minutes / 60)} hours"
    if minutes == 1440:
        return "daily"
    if minutes == 7 * 1440:
        return "weekly"
    if 28 * 1440 <= minutes <= 31 * 1440:
        return "monthly"
    return f"with gaps of up to {round(minutes / 1440)} days"


def say_age(age: timedelta) -> str:
    s = max(0, int(age.total_seconds()))
    for unit, size in (("day", 86400), ("hour", 3600), ("minute", 60)):
        if s >= size:
            n = s // size
            return f"{n} {unit}{'' if n == 1 else 's'}"
    return "moments"


# --- The verdict ----------------------------------------------------------------------------

@dataclass(frozen=True, order=True)
class Problem:
    key: str  # `<repo>:<kind>:<id>`, stable across runs, so the alert's fingerprint moves only when the set does
    line: str

    @property
    def kind(self) -> str:
        return self.key.split(":")[1] if self.key.count(":") >= 2 else ""


# Kinds an account problem explains, dropped from the repos it covers. A job that ran and
# failed is the repo's own problem, lock or no lock.
ACCOUNT_SYMPTOMS = {"unstarted", "stale"}
UNSTARTED_REPOS_FOR_ACCOUNT = 3  # repos with jobless startup failures that make it the account's


@dataclass
class RepoReading:
    name: str
    has_workflows: bool = False
    problems: list[Problem] = field(default_factory=list)
    billing: str | None = None  # the account-lock annotation, when this repo's runs show one
    errors: list[str] = field(default_factory=list)

    @property
    def unstarted(self) -> bool:
        return any(p.kind == "unstarted" for p in self.problems)


def parse_time(text: str | None) -> datetime | None:
    if not text:
        return None
    try:
        return datetime.fromisoformat(text.replace("Z", "+00:00"))
    except ValueError:
        return None


def ran_at(run: dict) -> datetime | None:
    return parse_time(run.get("run_started_at") or run.get("created_at"))


def diagnose(gh: GitHub, full: str, run_id: int) -> tuple[str, str | None]:
    """Why a run failed, as far as the account is concerned: `billing` with GitHub's
    message, `unstarted` when no job was ever created (how a locked account's scheduled and
    Dependabot runs end), or `failed`, an ordinary failure for the repo to fix."""
    jobs = gh.get(f"repos/{full}/actions/runs/{run_id}/jobs?per_page=100").get("jobs") or []
    if not jobs:
        return "unstarted", None
    for job in [j for j in jobs if j.get("conclusion") in FAILED][:ANNOTATED_JOBS]:
        for note in gh.get(f"repos/{full}/check-runs/{job['id']}/annotations") or []:
            message = str(note.get("message") or "")
            if BILLING.search(message):
                return "billing", message.strip()
    return "failed", None


def judge_failure(gh: GitHub, full: str, name: str, run: dict, title: str, key: str,
                  branch: str, now: datetime, out: RepoReading) -> None:
    """One failed latest run, recorded as the account's billing lock or as the repo's line."""
    why, message = diagnose(gh, full, run["id"])
    if why == "billing":
        out.billing = out.billing or message
        return
    when = ran_at(run)
    age = f", {say_age(now - when)} ago" if when else ""
    if why == "unstarted":
        out.problems.append(Problem(f"{name}:unstarted:{key}", f"{name}: {title} could not start on {branch}, "
                                                               f"no job was created{age}"))
    else:
        out.problems.append(Problem(f"{name}:failing:{key}", f"{name}: {title} {FAILED[run['conclusion']]} "
                                                             f"on {branch}{age}"))


def failed(run: dict | None) -> bool:
    return bool(run) and run.get("status") == "completed" and run.get("conclusion") in FAILED


def latest_run(gh: GitHub, full: str, workflow_id: int, branch: str, success: bool = False) -> dict | None:
    query = f"branch={quote(branch, safe='')}&per_page=5&exclude_pull_requests=true"
    if success:
        query += "&status=success"
    runs = gh.get(f"repos/{full}/actions/workflows/{workflow_id}/runs?{query}").get("workflow_runs") or []
    return next((r for r in runs if not str(r.get("event") or "").startswith("pull_request")), None)


def read_workflow(gh: GitHub, full: str, name: str, wf: dict, branch: str, now: datetime, out: RepoReading) -> None:
    wid, title = wf["id"], f'"{wf.get("name") or wf.get("path")}"'
    if wf.get("state") == "disabled_inactivity":
        out.problems.append(Problem(f"{name}:inactive:{wid}",
                                    f"{name}: {title} was turned off by GitHub after 60 days without activity"))
        return
    if wf.get("state") != "active":
        return
    latest = latest_run(gh, full, wid, branch)
    if failed(latest):
        judge_failure(gh, full, name, latest, title, str(wid), branch, now, out)
    path = str(wf.get("path") or "")
    if not path.startswith(".github/workflows/"):
        return
    try:
        doc = gh.get(f"repos/{full}/contents/{quote(path)}?ref={quote(branch, safe='')}")
    except GhError as e:
        if e.status == 404:  # the file left the default branch; GitHub still lists it
            return
        raise
    text = base64.b64decode(doc.get("content") or "").decode("utf-8", errors="replace")
    periods = [p for p in (cron_period(c) for c in crons_in(text)) if p is not None]
    if not periods:
        return
    period = max(periods)
    allowed = 2 * period + SCHEDULE_SLACK
    ok = latest_run(gh, full, wid, branch, success=True)
    last_ok = ran_at(ok) if ok else None
    if last_ok is not None and now - last_ok <= allowed:
        return
    created = parse_time(wf.get("created_at"))
    if last_ok is None and created is not None and now - created <= allowed:
        return
    since = "has never succeeded" if last_ok is None else f"last succeeded {say_age(now - last_ok)} ago"
    out.problems.append(Problem(f"{name}:stale:{wid}", f"{name}: {title} runs {say_period(period)} but {since}"))


def read_orphans(gh: GitHub, full: str, name: str, known: set[int], branch: str, now: datetime,
                 out: RepoReading) -> None:
    """Runs that belong to no listed workflow. A run GitHub could not even build (a locked
    account's scheduled run, a workflow file that does not parse) is filed under a workflow
    id of its own with no name, and the workflow it came from shows nothing."""
    runs = gh.get(f"repos/{full}/actions/runs?branch={quote(branch, safe='')}&per_page=20"
                  "&exclude_pull_requests=true").get("workflow_runs") or []
    seen: set[int] = set()
    for run in runs:
        wid = run.get("workflow_id")
        if wid in known or wid in seen or str(run.get("event") or "").startswith("pull_request"):
            continue
        seen.add(wid)
        if failed(run):
            judge_failure(gh, full, name, run, "a run", f"orphan-{wid}", branch, now, out)


def read_queued(gh: GitHub, full: str, name: str, now: datetime, out: RepoReading) -> None:
    for status in ("queued", "in_progress"):
        runs = gh.get(f"repos/{full}/actions/runs?status={status}&per_page=100").get("workflow_runs") or []
        for run in runs:
            created = parse_time(run.get("created_at"))
            if created is None or now - created <= QUEUED_TOO_LONG:
                continue
            jobs = gh.get(f"repos/{full}/actions/runs/{run['id']}/jobs?per_page=100").get("jobs") or []
            waiting = [j for j in jobs if j.get("status") in ("queued", "waiting")
                       and (parse_time(j.get("created_at")) or created) < now - QUEUED_TOO_LONG]
            if not jobs and status == "queued":
                waiting = [{"name": run.get("name") or "a run", "created_at": run.get("created_at"), "labels": []}]
            for job in waiting:
                since = parse_time(job.get("created_at")) or created
                labels = ", ".join(job.get("labels") or [])
                out.problems.append(Problem(
                    f"{name}:queued:{run['id']}-{job.get('name')}",
                    f'{name}: job "{job.get("name")}" queued {say_age(now - since)} with no runner'
                    + (f" ({labels})" if labels else "")))


def read_runners(gh: GitHub, full: str, name: str, out: RepoReading) -> None:
    try:
        runners = gh.get(f"repos/{full}/actions/runners").get("runners") or []
    except GhError as e:
        if e.status in (403, 404):  # no admin rights on the repo, or no runners to list
            return
        raise
    for runner in runners:
        if runner.get("status") != "online":
            out.problems.append(Problem(f"{name}:runner:{runner.get('name')}",
                                        f'{name}: self-hosted runner "{runner.get("name")}" is offline'))


def read_repo(gh: GitHub, repo: dict, now: datetime) -> RepoReading:
    full = repo["nameWithOwner"]
    name = full.split("/", 1)[-1]
    branch = (repo.get("defaultBranchRef") or {}).get("name") or "main"
    out = RepoReading(name)
    try:
        workflows = gh.get(f"repos/{full}/actions/workflows?per_page=100").get("workflows") or []
    except GhError as e:
        if e.status == 404:
            return out
        out.errors.append(f"{name}: could not list workflows ({e})")
        return out
    if not workflows:
        return out
    out.has_workflows = True
    known = {wf.get("id") for wf in workflows}
    steps = [lambda wf=wf: read_workflow(gh, full, name, wf, branch, now, out) for wf in workflows]
    steps += [lambda: read_orphans(gh, full, name, known, branch, now, out),
              lambda: read_queued(gh, full, name, now, out),
              lambda: read_runners(gh, full, name, out)]
    for step in steps:
        try:
            step()
        except GhError as e:
            out.errors.append(f"{name}: {e}")
        except (KeyError, TypeError, AttributeError, ValueError) as e:
            out.errors.append(f"{name}: an answer had an unexpected shape ({type(e).__name__})")
    return out


def read_dependabot(gh: GitHub, login: str, live: set[str], now: datetime) -> list[Problem]:
    q = quote(f"is:pr is:open author:app/dependabot user:{login}")
    items = gh.get(f"search/issues?q={q}&per_page=100").get("items") or []
    found = []
    for pr in items:
        full = "/".join(str(pr.get("repository_url") or "").rsplit("/", 2)[-2:])
        created = parse_time(pr.get("created_at"))
        if full not in live or created is None or now - created <= DEPENDABOT_TOO_OLD:
            continue
        name = full.split("/", 1)[-1]
        found.append(Problem(f"{name}:dependabot:{pr.get('number')}",
                             f"{name}: Dependabot pull request #{pr.get('number')} open {say_age(now - created)}"))
    return found


def account_problem(readings: list[RepoReading]) -> tuple[Problem | None, set[str]]:
    """One line for a problem with the whole account, and the repos it explains. GitHub's
    billing annotation on any repo is proof, and then every repo whose runs could not start
    is the same lock. Without it, jobless startup failures in several repos at once still
    point at the account rather than at each repo."""
    billing = any(r.billing for r in readings)
    unstarted = {r.name for r in readings if r.unstarted}
    if billing:
        covered = unstarted | {r.name for r in readings if r.billing}
        what = "GitHub Actions starts no jobs, the account is locked for billing"
    elif len(unstarted) >= UNSTARTED_REPOS_FOR_ACCOUNT:
        covered = unstarted
        what = "GitHub Actions starts no jobs in several repos at once, likely an account problem"
    else:
        return None, set()
    n = len(covered)
    names = ", ".join(sorted(covered, key=str.lower))
    return (Problem("account:billing" if billing else "account:unstarted",
                    f"account: {what} ({n} repo{'' if n == 1 else 's'}: {names})"), covered)


@dataclass(frozen=True)
class Verdict:
    repos: int
    with_workflows: int
    problems: tuple[Problem, ...]
    errors: tuple[str, ...]

    @property
    def lines(self) -> list[str]:
        return [p.line[:MAX_LINE] for p in self.problems] + [e[:MAX_LINE] for e in self.errors]

    @property
    def fingerprint(self) -> str:
        keys = "\n".join(sorted(p.key for p in self.problems))
        return hashlib.sha256(keys.encode()).hexdigest()[:12]


def first_contact(gh: GitHub, sleep=time.sleep) -> str:
    """The signed-in login, waiting up to NETWORK_WAIT_S for a network that is not up yet.
    Only a connection gh could not make is retried: a refused sign-in or any HTTP answer
    fails at once, and a network still down after the wait fails like any other read."""
    waited = 0
    while True:
        try:
            return gh.login()
        except GhError as e:
            if e.status is not None or not NO_NETWORK.search(str(e)) or waited >= NETWORK_WAIT_S:
                raise
        sleep(NETWORK_POLL_S)
        waited += NETWORK_POLL_S


def check(gh: GitHub, now: datetime, sleep=time.sleep) -> Verdict:
    """Raises GhError only when the account itself cannot be read."""
    login = first_contact(gh, sleep)
    repos = [r for r in gh.repos() if not r.get("isArchived") and not r.get("isFork")]
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        readings = list(pool.map(lambda r: read_repo(gh, r, now), repos))
    account, covered = account_problem(readings)
    problems = [p for r in readings for p in r.problems
                if not (r.name in covered and p.kind in ACCOUNT_SYMPTOMS)]
    errors = [e for r in readings for e in r.errors]
    try:
        problems += read_dependabot(gh, login, {r["nameWithOwner"] for r in repos}, now)
    except GhError as e:
        errors.append(f"dependabot: {e}")
    return Verdict(len(repos), sum(r.has_workflows for r in readings),
                   tuple(([account] if account else []) + sorted(problems)), tuple(sorted(errors)))


def report(v: Verdict) -> list[str]:
    out = [f"FLAG  {p.line}" for p in v.problems] + [f"ERROR {e}" for e in v.errors]
    if v.errors:
        out.append(f"FAIL  could not read all of the account: {len(v.errors)} error(s), "
                   f"{len(v.problems)} problem(s) found in what could be read")
    elif v.problems:
        out.append(f"FLAGGED  {len(v.problems)} problem(s) across {v.with_workflows} repos with workflows")
    else:
        out.append(f"PASS  {v.repos} repos, {v.with_workflows} with workflows, nothing wrong")
    return out


def write_status(result: str, failures: int, problems: list[str], fingerprint: str | None) -> None:
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    import status
    status.write(ROUTINE, result, failures, {"problems": problems, "fingerprint": fingerprint})


def main(argv: list[str] | None = None, gh: GitHub | None = None, now: datetime | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--status", action="store_true", help=f"write status/{ROUTINE}.json")
    args = ap.parse_args(argv)
    try:
        v = check(gh or Gh(), now or datetime.now(timezone.utc))
    except Exception as e:  # noqa: BLE001  an uncaught error would exit 1, which means flagged
        line = f"could not read the account: {e if isinstance(e, GhError) else type(e).__name__}"
        print(f"FAIL  {line}")
        if args.status:
            write_status("fail", 1, [line[:MAX_LINE]], None)
        return 2
    print("\n".join(report(v)))
    rc = 2 if v.errors else 1 if v.problems else 0
    if args.status:
        result = {0: "pass", 1: "flagged", 2: "fail"}[rc]
        write_status(result, len(v.errors) if v.errors else len(v.problems), v.lines, v.fingerprint)
    return rc


if __name__ == "__main__":
    sys.exit(main())
