#!/bin/bash
# Routine: service health.
#
# Probes every service in the service catalog (runner/services.py): launchd holds it, a
# kept-alive service is running, its health address answers, its tailscale serve mapping is
# in place, and how often it restarted in the last hour. Plain code, no Claude call.
#
# A service that is down is that service's alert (`service:<name>`, which the alerts read
# from the status written here), not this routine's failure, so the status says `pass` with
# one line per problem for the card. A broken spec, or a name or port two services claim,
# says `fail`.
#
# Safe to run late and safe to run twice: it asks the machine as it is now and overwrites
# its status; the restart history keeps one hour of pids.

set -u
ENGINE="$(cd "$(dirname "$0")/../.." && pwd)"
# The year-long Claude sign-in from .env, for every headless run this job starts.
. "$ENGINE/runner/claude-token.sh"
# Alerts read the status written below, after this run has printed its output (ADR 0039).
trap 'python3 "$ENGINE/runner/alerts.py"' EXIT

# macOS ships no timeout(1). perl's alarm is the portable stand-in; each probe times out in
# a few seconds.
out=$(perl -e 'alarm 120; exec @ARGV' python3 "$ENGINE/runner/services.py" probe --status 2>&1)
rc=$?
printf '%s\n' "$out"

case "$rc" in
	0) exit 0 ;;
	1) exit 1 ;;
	*)
		python3 "$ENGINE/runner/status.py" service-health fail 1
		exit 1
		;;
esac
