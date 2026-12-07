"""Money: the owner's account balances for the Pidgets Money widget (`GET /api/money`,
contract in docs/money.md, ADR 0046).

The money routine (`runner/money_fetch.py`) fetches them from Copilot Money through headless
Claude every 30 minutes and leaves two files in `~/.helm/money/`: `balances.json`, the last
good fetch, and `attempt.json`, the last run's time and error. This route serves the two
merged and fetches nothing itself, so a request never starts a Claude run.

A widget cannot do WebAuthn, so the route has its own reach, `money`: over the tailnet it
takes `Authorization: Bearer <token>` with the money token or the Helm app's token, and not a
passkey session or the pulse token. Balances are the most personal thing helm serves, so a
leaked pulse token (routine names) must not open them. The Helm app's own Money widget sends
the app token it already holds (ADR 0049); the money token is for a widget outside the app,
and rotating either leaves the other alone. The money token is 32 random bytes in
`~/.helm/money/token`, mode 0600, printed or rotated by `python3 dashboard/serve.py
--money-token [--rotate]`; the file handling is `bearer.py`, shared with the other two
tokens. No file means every money bearer is refused.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parents[1] / "runner" / "producers")]

import bearer  # noqa: E402
import common  # noqa: E402
from app import Request  # noqa: E402

FOLDER = common.STATE / "money"
TOKEN = FOLDER / "token"
BALANCES = FOLDER / "balances.json"
ATTEMPT = FOLDER / "attempt.json"


def token() -> str | None:
    return bearer.read(TOKEN)


def rotate() -> str:
    """A new token, replacing the old one at once. The widget needs it pasted again."""
    return bearer.rotate(TOKEN)


def ensure() -> str:
    return bearer.ensure(TOKEN)


def token_ok(request: Request) -> bool:
    """The money token's bearer gate, which `app.authorize` asks on a tailnet request to a
    `money` row beside the app token's."""
    return bearer.matches(request, TOKEN)


def _read(path: Path) -> dict:
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def answer(folder: Path | None = None) -> tuple[int, dict]:
    """The status and body: 200 with the last good fetch, or 503 with no accounts before the
    first one. `lastError` and `lastAttemptAt` describe the latest run either way."""
    folder = folder or FOLDER
    good = _read(folder / "balances.json")
    attempt = _read(folder / "attempt.json")
    accounts = good.get("accounts")
    fetched = good.get("fetchedAt") if isinstance(good.get("fetchedAt"), str) else None
    ready = fetched is not None and isinstance(accounts, list)
    error = attempt.get("lastError")
    body = {
        "fetchedAt": fetched if ready else None,
        "lastError": error if isinstance(error, str) else None,
        "lastAttemptAt": attempt.get("lastAttemptAt") if isinstance(attempt.get("lastAttemptAt"), str) else None,
        "accounts": accounts if ready else [],
    }
    if not ready and body["lastError"] is None:
        body["lastError"] = "no fetch yet" if body["lastAttemptAt"] is None else "no good fetch yet"
    return (200 if ready else 503), body
