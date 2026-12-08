#!/usr/bin/env python3
"""Start a service with its env file loaded, then become it.

    service_run.py --env-file <path> -- <program> [args...]

launchd cannot read an env file, and copying the values into the plist would leave secrets
in ~/Library/LaunchAgents. So a service whose spec names `env_file` starts through this:
it reads the file at every start (an edit takes effect on the next restart, no reinstall),
adds the values to the environment launchd gave it, and execs the program in its place, so
launchd supervises the program itself.

The file is `NAME=value` lines. Blank lines and `#` comments are skipped, an `export ` in
front is allowed, and one pair of matching quotes around the value is removed. Nothing is
interpolated. A value in the file wins over the same name in the plist. A missing or
unreadable file is a configuration error: it exits 78 (EX_CONFIG) with one line on stderr
that names the file, never a value.
"""
from __future__ import annotations

import os
import re
import sys

LINE = re.compile(r"^(?:export\s+)?(?P<key>[A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?P<value>.*)$")
EX_CONFIG = 78


def parse(text: str) -> dict[str, str]:
    env: dict[str, str] = {}
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        m = LINE.match(line)
        if not m:
            continue
        value = m["value"].strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
            value = value[1:-1]
        elif " #" in value:
            value = value.split(" #", 1)[0].rstrip()
        env[m["key"]] = value
    return env


def main(argv: list[str]) -> int:
    if len(argv) < 4 or argv[0] != "--env-file" or argv[2] != "--":
        sys.stderr.write("usage: service_run.py --env-file <path> -- <program> [args...]\n")
        return 2
    path, command = argv[1], argv[3:]
    try:
        with open(path, encoding="utf-8") as fh:
            values = parse(fh.read())
    except OSError as e:
        sys.stderr.write(f"service_run: cannot read the env file {path} ({type(e).__name__})\n")
        return EX_CONFIG
    os.environ.update(values)
    try:
        os.execvp(command[0], command)
    except OSError as e:
        sys.stderr.write(f"service_run: cannot start {command[0]} ({type(e).__name__})\n")
        return 127
    return 0  # not reached


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
