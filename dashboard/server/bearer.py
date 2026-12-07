"""A bearer token kept in one file under `~/.helm`, for a client that cannot do WebAuthn.

Two use it: the Helm Pulse widget's token (`helm_pulse.py`, ADR 0044) and the Helm app's
device token (`app_token.py`, ADR 0045). Each passes its own path, so neither token opens
the other's rows. The file is read on every request, so a rotation retires the old token at
once with no restart, and a missing or empty file refuses every bearer: the gate fails
closed.

The token is 32 random bytes, base64url, in a file of mode 0600 inside a directory of mode
0700. It is written to a temporary file opened 0600 from the start and renamed into place,
so it is never readable by anyone else, not even for a moment.
"""
from __future__ import annotations

import os
import secrets
from pathlib import Path

from app import Request


def read(path: Path) -> str | None:
    try:
        text = path.read_text().strip()
    except OSError:
        return None
    return text or None


def rotate(path: Path) -> str:
    """A new token in `path`, replacing the old one at once."""
    fresh = secrets.token_urlsafe(32)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.parent.chmod(0o700)
    tmp = path.with_suffix(".tmp")
    tmp.unlink(missing_ok=True)
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as out:
        out.write(fresh + "\n")
    tmp.chmod(0o600)
    tmp.replace(path)
    return fresh


def ensure(path: Path) -> str:
    return read(path) or rotate(path)


def given(request: Request) -> str | None:
    """The token an `Authorization: Bearer <token>` header carries, or None."""
    scheme, _, value = (request.header("authorization") or "").partition(" ")
    return value.strip() if scheme.lower() == "bearer" else None


def matches(request: Request, path: Path) -> bool:
    """Whether the request's bearer is the token in `path`, compared in constant time."""
    wanted = read(path)
    offered = given(request)
    return (wanted is not None and offered is not None
            and secrets.compare_digest(offered.encode(), wanted.encode()))
