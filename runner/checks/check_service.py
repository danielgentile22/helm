#!/usr/bin/env python3
"""Report every service that is not doing its job, and every service spec that is broken.

The services are the catalog `runner/services.py` builds from the service specs. For each
one: launchd holds it, a kept-alive service is running, its health address answers when it
has one, and its tailscale serve mapping is in place. A spec that does not parse, or a name
or port two services claim, is a line of its own. Healthy is silence.

Every line says what is wrong in words. Nothing here is carried by colour.

This only reports. `runner/services.py install` is what installs.
"""
from __future__ import annotations

import sys
from datetime import datetime, timezone
from pathlib import Path

ENGINE = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ENGINE / "runner"))

import services  # noqa: E402


def problems(found: services.Catalog, machine: services.Machine, now: datetime) -> list[str]:
    _, _, lines = services.probe(found, machine, {}, now)
    return [f"FAIL  {line}" for line in lines]


def main() -> int:
    found = services.catalog()
    lines = problems(found, services.Machine(), datetime.now(timezone.utc))
    for line in lines:
        print(line)
    status = "PASS" if not lines else "FAIL"
    print(f"{status}  {len(found.services)} services checked, {len(lines)} problems")
    return 1 if lines else 0


if __name__ == "__main__":
    sys.exit(main())
