#!/usr/bin/env python3
"""Read this Mac's crash reports and flag the ones that point at a real problem.

    python3 runner/checks/check_crashes.py [--days 7] [--dir D ...] [--history F] [--evidence F] [--now ISO]

macOS writes one report per crash to `~/Library/Logs/DiagnosticReports/`, and kernel panics,
watchdog resets and memory reports can land in `/Library/Logs/DiagnosticReports/`. Both are
read when they can be, without sudo. A report (`.ips`, or `.panic`) is a JSON header on its
first line (`app_name` or `name`, `timestamp`, `bug_type`) and a JSON body after it
(`exception`, `termination`, `threads`, `usedImages`, `asi`, or `panicString` for a panic).

Each report is sorted into one kind:

| Kind | What it is | Counted |
|---|---|---|
| `panic` | a kernel panic (bug type 210, or a `.panic` file) | always flagged |
| `watchdog` | a watchdog reset | always flagged |
| `shutdown` | an unexpected shutdown, or a shutdown that stalled | always flagged |
| `crash` | a process that died (bug type 309, or the older 109) | by the thresholds below |
| `slow-exit` | launchd asked a daemon to quit, it took too long, and launchd killed it (`XPC_EXIT_REASON_SIGTERM_TIMEOUT`) | no |
| `fault` | an `ExcUserFault_` report: a guard fault the process survived | no |
| `memory` | a `JetsamEvent`: the system ran low on memory and killed something | only in a cluster |

Anything else (`.diag` resource reports, hang reports) is not read. A slow exit is a crash
report in form only: the daemon was already on its way out. On the machine this was tuned
against they were three in five reports, all daemons, so counting them would flag the
operating system's housekeeping every week.

A process is flagged when, in the window, it has:

- `MANY` or more crashes,
- a loop: `LOOP` or more crashes within `LOOP_WINDOW`, or
- `NEW_MIN` or more crashes and none in the `NEW_LOOKBACK` before the window, judged only
  when the history (the folder plus the ledger at `--history`) reaches back that far.

Memory reports are flagged when `MEMORY` of them fall within `MEMORY_WINDOW`.

Output is one line per flag (`FLAG  ...`), one `INFO` line naming what was not counted, and
a summary (`PASS` or `FAIL`); the exit code is 1 when anything is flagged. `--evidence`
writes, for each flag, the newest reports' exception, termination, application notes and the
crashed thread's top frames, which is what the routine hands Claude. `--history` keeps a
ledger of every crash seen, so the new-crasher rule outlives the folder (macOS prunes it).
It is safe to run twice: the ledger is keyed by each report's incident id.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path

MANY = 5
LOOP = 3
LOOP_WINDOW = timedelta(hours=1)
NEW_MIN = 2
NEW_LOOKBACK = timedelta(days=28)
MEMORY = 3
MEMORY_WINDOW = timedelta(hours=24)
KEEP = timedelta(days=42)  # the ledger keeps the window plus the lookback, with room
FRAMES = 8
SAMPLES = 2

ALWAYS = ("panic", "watchdog", "shutdown")
SYSTEM_NAMES = {"panic": "kernel", "watchdog": "watchdog", "shutdown": "shutdown"}
DEFAULT_DIRS = (Path.home() / "Library/Logs/DiagnosticReports", Path("/Library/Logs/DiagnosticReports"))


@dataclass(frozen=True)
class Report:
    path: Path
    process: str
    kind: str
    at: datetime
    incident: str
    header: dict
    body: dict

    @property
    def signature(self) -> str:
        """The exception in a few words: `EXC_BREAKPOINT SIGTRAP`, or the panic's start."""
        if self.kind == "panic":
            return "kernel panic"
        ex = self.body.get("exception") if isinstance(self.body.get("exception"), dict) else {}
        words = [str(w) for w in (ex.get("type"), ex.get("signal")) if w]
        return " ".join(words) or self.kind


@dataclass
class Flag:
    process: str
    kind: str
    reports: list[Report]
    reasons: list[str] = field(default_factory=list)

    def line(self, days: int) -> str:
        n = len(self.reports)
        newest = max(r.at for r in self.reports)
        if self.kind in ALWAYS:
            what = {"panic": "kernel panic", "watchdog": "watchdog reset", "shutdown": "unexpected shutdown"}[self.kind]
            head = f"{n} {what}{'' if n == 1 else 's'}"
        elif self.kind == "memory":
            head = f"{n} low-memory reports"
        else:
            sigs = Counter(r.signature for r in self.reports).most_common(2)
            head = f"{n} crash{'' if n == 1 else 'es'} ({', '.join(f'{s} x{c}' for s, c in sigs)})"
        reasons = f", {'; '.join(self.reasons)}" if self.reasons else ""
        return f"FLAG  {self.process}: {head} in {days} days{reasons}, latest {newest:%Y-%m-%d %H:%M}"


# --- Reading --------------------------------------------------------------------------------

def _json_prefix(text: str) -> dict:
    """The first JSON object in `text`. A report sometimes carries trailing data after its
    body, which `json.loads` refuses."""
    text = text.lstrip()
    if not text:
        return {}
    value, _ = json.JSONDecoder().raw_decode(text)
    return value if isinstance(value, dict) else {}


def _stamp(text: object, fallback: float) -> datetime:
    if isinstance(text, str):
        for fmt in ("%Y-%m-%d %H:%M:%S.%f %z", "%Y-%m-%d %H:%M:%S %z"):
            try:
                return datetime.strptime(text.strip(), fmt)
            except ValueError:
                pass
    return datetime.fromtimestamp(fallback, timezone.utc)


def kind_of(path: Path, header: dict, body: dict) -> str | None:
    name = path.name.lower()
    bug = str(header.get("bug_type") or "")
    label = str(header.get("app_name") or header.get("name") or "").lower()
    if bug == "210" or path.suffix == ".panic" or name.startswith(("panic", "kernel")):
        return "panic"
    if "watchdog" in name or "resetcounter" in name or "watchdog" in label:
        return "watchdog"
    if "shutdown" in name or "shutdown" in label:
        return "shutdown"
    if name.startswith("excuserfault_"):
        return "fault"
    if bug == "298" or name.startswith("jetsamevent"):
        return "memory"
    if bug in ("309", "109"):
        term = body.get("termination") if isinstance(body.get("termination"), dict) else {}
        if "SIGTERM_TIMEOUT" in str(term.get("indicator") or ""):
            return "slow-exit"
        return "crash"
    return None


def read_report(path: Path) -> Report | None:
    """One report, or None for a file that is not one this check counts or cannot parse."""
    try:
        with path.open(encoding="utf-8", errors="replace") as fh:
            header = _json_prefix(fh.readline())
            rest = fh.read()
    except (OSError, ValueError):
        return None
    try:
        body = _json_prefix(rest)
    except ValueError:
        body = {}
    kind = kind_of(path, header, body)
    if kind is None:
        return None
    process = SYSTEM_NAMES.get(kind) or str(header.get("app_name") or header.get("name")
                                            or body.get("procName") or path.stem.split("-")[0])
    try:
        mtime = path.stat().st_mtime
    except OSError:
        mtime = 0.0
    incident = str(header.get("incident_id") or header.get("incident") or path.name)
    return Report(path, process, kind, _stamp(header.get("timestamp"), mtime), incident, header, body)


def scan(dirs: list[Path]) -> tuple[list[Report], list[str]]:
    """Every countable report in `dirs`, and a note for each folder that could not be read."""
    reports: list[Report] = []
    notes: list[str] = []
    for d in dirs:
        try:
            entries = sorted(p for p in d.iterdir() if p.is_file() and p.suffix in (".ips", ".panic"))
        except FileNotFoundError:
            continue
        except OSError:
            notes.append(f"{d.name} in {d.parent} is not readable without sudo")
            continue
        reports += [r for r in map(read_report, entries) if r is not None]
    return reports, notes


# --- The ledger -----------------------------------------------------------------------------

def load_history(path: Path | None) -> dict:
    if path is None:
        return {"since": None, "crashes": {}}
    try:
        data = json.loads(path.read_text())
        if isinstance(data, dict) and isinstance(data.get("crashes"), dict):
            return data
    except (OSError, ValueError):
        pass
    return {"since": None, "crashes": {}}


def remember(history: dict, reports: list[Report], now: datetime) -> dict:
    """The ledger with every crash in `reports` added and entries past `KEEP` dropped. Pure."""
    crashes = {k: v for k, v in history.get("crashes", {}).items()
               if isinstance(v, list) and len(v) == 2 and now - datetime.fromisoformat(v[1]) <= KEEP}
    for r in reports:
        if r.kind == "crash":
            crashes[r.incident] = [r.process, r.at.isoformat()]
    since = history.get("since") or now.isoformat()
    return {"since": since, "crashes": crashes}


def save_history(path: Path, history: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(history, indent=1, sort_keys=True) + "\n")
    tmp.replace(path)


# --- The judgement --------------------------------------------------------------------------

def loops(times: list[datetime]) -> int:
    """How many separate runs of `LOOP` or more crashes within `LOOP_WINDOW` there are."""
    times = sorted(times)
    found, i = 0, 0
    while i + LOOP - 1 < len(times):
        if times[i + LOOP - 1] - times[i] <= LOOP_WINDOW:
            found += 1
            j = i + LOOP - 1
            while j + 1 < len(times) and times[j + 1] - times[j] <= LOOP_WINDOW:
                j += 1
            i = j + 1
        else:
            i += 1
    return found


def clustered(times: list[datetime], n: int, window: timedelta) -> bool:
    times = sorted(times)
    return any(times[i + n - 1] - times[i] <= window for i in range(len(times) - n + 1))


def judge(reports: list[Report], now: datetime, days: int, history: dict) -> list[Flag]:
    """The flags for the window of `days` ending at `now`. Pure."""
    start = now - timedelta(days=days)
    recent = [r for r in reports if start <= r.at <= now]
    by: dict[tuple[str, str], list[Report]] = defaultdict(list)
    for r in recent:
        by[(r.kind, r.process)].append(r)

    flags: list[Flag] = []
    for kind in ALWAYS:
        for (k, process), rs in by.items():
            if k == kind:
                flags.append(Flag(process, kind, rs))

    memory = [r for (k, _), rs in by.items() if k == "memory" for r in rs]
    if len(memory) >= MEMORY and clustered([r.at for r in memory], MEMORY, MEMORY_WINDOW):
        flags.append(Flag("memory", "memory", memory, [f"{MEMORY} or more within {int(MEMORY_WINDOW.total_seconds() // 3600)} hours"]))

    # Earlier crashes, from the folder and the ledger, for the new-crasher rule.
    earlier: dict[str, int] = Counter()
    oldest = now
    seen = set()
    for r in reports:
        if r.kind == "crash":
            seen.add(r.incident)
            oldest = min(oldest, r.at)
            if start - NEW_LOOKBACK <= r.at < start:
                earlier[r.process] += 1
    for incident, (process, at) in (history.get("crashes") or {}).items():
        when = datetime.fromisoformat(at)
        oldest = min(oldest, when)
        if incident not in seen and start - NEW_LOOKBACK <= when < start:
            earlier[process] += 1
    if history.get("since"):
        oldest = min(oldest, datetime.fromisoformat(history["since"]))
    deep_enough = oldest <= start - NEW_LOOKBACK

    for (kind, process), rs in sorted(by.items(), key=lambda kv: (-len(kv[1]), kv[0][1])):
        if kind != "crash":
            continue
        reasons = []
        n_loops = loops([r.at for r in rs])
        if n_loops:
            reasons.append(f"{n_loops} loop{'' if n_loops == 1 else 's'} of {LOOP} or more within an hour")
        if deep_enough and len(rs) >= NEW_MIN and earlier[process] == 0:
            reasons.append(f"new: no crash in the {NEW_LOOKBACK.days} days before")
        if len(rs) >= MANY or reasons:
            flags.append(Flag(process, kind, rs, reasons))
    return flags


def not_counted(reports: list[Report], now: datetime, days: int, flags: list[Flag]) -> str:
    start = now - timedelta(days=days)
    recent = [r for r in reports if start <= r.at <= now]
    flagged = {(f.kind, f.process) for f in flags}
    kinds = Counter(r.kind for r in recent if (r.kind, r.process) not in flagged and
                    not (r.kind == "memory" and any(f.kind == "memory" for f in flags)))
    words = {"slow-exit": "slow exits (launchd killed a daemon that took too long to quit)",
             "fault": "guard faults the process survived", "memory": "low-memory reports",
             "crash": "one-off crashes below the thresholds"}
    parts = [f"{kinds[k]} {words[k]}" for k in ("crash", "slow-exit", "fault", "memory") if kinds[k]]
    return "INFO  not counted: " + (", ".join(parts) if parts else "nothing")


# --- Evidence for the model -----------------------------------------------------------------

def _render(raw: object, images: list) -> list[str]:
    out = []
    for f in (raw if isinstance(raw, list) else [])[:FRAMES]:
        if not isinstance(f, dict):
            continue
        i = f.get("imageIndex")
        image = images[i].get("name") if isinstance(i, int) and 0 <= i < len(images) and isinstance(images[i], dict) else None
        symbol = f.get("symbol") or f"+{f.get('imageOffset', '?')}"
        out.append(f"{symbol} ({image or 'unknown image'})")
    return out


def frames(body: dict) -> list[str]:
    """The crashed thread's top frames as `symbol (image)`."""
    threads = body.get("threads") if isinstance(body.get("threads"), list) else []
    images = body.get("usedImages") if isinstance(body.get("usedImages"), list) else []
    index = body.get("faultingThread")
    thread = threads[index] if isinstance(index, int) and 0 <= index < len(threads) else \
        next((t for t in threads if isinstance(t, dict) and t.get("triggered")), None)
    return _render((thread or {}).get("frames") if isinstance(thread, dict) else None, images)


def thrown_from(body: dict) -> list[str]:
    """Where an uncaught exception was thrown, which an abort's own stack does not show."""
    images = body.get("usedImages") if isinstance(body.get("usedImages"), list) else []
    return _render(body.get("lastExceptionBacktrace"), images)


def samples(reports: list[Report]) -> list[tuple[Report, int]]:
    """The newest report of each distinct crash (its exception and top frame), most common
    first, at most `SAMPLES`, each with how many reports share it."""
    groups: dict[tuple[str, str], list[Report]] = defaultdict(list)
    for r in reports:
        top = frames(r.body)[:1]
        groups[(r.signature, top[0] if top else "")].append(r)
    ranked = sorted(groups.values(), key=lambda rs: (-len(rs), -max(r.at for r in rs).timestamp()))
    return [(max(rs, key=lambda r: r.at), len(rs)) for rs in ranked[:SAMPLES]]


def evidence(flags: list[Flag]) -> str:
    out = []
    for flag in flags:
        out.append(f"## {flag.process} ({flag.kind}, {len(flag.reports)} reports)")
        for r, share in samples(flag.reports):
            h, b = r.header, r.body
            out.append(f"- {share} of {len(flag.reports)} reports share this exception and top frame. The newest:")
            out.append(f"  report {r.path.name}, {r.at:%Y-%m-%d %H:%M}, {h.get('os_version') or 'os unknown'}, "
                       f"version {h.get('app_version') or '?'}, bundle {h.get('bundleID') or '?'}")
            if r.kind == "panic":
                out.append(f"  panic: {str(b.get('panicString') or '')[:800]}")
                continue
            ex = b.get("exception") if isinstance(b.get("exception"), dict) else {}
            term = b.get("termination") if isinstance(b.get("termination"), dict) else {}
            if ex:
                out.append(f"  exception: {json.dumps(ex)[:400]}")
            if term:
                out.append(f"  termination: {json.dumps({k: term.get(k) for k in ('namespace', 'indicator', 'reasons', 'byProc') if term.get(k)})[:400]}")
            asi = b.get("asi") if isinstance(b.get("asi"), dict) else {}
            notes = [str(s)[:300] for v in asi.values() if isinstance(v, list) for s in v][:4]
            if notes:
                out.append("  application notes: " + " | ".join(notes))
            for title, top in (("crashed thread, top frames", frames(b)),
                               ("exception thrown from", thrown_from(b))):
                if top:
                    out.append(f"  {title}:")
                    out += [f"    {i}. {f}" for i, f in enumerate(top)]
        out.append("")
    return "\n".join(out).rstrip() + "\n"


# --- The command ----------------------------------------------------------------------------

def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--days", type=int, default=7)
    ap.add_argument("--dir", action="append", type=Path, help="a folder to read; repeatable")
    ap.add_argument("--history", type=Path, help="the ledger of crashes seen, read and updated")
    ap.add_argument("--evidence", type=Path, help="write the flagged reports' details here")
    ap.add_argument("--now", help="the end of the window, ISO with offset (for tests)")
    args = ap.parse_args(argv)

    now = datetime.fromisoformat(args.now) if args.now else datetime.now(timezone.utc).astimezone()
    reports, notes = scan(args.dir or list(DEFAULT_DIRS))
    history = load_history(args.history)
    flags = judge(reports, now, args.days, history)
    if args.history:
        save_history(args.history, remember(history, reports, now))

    for flag in flags:
        print(flag.line(args.days))
    print(not_counted(reports, now, args.days, flags))
    for note in notes:
        print(f"INFO  {note}")
    if args.evidence:
        args.evidence.write_text(evidence(flags) if flags else "")
    start = now - timedelta(days=args.days)
    crashes = sum(1 for r in reports if r.kind == "crash" and start <= r.at <= now)
    if flags:
        print(f"FAIL  {len(flags)} flagged, {crashes} crash{'' if crashes == 1 else 'es'} in {args.days} days")
        return 1
    print(f"PASS  {crashes} crash{'' if crashes == 1 else 'es'} in {args.days} days, nothing to flag")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
