"""Helm Pulse: one small read of whether anything is broken, for a Home Screen widget
(`GET /api/pulse`, contract in docs/pulse.md).

A widget cannot do WebAuthn, so this route has its own reach, `token`: over the tailnet it
asks for `Authorization: Bearer <token>` instead of a passkey session, and over loopback it
asks nothing, like every other row. The token is 32 random bytes in `~/.helm/pulse/token`,
mode 0600, printed or rotated by `python3 dashboard/serve.py --pulse-token [--rotate]`. No
file means no bearer is accepted: the gate fails closed.

"Failing" is judged live on each request by the same three sources the alerts use (ADR
0039), so the widget and the Background tab never disagree:

- `routine:` a routine's last status result is not a pass,
- `quiet:` a routine has not run in twice its cadence (it missed its schedule),
- `service:` a `com.helm.*` service is not loaded or not running.

The dashboard itself is the server answering, so it is always up from in here; a widget
that cannot reach this route is how "the dashboard is down" shows. Nothing is written: an
alert file only lends its `opened` time as `since`. CI and due ideas are alerts too, but
not routines, and an idea is the owner's own words, so neither is read here.

The payload carries routine and service names, states and times, and nothing else: no log
line, no vault text, no path. A failure's detail passes `alerts.safe_detail` first.
"""
from __future__ import annotations

import secrets
import sys
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parents[1] / "runner"), str(HERE.parents[1] / "runner" / "producers")]

import alerts  # noqa: E402
import background  # noqa: E402
import common  # noqa: E402
from app import Request  # noqa: E402

TOKEN_DIR = common.STATE / "pulse"
TOKEN = TOKEN_DIR / "token"


# --- The token ------------------------------------------------------------------------------

def token() -> str | None:
    try:
        text = TOKEN.read_text().strip()
    except OSError:
        return None
    return text or None


def rotate() -> str:
    """A new token, replacing the old one at once. The widget needs it pasted again."""
    fresh = secrets.token_urlsafe(32)
    TOKEN_DIR.mkdir(parents=True, exist_ok=True)
    tmp = TOKEN.with_suffix(".tmp")
    tmp.write_text(fresh + "\n")
    tmp.chmod(0o600)
    tmp.replace(TOKEN)
    return fresh


def ensure() -> str:
    return token() or rotate()


def token_ok(request: Request) -> bool:
    """The bearer gate `app.authorize` asks on a tailnet request to a token row."""
    wanted = token()
    scheme, _, given = (request.header("authorization") or "").partition(" ")
    return (wanted is not None and scheme.lower() == "bearer"
            and secrets.compare_digest(given.strip().encode(), wanted.encode()))


# --- The read -------------------------------------------------------------------------------

def _detail(condition: alerts.Condition, name: str) -> str:
    """The condition's own title without the name it starts with: "failed: 2 problems",
    "has gone quiet", "is down: not running". Titles are built from fixed words and
    `safe_detail`, so nothing personal reaches them."""
    title = condition.title
    return title[len(name):].strip() if title.startswith(name) else title


def assess(w: alerts.World, open_alerts: dict[str, alerts.Alert] | None = None) -> dict:
    """The payload for `w`. Pure apart from what `w` already holds."""
    open_alerts = open_alerts or {}
    checked = alerts.stamp(w.now)
    failing: list[dict] = []
    keys: set[str] = set()
    for prefix, source in (("service:", alerts.services_down), ("routine:", alerts.routine_failures),
                           ("quiet:", alerts.routines_quiet)):
        reading = alerts.read(w, {prefix: source})[0]
        if reading.failed:
            failing.append({"name": "pulse", "since": checked,
                            "detail": f"could not judge {prefix.rstrip(':')} health"})
            continue
        for c in reading.conditions:
            name = c.key[len(prefix):]
            keys.add(c.key)
            known = open_alerts.get(c.key)
            since = known.opened if known is not None and known.closed is None else checked
            failing.append({"name": name, "since": since, "detail": _detail(c, name)})

    routines = []
    for name in w.registry.get("routines") or {}:
        paused, status = alerts.routine_status(w, name)
        raw = status.get("result") if isinstance(status.get("result"), str) else None
        state = background.result_of(raw, paused)
        if f"quiet:{name}" in keys and state == "pass":
            state = "quiet"
        last = background.stamp(status.get("last_run") or status.get("ran"))
        ok = f"routine:{name}" not in keys and f"quiet:{name}" not in keys
        routines.append({"name": name, "lastRun": _utc(last), "ok": ok, "state": state})
    return {"ok": not failing, "checkedAt": checked, "failing": failing, "routines": routines}


def _utc(text: str | None) -> str | None:
    return alerts.stamp(datetime.fromisoformat(text)) if text else None


def answer() -> dict:
    """What the route returns. The world as the alerts see it, with the dashboard taken as
    up, since this process is the one answering."""
    w = alerts.world()
    w = alerts.World(w.registry, w.jobs, w.state, w.vault, w.now, lambda: True)
    return assess(w, alerts.load_all())
