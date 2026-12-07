#!/bin/bash
# Routine: CI health.
#
# Checks that GitHub Actions is still working on every repo the signed-in account owns:
# the latest run of each workflow on the default branch, an account-wide lock (billing),
# scheduled workflows that stopped succeeding, jobs no runner picked up, offline
# self-hosted runners, and Dependabot pull requests left open. The judgement is
# runner/checks/check_ci.py, plain code over `gh`; no Claude call.
#
# A problem it finds is about another repo, not a failure of this routine, so the status
# says `flagged` with one line per problem (ADR 0050): the card turns red and the alert
# pushes once per new set of problems, but no fix session starts. A check that cannot read
# the account says `fail`.
#
# Safe to run late and safe to run twice: it reads GitHub as it is now and overwrites its
# status. Silent on success apart from its one PASS line in the log.

set -u
ENGINE="$(cd "$(dirname "$0")/../.." && pwd)"
# The year-long Claude sign-in from .env, for every headless run this job starts.
. "$ENGINE/runner/claude-token.sh"
# Alerts read the status written below, after this run has printed its output (ADR 0039).
trap 'python3 "$ENGINE/runner/alerts.py"' EXIT

# macOS ships no timeout(1). perl's alarm is the portable stand-in; a full read of the
# account takes well under a minute.
out=$(perl -e 'alarm 600; exec @ARGV' python3 "$ENGINE/runner/checks/check_ci.py" --status 2>&1)
rc=$?
printf '%s\n' "$out"

# 0 pass, 1 flagged and 2 a failed read each wrote the status already. Anything else is a
# timeout or a crash before the check could say so.
case "$rc" in
	0 | 1) exit 0 ;;
	2) exit 1 ;;
	*)
		python3 "$ENGINE/runner/status.py" ci-health fail 1
		exit 1
		;;
esac
