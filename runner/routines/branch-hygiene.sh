#!/bin/bash
# Routine: branch hygiene.
#
# Deletes local branches already merged into the default branch and removes worktrees whose
# branch is merged and whose tree is clean, in every git repo under $HELM_PROJECTS (default
# ~/Projects), skipping archive/ and dot-folders. Unmerged work is never touched: it is
# listed in Inbox/runs/branch-hygiene/<day>.md in the vault, for the owner to decide. The
# work is runner/checks/branch_hygiene.py, plain git; no Claude call. Why it may delete
# unattended, and the exact rules, are ADR 0052.
#
# Unmerged work is not a failure, so the status says `pass` whenever every repo could be
# read, and `fail` with one line per repo that could not.
#
# Safe to run late and safe to run twice: a second run finds nothing merged left to delete
# and overwrites today's report. A run with nothing left to decide deletes today's report.
# It commits the report folder, and only it, in the vault, and never pushes anything.

set -u
ENGINE="$(cd "$(dirname "$0")/../.." && pwd)"
# The year-long Claude sign-in from .env, for every headless run this job starts.
. "$ENGINE/runner/claude-token.sh"
DAY="$(date +%Y-%m-%d)"
VAULT="${HELM_VAULT_ROOT:-$HOME/Vault}"
REPORT_DIR="$VAULT/Inbox/runs/branch-hygiene"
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

# macOS ships no timeout(1). perl's alarm is the portable stand-in; each git call has its
# own minute, and a whole run takes seconds.
out=$(perl -e 'alarm 1200; exec @ARGV' python3 "$ENGINE/runner/checks/branch_hygiene.py" --status --day "$DAY" 2>&1)
rc=$?
printf '%s\n' "$out"

# 0 pass and 2 a repo that could not be read each wrote the status already, and either
# may have written or cleared the report. Anything else is a timeout or a crash.
case "$rc" in
	0 | 2)
		if [ -f "$REPORT_DIR/$DAY.md" ]; then
			commit_report "Record the $DAY branch hygiene"
		else
			commit_report "Clear the $DAY branch hygiene report"
		fi
		[ "$rc" = 0 ] && exit 0 || exit 1
		;;
	*)
		python3 "$ENGINE/runner/status.py" branch-hygiene fail 1 report=null
		exit 1
		;;
esac
