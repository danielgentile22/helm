#!/bin/bash
# Routine: doorbook-cycle-review.
#
# Once per commission cycle (the 22nd through the 21st), on its last evening, reviews whether
# the Doorbook phone app's rules worked: one headless Claude session at the frontier model that
# can read and never change (the doorbook project's scripts/review/cycle_review.py, which gives
# it an allowlist of count-only scripts, the repo's docs and the saved reports, and no Edit or
# Write). It writes one report to $HELM_STATE/doorbook/reports/cycles/, never a repo or the
# vault, and this script pushes one notification that it is ready.
#
# It runs daily at 21:00 and on End shift (the doorbook-sync service kickstarts it), and almost
# every run is a skip without a Claude call: a cycle is due once, on the 21st, and a cycle
# already reviewed is never reviewed again unless run by hand with --cycle. launchd runs a
# missed job on wake, so a Mac asleep on the 21st reviews it the next morning (one that was
# off, at the next 21:00 or End shift). A bad answer fails the run, which alerts, and any
# earlier report stays. A failure never starts a fix session (`fix: false` in models.json).

set -u
ENGINE="$(cd "$(dirname "$0")/../.." && pwd)"
# The year-long Claude sign-in from .env, for every headless run this job starts.
. "$ENGINE/runner/claude-token.sh"
# Alerts read the status written below, after this run has printed its output, so a
# fix session's log tail includes this run (ADR 0039, ADR 0041).
trap 'python3 "$ENGINE/runner/alerts.py"' EXIT
PROJECT="${DOORBOOK_ROOT:-$HOME/Projects/doorbook}"
NAME="${DOORBOOK_REVIEW_ROUTINE:-doorbook-cycle-review}"
MODE=()
[ "$NAME" = doorbook-year-review ] && MODE=(--year)

model=$(python3 -c "import json;d=json.load(open('$ENGINE/models.json'));print(d['routines']['$NAME']['model'])")
effort=$(python3 -c "import json;d=json.load(open('$ENGINE/models.json'));print(d['routines']['$NAME']['effort'])")

# Past the review's own budgets (four gathered commands of up to 10 minutes each, then 45 minutes of
# Claude), so the script times out first and stops its Claude session itself.
out=$(perl -e 'alarm 5700; exec @ARGV' python3 "$PROJECT/scripts/review/cycle_review.py" ${MODE[@]+"${MODE[@]}"} \
	--model "$model" --effort "$effort" 2>&1)
rc=$?

failures=$(printf '%s\n' "$out" | grep -cE '^FAIL')
if [ "$rc" != 0 ] && [ "$failures" = 0 ]; then
	failures=1
fi
python3 "$ENGINE/runner/status.py" "$NAME" "$([ "$rc" = 0 ] && echo pass || echo fail)" "$failures"

# "REPORT <what> <path>": a report was written. One push says it is ready; a push that fails is
# only logged, since the report is safe on disk.
ready=$(printf '%s\n' "$out" | grep -m1 '^REPORT ' | sed -E 's/^REPORT (.*) [^ ]+$/\1/')
if [ "$rc" = 0 ] && [ -n "$ready" ]; then
	python3 - "$ENGINE" "Doorbook: the $ready report is ready" <<'PY' || echo "WARN  the push did not go"
import sys
sys.path.insert(0, sys.argv[1] + "/runner")
import push
push.send(sys.argv[2], "background", 1)
PY
fi
printf '%s\n' "$out"
exit $rc
