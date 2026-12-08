#!/usr/bin/env python3
"""Doctor: run the skills repo's environment doctor with nobody at the keyboard.

    python3 runner/checks/check_doctor.py              the verdict, nothing written
    python3 runner/checks/check_doctor.py --status     the same, and the report, the memory
                                                       of failing probes and status/doctor.json
                                                       written

The doctor (`$HELM_SKILLS_ROOT/scripts/doctor/doctor.sh`, default `~/Projects/skills`) is a
set of probes over the machine's setup, each ending in one verdict. Its output is plain text:
a `== <section>` line per section, one `PASS|FAIL|MANUAL  <probe>  <reason>` line per probe,
and `== N pass, N fail, N manual`. It exits 1 when any probe fails. It runs with `--batch`,
which promises it never prompts and ends with `doctor: N pass, N fail, N manual, N cleaned
(<time>)`; it is also given stdin from /dev/null and a new session, so even a probe that
forgets has no terminal to ask anything of. `CLEAN` lines from its cleanup pass are kept in
the report and counted.

A probe is named `<section>/<probe>`, since two sections may hold probes of the same name.

With `--status`:

- `Inbox/runs/doctor/<day>.md` in the vault is written on any run with a FAIL or MANUAL
  line, and deleted on a fully clean one. The routine script commits that folder.
- `~/.helm/doctor/last.json` keeps this run's failing probes and fingerprint.
- `status/doctor.json` says `flagged` when any probe fails (ADR 0050), with one problem line
  per failing probe and a `fingerprint` that changes only when a probe fails that was not
  failing on the previous run. A run whose failures are all old carries the previous
  fingerprint forward, so a failure that persists alerts once, not every week. The alert
  prefers that `fingerprint` to the `report` path, which changes every week.

Exit 0 when every probe passes (MANUAL lines included), 1 when one fails, 2 when the doctor
could not be run or its output not read, which is this routine's own failure.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

ROUTINE = "doctor"
TIMEOUT_S = 900  # 30 second watchdog per probe, about 80 probes, but most take a moment
MAX_LINE = 400
PROBE = re.compile(r"^(PASS|FAIL|MANUAL)\s+(\S+)\s*(.*)$")
SUMMARY = re.compile(r"^== (\d+) pass, (\d+) fail, (\d+) manual\s*$")
SECTION = re.compile(r"^== (.+?)\s*$")


def skills_root() -> Path:
    return Path(os.environ.get("HELM_SKILLS_ROOT") or Path.home() / "Projects" / "skills").expanduser()


def vault_root() -> Path:
    return Path(os.environ.get("HELM_VAULT_ROOT") or Path.home() / "Vault").expanduser()


def state_root() -> Path:
    return Path(os.environ.get("HELM_STATE") or Path.home() / ".helm").expanduser()


def tilde(path: Path) -> str:
    try:
        return f"~/{path.relative_to(Path.home())}"
    except ValueError:
        return str(path)


class DoctorError(Exception):
    """The doctor could not be run, or what it printed could not be read."""


@dataclass(frozen=True)
class Probe:
    verdict: str  # PASS, FAIL or MANUAL
    name: str  # <section>/<probe>
    reason: str

    @property
    def line(self) -> str:
        return f"{self.name}: {self.reason}"[:MAX_LINE] if self.reason else self.name[:MAX_LINE]


BATCH = re.compile(r"^doctor: (\d+) pass, (\d+) fail, (\d+) manual, (\d+) cleaned\b")


def parse(text: str) -> list[Probe]:
    """Every probe line, named by its section. Raises DoctorError when the summary line is
    missing or disagrees with the lines, since then the output was cut short or changed shape,
    and when there are no probes at all (a doctor too old for `--batch` reads it as a section
    filter that matches nothing)."""
    section = ""
    probes: list[Probe] = []
    summary = None
    for raw in text.splitlines():
        line = raw.rstrip()
        if m := BATCH.match(line):
            summary = tuple(int(g) for g in m.groups()[:3])
            continue
        if m := SUMMARY.match(line):
            summary = tuple(int(g) for g in m.groups())
            continue
        if m := SECTION.match(line):
            section = m.group(1)
            continue
        if m := PROBE.match(line):
            verdict, name, reason = m.groups()
            probes.append(Probe(verdict, f"{section}/{name}" if section else name, reason.strip()))
    if summary is None:
        raise DoctorError("the doctor printed no summary line (`== N pass, N fail, N manual`)")
    if not probes:
        raise DoctorError("the doctor ran no probes; is the skills checkout older than doctor.sh --batch?")
    counted = tuple(sum(p.verdict == v for p in probes) for v in ("PASS", "FAIL", "MANUAL"))
    if counted != summary:
        raise DoctorError(f"the doctor's summary says {summary[0]} pass, {summary[1]} fail, {summary[2]} manual, "
                          f"but its lines say {counted[0]}, {counted[1]}, {counted[2]}")
    return probes


def run_doctor(script: Path) -> tuple[str, int]:
    """The doctor's combined output and exit code. No stdin and no controlling terminal, so a
    probe that would prompt reads end of file instead of waiting."""
    if not script.is_file():
        raise DoctorError(f"the doctor is missing: {tilde(script)} (set HELM_SKILLS_ROOT to the skills repo)")
    try:
        r = subprocess.run(["bash", str(script), "--batch"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, text=True, timeout=TIMEOUT_S, start_new_session=True)
    except subprocess.TimeoutExpired as e:
        raise DoctorError(f"the doctor did not finish in {TIMEOUT_S}s") from e
    except OSError as e:
        raise DoctorError(f"the doctor is not runnable ({e})") from e
    return r.stdout, r.returncode


def fingerprint(failing: set[str], previous: dict) -> str | None:
    """The previous fingerprint while nothing new fails, a new one as soon as something does."""
    if not failing:
        return None
    before = set(previous.get("failing") or [])
    carried = previous.get("fingerprint")
    if failing <= before and isinstance(carried, str) and carried:
        return carried
    return hashlib.sha256("\n".join(sorted(failing)).encode()).hexdigest()[:12]


def read_last(path: Path) -> dict:
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(data, indent=1) + "\n")
    tmp.replace(path)


def report_text(day: str, probes: list[Probe], new: set[str], output: str) -> str:
    fails = [p for p in probes if p.verdict == "FAIL"]
    manual = [p for p in probes if p.verdict == "MANUAL"]
    passed = sum(p.verdict == "PASS" for p in probes)
    out = ["---", "type: reference", f"title: Doctor {day}", f"updated: {day}",
           "tags: [helm, doctor, routine]", "---", f"# Doctor: {day}", "",
           f"{passed} pass, {len(fails)} fail, {len(manual)} manual. "
           f"{len(new)} of the failures are new since the last run." if fails else
           f"{passed} pass, {len(manual)} manual, nothing failing.", ""]
    if fails:
        out += ["## Failing", ""]
        out += [f"- {'**new** ' if p.name in new else ''}`{p.name}`: {p.reason}" for p in fails]
        out.append("")
    if manual:
        out += ["## Only you can do these", ""]
        out += [f"- `{p.name}`: {p.reason}" for p in manual]
        out.append("")
    out += ["## The doctor's output", "", "```", output.rstrip("\n"), "```", ""]
    return "\n".join(out)


def write_status(result: str, failures: int, extra: dict, state: Path) -> None:
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    import status
    status.write(ROUTINE, result, failures, extra, state=state)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--status", action="store_true", help="write the report, last.json and status/doctor.json")
    ap.add_argument("--doctor", type=Path, help="the doctor script (default: the skills repo's)")
    ap.add_argument("--day", help="the report's day, YYYY-MM-DD (default: today, local time)")
    args = ap.parse_args(argv)

    script = args.doctor or skills_root() / "scripts" / "doctor" / "doctor.sh"
    state = state_root()
    day = args.day or datetime.now().astimezone().strftime("%Y-%m-%d")
    report_dir = vault_root() / "Inbox" / "runs" / "doctor"
    report = report_dir / f"{day}.md"
    last_path = state / "doctor" / "last.json"

    try:
        output, code = run_doctor(script)
        probes = parse(output)
        if code != 0 and not any(p.verdict == "FAIL" for p in probes):
            raise DoctorError(f"the doctor exited {code} with no failing probe")
    except DoctorError as e:
        print(f"FAIL  {e}")
        if args.status:
            write_status("fail", 1, {"problems": [str(e)[:MAX_LINE]], "fingerprint": None,
                                     "report": None}, state)
        return 2

    fails = [p for p in probes if p.verdict == "FAIL"]
    manual = [p for p in probes if p.verdict == "MANUAL"]
    failing = {p.name for p in fails}
    previous = read_last(last_path)
    new = failing - set(previous.get("failing") or [])
    mark = fingerprint(failing, previous)

    for p in fails:
        print(f"FAIL  {'(new) ' if p.name in new else ''}{p.line}")
    for p in manual:
        print(f"MANUAL  {p.line}")
    if fails:
        verdict = f"FLAGGED  {len(fails)} failing, {len(new)} new, {len(manual)} manual, of {len(probes)} probes"
    else:
        verdict = f"PASS  {len(probes)} probes, {len(manual)} manual, nothing failing"

    if args.status:
        if fails or manual:
            report_dir.mkdir(parents=True, exist_ok=True)
            report.write_text(report_text(day, probes, new, output))
            verdict += f", report written to {tilde(report)}"
        else:
            report.unlink(missing_ok=True)
        write_json(last_path, {"failing": sorted(failing), "fingerprint": mark,
                               "last_run": datetime.now().astimezone().isoformat(timespec="seconds")})
        write_status("flagged" if fails else "pass", len(fails),
                     {"problems": [p.line for p in fails], "fingerprint": mark, "manual": len(manual),
                      "report": f"Inbox/runs/doctor/{day}.md" if fails or manual else None}, state)
    print(verdict)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
