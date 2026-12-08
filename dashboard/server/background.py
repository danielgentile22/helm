"""The Background tab's records, assembled per request so the tab never disagrees with the
machine (docs/data-shapes.md, Routine record).

A routine is a row in models.json's `routines`; a service is any other `com.helm.*` job,
declared in a service spec (the registry's `services`, filled by runner/services.py) or
found loaded in launchd. Every input is handed in:
the registry, launchd's answer from `machine.launchctl_list`, the state folder and `now`,
so the tests build each one and the machine is never asked.
"""
from __future__ import annotations

from datetime import datetime, timezone
from pathlib import Path
from typing import Literal

import common
from launchd import PREFIX
from machine import LaunchdJob
from schedule import next_fire, parse_schedule

Result = Literal["pass", "fail", "paused", "unknown"]
# What the routines write when they did their job. Backup says `ok`, `fresh` when the last
# one is recent enough to skip, or `away` when the drive is unplugged but the last copy is
# under 14 days old. Anything else it writes ("volume absent", "failed: x") means the
# snapshot is stale or broken, which is the alert ADR 0039 names. `flagged` (ADR 0050) is a
# clean run that found something, and reads as a failure here on purpose.
PASSING = {"pass", "ok", "fresh", "away"}
LOG_LINES = 40
PROBLEM_LINES = 30
PROBLEM_CHARS = 400
LOG_READ_BYTES = 64 * 1024


def result_of(raw: str | None, paused: bool) -> Result:
    if paused:
        return "paused"
    if not raw:
        return "unknown"
    return "pass" if raw.strip().lower() in PASSING else "fail"


def stamp(value: object) -> str | None:
    """A status file's time as ISO: backup writes epoch seconds, the rest write ISO. Zero
    and anything unreadable are no time at all."""
    if isinstance(value, bool):
        return None
    if isinstance(value, int | float):
        return common.iso(datetime.fromtimestamp(value, timezone.utc)) if value > 0 else None
    if isinstance(value, str) and value:
        try:
            return common.iso(datetime.fromisoformat(value))
        except ValueError:
            return None
    return None


def log_tail(state: Path, label: str) -> tuple[list[str], str | None]:
    """The last lines of whichever of the job's two logs was written last, and when."""
    logs = [p for p in (state / "logs" / f"{label}.err", state / "logs" / f"{label}.out") if p.is_file()]
    if not logs:
        return [], None
    newest = max(logs, key=lambda p: p.stat().st_mtime)
    with newest.open("rb") as fh:
        size = fh.seek(0, 2)
        fh.seek(max(0, size - LOG_READ_BYTES))
        text = fh.read().decode("utf-8", errors="replace")
    lines = text.splitlines()
    if size > LOG_READ_BYTES:
        lines = lines[1:]
    return lines[-LOG_LINES:], common.iso(datetime.fromtimestamp(newest.stat().st_mtime, timezone.utc))


def problems_of(status: dict) -> list[str]:
    """The one-line reasons a routine wrote with its result (CI health writes one per
    problem), trimmed so a runaway list cannot flood the card. Anything else is none."""
    raw = status.get("problems")
    if not isinstance(raw, list):
        return []
    lines = [str(p).strip().splitlines()[0][:PROBLEM_CHARS] for p in raw if isinstance(p, str) and p.strip()]
    return lines[:PROBLEM_LINES]


def launchd_fields(label: str, jobs: dict[str, LaunchdJob]) -> dict:
    job = jobs.get(label)
    return {"label": label, "loaded": job is not None, "running": job is not None and job.pid is not None,
            "pid": job.pid if job else None, "last_exit": job.last_exit if job else None}


def described(spec: dict, command: list[str]) -> dict:
    """What models.json says the job is for and touches, and what launchd runs, repo-relative."""
    return {"project": spec.get("project"), "does": spec.get("does"), "writes": spec.get("writes"),
            "command": " ".join(command) or None}


def routine(name: str, spec: dict, jobs: dict[str, LaunchdJob], state: Path, now: datetime) -> dict:
    label = PREFIX + name
    paused = (state / "disabled" / f"{label}.plist").is_file()
    status = common.read_json(state / "status" / f"{name}.json") or {}
    raw = status.get("result")
    raw = raw if isinstance(raw, str) else None
    result = result_of(raw, paused)
    last_run = stamp(status.get("last_run") or status.get("ran"))
    failures = status.get("failures")
    schedule = str(spec.get("schedule") or "")
    try:
        next_run = None if paused else common.iso(next_fire(parse_schedule(schedule), now))
    except ValueError:
        next_run = None
    tail, updated = log_tail(state, label)
    return {
        "name": name,
        "kind": "routine",
        "schedule": schedule,
        "model": spec.get("model"),
        "effort": spec.get("effort"),
        "why": spec.get("why"),
        **described(spec, [f"runner/routines/{name}.sh"]),
        **launchd_fields(label, jobs),
        "paused": paused,
        "last_run": last_run,
        "result": result,
        "result_text": raw,
        "failures": failures if isinstance(failures, int) and not isinstance(failures, bool) else None,
        "problems": problems_of(status),
        "last_success": stamp(status.get("last_success")) or (last_run if result_of(raw, False) == "pass" else None),
        "next_run": next_run,
        "log_tail": tail,
        "log_updated": updated,
    }


def health_of(record: object) -> dict | None:
    """The service-health routine's last probe of one service, trimmed to what a card shows."""
    if not isinstance(record, dict) or not isinstance(record.get("state"), str):
        return None
    probe = record.get("health") if isinstance(record.get("health"), dict) else None
    tail = record.get("tailscale") if isinstance(record.get("tailscale"), dict) else None
    restarts = record.get("restarts_1h")
    return {"state": record["state"],
            "ok": None if probe is None else bool(probe.get("ok")),
            "url": None if probe is None else probe.get("url"),
            "error": None if probe is None else probe.get("error"),
            "restarts_1h": restarts if isinstance(restarts, int) and not isinstance(restarts, bool) else 0,
            "tailscale_mapped": None if tail is None else tail.get("present"),
            "checked": stamp(record.get("checked"))}


def service(name: str, spec: dict | None, jobs: dict[str, LaunchdJob], state: Path,
            probes: dict | None = None) -> dict:
    label = PREFIX + name
    tail, updated = log_tail(state, label)
    spec_ = spec or {}
    return {"name": name, "kind": "service", "why": spec_.get("why"), "listed": spec is not None,
            **described(spec_, [str(t) for t in spec_.get("command") or []]),
            "runs": spec_.get("kind"), "schedule": spec_.get("schedule"), "source": spec_.get("source"),
            "ports": [p for p in spec_.get("ports") or [] if isinstance(p, int)],
            "tailscale": spec_.get("tailscale"),
            "health": health_of((probes or {}).get(name)),
            **launchd_fields(label, jobs), "log_tail": tail, "log_updated": updated}


def assemble(registry: dict, jobs: dict[str, LaunchdJob], state: Path, now: datetime) -> dict:
    routines = registry.get("routines") or {}
    services = dict(registry.get("services") or {})
    for label in jobs:
        name = label[len(PREFIX):]
        if label.startswith(PREFIX) and name not in routines:
            services.setdefault(name, None)
    probes = (common.read_json(state / "status" / "service-health.json") or {}).get("services")
    probes = probes if isinstance(probes, dict) else {}
    return {
        "routines": [routine(n, spec or {}, jobs, state, now) for n, spec in routines.items()],
        "services": [service(n, services[n], jobs, state, probes) for n in sorted(services)],
    }
