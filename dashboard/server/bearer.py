"""A bearer token kept in one file under `~/.helm`, for a client that cannot do WebAuthn.

Three use it: the Helm Pulse widget's token (`helm_pulse.py`, ADR 0044), the Helm app's
device token (`app_token.py`, ADR 0045) and the Money widget's token (`money.py`, ADR 0046).
Each passes its own path, so no token opens another's rows. The file is read on every
request, so a rotation retires the old token at once with no restart, and a missing or empty
file refuses every bearer: the gate fails closed.

The token is 32 random bytes, base64url, in a file of mode 0600 inside a directory of mode
0700. It is written to a temporary file of its own, opened 0600 from the start in the same
folder, and renamed into place, so it is never readable by anyone else, not even for a
moment. `ensure` and `rotate` hold an exclusive lock on `<token>.lock` beside the token
while they work, so two at once cannot remove each other's pending file, and each returns
the token that is on disk when it lets go.
"""
from __future__ import annotations

import contextlib
import fcntl
import os
import secrets
import tempfile
from pathlib import Path
from typing import Iterator

from app import Request


def read(path: Path) -> str | None:
    try:
        text = path.read_text().strip()
    except OSError:
        return None
    return text or None


@contextlib.contextmanager
def _held(path: Path) -> Iterator[None]:
    """The folder made 0700, and an exclusive lock on `path`'s lock file until the block ends."""
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.parent.chmod(0o700)
    fd = os.open(path.with_name(path.name + ".lock"), os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def _install(path: Path) -> str:
    """A new token written to a unique temporary file in `path`'s folder and renamed over it.
    The caller holds the lock."""
    fresh = secrets.token_urlsafe(32)
    fd, name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as out:
            out.write(fresh + "\n")
        os.replace(name, path)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(name)
        raise
    return fresh


def rotate(path: Path) -> str:
    """A new token in `path`, replacing the old one at once."""
    with _held(path):
        return _install(path)


def ensure(path: Path) -> str:
    """The token in `path`, made first if there is none."""
    with _held(path):
        return read(path) or _install(path)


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
