#!/bin/bash
# Routine: money.
#
# Fetches the owner's Copilot Money balances through headless Claude, an approved Copilot
# client, for the Money widget that reads GET /api/money (docs/money.md, ADR 0046). The work
# is runner/money_fetch.py: one `claude -p` run allowed only Copilot's two account tools, its tool
# results checked in code before anything is written to $HELM_STATE/money.
#
# Safe to run late and safe to run twice: each run replaces the last good fetch only when it
# passes every check, and a failed run keeps the last good file and records its error. Silent
# on success. Nothing it prints names an account or an amount.

set -u
ENGINE="$(cd "$(dirname "$0")/../.." && pwd)"
# The year-long Claude sign-in from .env, for every headless run this job starts.
. "$ENGINE/runner/claude-token.sh"
# Alerts read the status written below, after this run has printed its output, so a
# fix session's log tail includes this run (ADR 0039, ADR 0041).
trap 'python3 "$ENGINE/runner/alerts.py"' EXIT

# money.py stops claude itself at 300s; this bounds everything else.
out=$(perl -e 'alarm 420; exec @ARGV' python3 "$ENGINE/runner/money_fetch.py" 2>&1)
rc=$?

python3 "$ENGINE/runner/status.py" money "$([ "$rc" = 0 ] && echo pass || echo fail)" \
	"$([ "$rc" = 0 ] && echo 0 || echo 1)"

if [ "$rc" != 0 ]; then
	printf '%s\n' "$out"
fi
exit $rc
