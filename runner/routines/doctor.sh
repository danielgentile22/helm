#!/bin/bash
# Routine: doctor.
#
# Runs the skills repo's environment doctor ($HELM_SKILLS_ROOT/scripts/doctor/doctor.sh,
# default ~/Projects/skills) with no one at the keyboard: stdin from /dev/null and no
# terminal. The parsing and the memory of what failed last week are
# runner/checks/check_doctor.py, plain code; no Claude call.
#
# A failing probe is drift in the machine's setup, not a failure of this routine, so the
# status says `flagged` (ADR 0050) with one line per failing probe. Its fingerprint moves
# only when a probe fails that was not failing on the previous run, so a failure that
# persists alerts once. A doctor that is missing or cannot be read says `fail`.
#
# Writes Inbox/runs/doctor/<day>.md in the vault on any run with a FAIL or MANUAL line and
# deletes it on a clean one, then commits that folder, and only it, in the vault. Never
# pushes. Safe to run late and safe to run twice: today's report is overwritten.

set -u
ENGINE="$(cd "$(dirname "$0")/../.." && pwd)"
# The year-long Claude sign-in from .env, for every headless run this job starts.
. "$ENGINE/runner/claude-token.sh"
DAY="$(date +%Y-%m-%d)"
VAULT="${HELM_VAULT_ROOT:-$HOME/Vault}"
REPORT_DIR="$VAULT/Inbox/runs/doctor"
# Alerts read the status written below, after this run has printed its output (ADR 0039).
trap 'python3 "$ENGINE/runner/alerts.py"' EXIT

# Commit the report folder, and only it, as the crash watch does. Never pushed.
commit_report() {
	[ -d "$REPORT_DIR" ] || return 0
	git -C "$VAULT" rev-parse --git-dir >/dev/null 2>&1 || return 0
	git -C "$VAULT" add -A -- "$REPORT_DIR" 2>/dev/null || return 0
	git -C "$VAULT" diff --cached --quiet -- "$REPORT_DIR" && return 0
	git -C "$VAULT" commit -q -m "$1" -- "$REPORT_DIR" >/dev/null 2>&1 || echo "WARN  could not commit ${REPORT_DIR/#$HOME/~}"
}

# macOS ships no timeout(1). perl's alarm is the portable stand-in; the check gives the
# doctor 15 minutes itself, so this only catches the check hanging.
out=$(perl -e 'alarm 1200; exec @ARGV' python3 "$ENGINE/runner/checks/check_doctor.py" --status --day "$DAY" 2>&1)
rc=$?
printf '%s\n' "$out"

# 0 pass, 1 flagged and 2 a doctor that could not run each wrote the status already.
# Anything else is a timeout or a crash before the check could say so.
case "$rc" in
	0 | 1)
		if [ -f "$REPORT_DIR/$DAY.md" ]; then
			commit_report "Record the $DAY doctor run"
		else
			commit_report "Clear the $DAY doctor report"
		fi
		exit 0
		;;
	2) exit 1 ;;
	*)
		python3 "$ENGINE/runner/status.py" doctor fail 1
		exit 1
		;;
esac
