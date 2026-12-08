#!/bin/bash
# Routine: crash watch.
#
# Reads this Mac's crash reports for the last seven days and speaks up only when something
# is actually wrong: a kernel panic, a watchdog reset, an unexpected shutdown, a process
# that crashed five or more times, a crash loop, or a process that newly started crashing.
# The judgement is runner/checks/check_crashes.py, plain code. Claude runs only when it
# flags something, to read the flagged reports' exception and top frames and say in plain
# words what is crashing, how often, the likely cause, and what to try.
#
# A flag is a finding about the Mac, not a failure of this routine, so the status says
# `flagged` (the card turns red and the alert pushes, but no fix session starts) and only a
# broken run says `fail`. On a clean week it deletes today's report and writes nothing but
# its status and its ledger.
#
# Safe to run late and safe to run twice: the window ends whenever it runs, today's report
# is overwritten, and the ledger of crashes seen is keyed by each report's incident id.

set -u
ENGINE="$(cd "$(dirname "$0")/../.." && pwd)"
# The year-long Claude sign-in from .env, for every headless run this job starts.
. "$ENGINE/runner/claude-token.sh"
DAY="$(date +%Y-%m-%d)"
VAULT="${HELM_VAULT_ROOT:-$HOME/Vault}"
STATE="${HELM_STATE:-$HOME/.helm}"
REPORT_DIR="$VAULT/Inbox/runs/crash-watch"
REPORT="$REPORT_DIR/$DAY.md"
HISTORY="$STATE/crash-watch/seen.json"
EVIDENCE="$(mktemp "${TMPDIR:-/tmp}/crash-watch.XXXXXX")" || exit 1
# Alerts read the status written below, after this run has printed its output, so a
# fix session's log tail includes this run (ADR 0039, ADR 0041).
trap 'rm -f "$EVIDENCE" "$EVIDENCE.err"; python3 "$ENGINE/runner/alerts.py"' EXIT
mkdir -p "$REPORT_DIR" "$STATE/status" "$(dirname "$HISTORY")"

# The folders to read. Tests point this at fixtures; the default is the check's own.
dirs=()
IFS=: read -r -a parts <<<"${HELM_CRASH_DIRS:-}"
for d in ${parts[@]+"${parts[@]}"}; do [ -n "$d" ] && dirs+=(--dir "$d"); done

# Commit the report folder, and only it, as the integrity check does. Never pushed.
commit_report() {
	git -C "$VAULT" rev-parse --git-dir >/dev/null 2>&1 || return 0
	git -C "$VAULT" add -A -- "$REPORT_DIR" 2>/dev/null || return 0
	git -C "$VAULT" diff --cached --quiet -- "$REPORT_DIR" && return 0
	git -C "$VAULT" commit -q -m "$1" -- "$REPORT_DIR" >/dev/null 2>&1 || echo "WARN  could not commit ${REPORT_DIR/#$HOME/~}"
}

out=$(python3 "$ENGINE/runner/checks/check_crashes.py" --history "$HISTORY" --evidence "$EVIDENCE" ${dirs[@]+"${dirs[@]}"} 2>&1)
rc=$?
flags=$(printf '%s\n' "$out" | grep -c '^FLAG')

if [ "$rc" = 0 ]; then
	python3 "$ENGINE/runner/status.py" crash-watch pass 0 report=null
	rm -f "$REPORT"
	commit_report "Clear the $DAY crash watch report"
	printf '%s\n' "$out" | grep '^PASS'
	exit 0
fi

if [ "$rc" != 1 ] || [ "$flags" = 0 ]; then
	# The check itself broke. That is this routine's failure, and a fix session's to mend.
	python3 "$ENGINE/runner/status.py" crash-watch fail 1 report=null
	printf '%s\n' "$out"
	exit 1
fi

model=$(python3 -c "import json;d=json.load(open('$ENGINE/models.json'));print(d['routines']['crash-watch']['model'])")
effort=$(python3 -c "import json;d=json.load(open('$ENGINE/models.json'));print(d['routines']['crash-watch']['effort'])")

{
	echo "---"
	echo "type: reference"
	echo "title: Crash watch $DAY"
	echo "updated: $DAY"
	echo "tags: [helm, crash-watch, routine]"
	echo "---"
	echo "# Crash watch: $DAY"
	echo
	echo "$flags flagged in the seven days to $DAY. What the check found, then what it means."
	echo
	echo '```'
	printf '%s\n' "$out"
	echo '```'
	echo
	echo "## What it means"
	echo
} > "$REPORT"

prompt="helm's weekly crash watch read this Mac's crash reports for the last seven days and
flagged the processes below. The check's summary:

$out

The newest report of each distinct crash, with its exception and the crashed thread's top
frames:

$(cat "$EVIDENCE")

Write the body of a short report for the Mac's owner, who is technical but not a macOS
internals expert. One short paragraph per flagged process, starting with its name in bold:
what the process is in plain words, how often it crashed and whether in bursts, the likely
cause read from the exception and frames, and one to three concrete things to try (for
example a setting to reset, a cache or file to remove, an app to update, or filing a
Feedback Assistant report with Apple when it is an operating system bug with nothing to
fix locally). Say plainly when several processes share one cause. Be specific and terse.
No preamble, no headings."

# Only the answer goes in the report. claude prints notices (a sign-in about to expire) on
# stderr, which belongs in the log, or in the report only when the call failed.
if answer=$(cd "$ENGINE" && HELM_NO_SESSION_NOTE=1 claude -p "$prompt" --model "$model" --effort "$effort" --tools "" 2>"$EVIDENCE.err"); then
	printf '%s\n' "$answer" >> "$REPORT"
	cat "$EVIDENCE.err" >&2
else
	printf 'Claude could not write the explanation this run:\n\n```\n%s\n%s\n```\n' "$answer" "$(cat "$EVIDENCE.err")" >> "$REPORT"
fi

python3 "$ENGINE/runner/status.py" crash-watch flagged "$flags" "report=${REPORT/#$HOME/~}"
commit_report "Record the $DAY crash watch"
echo "FLAGGED  $flags, report written to ${REPORT/#$HOME/~}"
exit 0
