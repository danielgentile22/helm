"""The Helm app's device token (ADR 0045): the credential a native app on the phone sends
instead of a passkey session, since it cannot use the passkey door.

Over the tailnet an `app` row takes a passkey session cookie or `Authorization: Bearer
<token>` with this token; `GET /api/pulse` takes it beside the pulse token and `GET
/api/money` beside the money token, so the app's own widgets read Pulse and Money with the
same secret (ADR 0049). It opens nothing else: the desk's two feeds
and the web push rows stay passkey only, and the loopback rows stay loopback.

The token is 32 random bytes, base64url, in `~/.helm/app/token` (file 0600, directory
0700), made or rotated by `python3 dashboard/serve.py --app-token [--rotate]`, which copies
it to the clipboard and never prints it. No file means every bearer is refused. The file is
read per request (`bearer.py`), so a rotation needs no restart.
"""
from __future__ import annotations

import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parents[1] / "runner" / "producers")]

import bearer  # noqa: E402
import common  # noqa: E402
from app import Request  # noqa: E402

TOKEN_DIR = common.STATE / "app"
TOKEN = TOKEN_DIR / "token"


def token() -> str | None:
    return bearer.read(TOKEN)


def rotate() -> str:
    """A new token, replacing the old one at once. The app needs the new setup text."""
    return bearer.rotate(TOKEN)


def ensure() -> str:
    return bearer.ensure(TOKEN)


def token_ok(request: Request) -> bool:
    """The bearer gate `app.authorize` asks on a tailnet request to an `app` row, and beside
    the pulse token on the `token` row."""
    return bearer.matches(request, TOKEN)
