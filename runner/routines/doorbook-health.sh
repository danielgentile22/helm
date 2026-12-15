#!/bin/bash
# Routine: doorbook-health.
#
# The nightly health check of the Doorbook phone app's day: did its knocks, its usage trail and
# its day plan reach this Mac, and were there crashes, kills or failed sends? The code belongs to
# the doorbook project (scripts/review/health.py). The checks are plain code, so a healthy day
# costs nothing and writes nothing but this status. Only a day that broke asks headless Claude,
# with read-only tools, to diagnose it into one short note, which stays in $HELM_STATE/doorbook,
# never in a repo or the vault.
#
# A problem is a finding about the phone, not a failure of this routine: the status says
# `flagged` with a fingerprint over the day's problems, so the alert pushes once per set of
# problems and starts no fix session; only a broken run says `fail`, and even that starts
# none (`fix: false` in models.json). End shift on the phone
# starts it at once (the doorbook-sync service kickstarts it); otherwise it runs at 21:00, and
# launchd runs a missed job on wake. A day off checks nothing.

set -u
ENGINE="$(cd "$(dirname "$0")/../.." && pwd)"
# The year-long Claude sign-in from .env, for every headless run this job starts.
. "$ENGINE/runner/claude-token.sh"
# Alerts read the status written below, after this run has printed its output, so a
# fix session's log tail includes this run (ADR 0039, ADR 0041).
trap 'python3 "$ENGINE/runner/alerts.py"' EXIT
PROJECT="${DOORBOOK_ROOT:-$HOME/Projects/doorbook}"

model=$(python3 -c "import json;d=json.load(open('$ENGINE/models.json'));print(d['routines']['doorbook-health']['model'])")
effort=$(python3 -c "import json;d=json.load(open('$ENGINE/models.json'));print(d['routines']['doorbook-health']['effort'])")

# Past the check's own budgets (a crash report of up to 10 minutes, then 8 of Claude), so the script
# times out first and stops its Claude session itself.
out=$(perl -e 'alarm 1500; exec @ARGV' python3 "$PROJECT/scripts/review/health.py" \
	--model "$model" --effort "$effort" 2>&1)
rc=$?

# "FLAGGED <count> <fingerprint> <note>" heads a flagged run's output.
flag=$(printf '%s\n' "$out" | grep -m1 '^FLAGGED ')
if [ "$rc" = 0 ] && [ -n "$flag" ]; then
	set -- $flag
	python3 "$ENGINE/runner/status.py" doorbook-health flagged "$2" "fingerprint=$3" "report=${4/#$HOME/~}"
	printf '%s\n' "$out"
	exit 0
fi
if [ "$rc" = 0 ]; then
	python3 "$ENGINE/runner/status.py" doorbook-health pass 0 report=null
	printf '%s\n' "$out" | head -1
	exit 0
fi
python3 "$ENGINE/runner/status.py" doorbook-health fail 1 report=null
printf '%s\n' "$out"
exit "$rc"
