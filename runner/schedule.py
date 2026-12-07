"""The schedule grammar in models.json, parsed in exactly one place.

`daily HH:MM` fires once a day at that local time, and `daily HH:MM and on mount` also
fires whenever a volume mounts. `weekly <day> HH:MM` fires once a week, on a day named by
its first three letters (`weekly sun 08:00`). `every Nm` or `every Nh` fires on an
interval. The installer maps the first two to StartCalendarInterval and the last to
StartInterval; the routines source and the freshness check call `next_fire` and
`cadence_seconds`.
"""
from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import datetime, timedelta

# Python's numbering, Monday 0. launchd counts from Sunday, and launchd.py converts.
DAYS = ("mon", "tue", "wed", "thu", "fri", "sat", "sun")


@dataclass(frozen=True)
class Daily:
    hour: int
    minute: int
    on_mount: bool = False


@dataclass(frozen=True)
class Weekly:
    weekday: int
    hour: int
    minute: int


@dataclass(frozen=True)
class Every:
    seconds: int


Schedule = Daily | Weekly | Every

_DAILY = re.compile(r"^daily (\d{1,2}):(\d{2})( and on mount)?$")
_WEEKLY = re.compile(r"^weekly (" + "|".join(DAYS) + r") (\d{1,2}):(\d{2})$")
_EVERY = re.compile(r"^every (\d+)([mh])$")
WANT = "'daily HH:MM', 'weekly <mon..sun> HH:MM' or 'every Nm'"


def _clock(text: str, hour: str, minute: str) -> tuple[int, int]:
    h, m = int(hour), int(minute)
    if h > 23 or m > 59:
        raise ValueError(f"no such time in schedule: {text!r}")
    return h, m


def parse_schedule(text: str) -> Schedule:
    text = text.strip()
    m = _DAILY.match(text)
    if m:
        return Daily(*_clock(text, m.group(1), m.group(2)), bool(m.group(3)))
    m = _WEEKLY.match(text)
    if m:
        return Weekly(DAYS.index(m.group(1)), *_clock(text, m.group(2), m.group(3)))
    m = _EVERY.match(text)
    if m:
        n = int(m.group(1))
        if n <= 0:
            raise ValueError(f"an interval must be positive: {text!r}")
        return Every(n * 60 if m.group(2) == "m" else n * 3600)
    raise ValueError(f"unknown schedule: {text!r} (want {WANT})")


def cadence_seconds(s: Schedule) -> int:
    if isinstance(s, Daily):
        return 86400
    if isinstance(s, Weekly):
        return 7 * 86400
    return s.seconds


def next_fire(s: Schedule, now: datetime) -> datetime:
    """First scheduled instant strictly after `now`, in now's zone."""
    if isinstance(s, Every):
        return now + timedelta(seconds=s.seconds)
    candidate = now.replace(hour=s.hour, minute=s.minute, second=0, microsecond=0)
    if isinstance(s, Weekly):
        candidate += timedelta(days=(s.weekday - now.weekday()) % 7)
        if candidate <= now:
            candidate += timedelta(days=7)
        return candidate
    if candidate <= now:
        candidate += timedelta(days=1)
    return candidate
