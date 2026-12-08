#!/bin/bash
# Load helm's launchd jobs: one per routine in models.json, then every service in the
# service catalog (runner/services.py: helm-services.toml in helm and in each repo under
# ~/Projects, and ~/.helm/services/*.toml).
#
# The plists are generated rather than committed, because launchd requires absolute
# paths and helm has to move between machines without an edit. What a routine is
# lives in runner/launchd.py, and this script owns its launchctl calls and its file under
# ~/Library/LaunchAgents. Services are installed by runner/services.py, which also removes
# any com.helm.* agent nothing declares.
#
# Run this once per machine, and again after adding a routine or a service or
# changing a schedule in models.json.
#
# A routine paused from the dashboard has its plist in ~/.helm/disabled/ and stays
# paused: this refreshes the parked plist and loads nothing.
#
# Pass --uninstall to unload and remove every job, services included.
#
# Installing runs the engine's fast checks first (scripts/check.sh --fast --part
# guard,engine) and installs nothing when one fails, so a broken routine never reaches
# launchd. Uninstalling runs no checks.

set -eu
ENGINE="$(cd "$(dirname "$0")/.." && pwd)"
AGENTS="$HOME/Library/LaunchAgents"
UID_NUM="$(id -u)"

if [ "${1:-}" != "--uninstall" ]; then
	check_log="$(mktemp "${TMPDIR:-/tmp}/helm-install-check.XXXXXX")"
	if ! "$ENGINE/scripts/check.sh" --fast --part guard,engine >"$check_log" 2>&1; then
		tail -40 "$check_log"
		rm -f "$check_log"
		echo "FAIL  the checks failed, so nothing was installed"
		exit 1
	fi
	tail -1 "$check_log"
	rm -f "$check_log"
fi

# One row per job: label, the program launchd runs, and a plain words description of when.
PLAN="$(python3 "$ENGINE/runner/launchd.py" --list)"

if [ "${1:-}" = "--uninstall" ]; then
	while IFS=$'\t' read -r label _program _when; do
		[ -n "$label" ] || continue
		launchctl bootout "gui/$UID_NUM/$label" 2>/dev/null || true
		rm -f "$AGENTS/$label.plist"
		echo "removed $label"
	done <<-EOF
		$PLAN
	EOF
	python3 "$ENGINE/runner/services.py" uninstall
	exit 0
fi

STATE="${HELM_STATE:-$HOME/.helm}"
DISABLED="$STATE/disabled"
mkdir -p "$AGENTS" "$STATE/logs"

while IFS=$'\t' read -r label program when; do
	[ -n "$label" ] || continue
	plist="$AGENTS/$label.plist"

	if [ ! -x "$program" ]; then
		echo "SKIP  $label: ${program#"$ENGINE"/} is missing or not executable"
		continue
	fi

	# A paused routine (ADR 0038) stays paused: its fresh plist is parked where resume will
	# find it, and nothing is loaded or left in LaunchAgents for the next login to load.
	if [ -f "$DISABLED/$label.plist" ]; then
		python3 "$ENGINE/runner/launchd.py" --plist "$label" > "$DISABLED/$label.plist.tmp"
		mv "$DISABLED/$label.plist.tmp" "$DISABLED/$label.plist"
		launchctl bootout "gui/$UID_NUM/$label" 2>/dev/null || true
		rm -f "$plist"
		echo "paused $label, left unloaded in ${DISABLED/#$HOME/~}"
		continue
	fi

	python3 "$ENGINE/runner/launchd.py" --plist "$label" > "$plist"
	launchctl bootout "gui/$UID_NUM/$label" 2>/dev/null || true
	# A bootstrap right after a bootout fails with error 5 while launchd is still tearing
	# the old job down, so retry for a few seconds before calling it a failure.
	for _ in 1 2 3 4 5 6 7 8; do
		launchctl bootstrap "gui/$UID_NUM" "$plist" 2>/dev/null && break
		sleep 2
	done
	launchctl print "gui/$UID_NUM/$label" >/dev/null 2>&1 || { echo "FAIL  $label did not load"; exit 1; }
	echo "installed $label, $when"
done <<-EOF
	$PLAN
EOF

# Every service, then the removal of any com.helm.* agent that is neither a routine above
# nor a service. A broken spec or a port two services claim is named and skipped, and makes
# this exit 1 once everything else is installed.
services_rc=0
python3 "$ENGINE/runner/services.py" install || services_rc=$?

launchctl list | grep com.helm || true
exit "$services_rc"
