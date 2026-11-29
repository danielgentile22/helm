#!/bin/bash
# Service: doorbook-test.
#
# Doorbook Test's door into the Mac: the second phone app pulls a copy of the real log and sends
# its own backups, trail and test runs, all kept in ~/.helm/doorbook-test, never the real folder.
# Loopback only; `tailscale serve` fronts it. The code belongs to the doorbook project
# (scripts/listings/testservice.py).

PROJECT="${DOORBOOK_ROOT:-$HOME/Projects/doorbook}"
exec python3 "$PROJECT/scripts/listings/testservice.py"
