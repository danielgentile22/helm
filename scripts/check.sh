#!/bin/bash
# The one check, here, in CI and in the pre-push hook. Runs every stage even after a failure,
# exits 1 if any failed, and ends with one PASS or FAIL line so a piped `| tail` still shows
# the verdict.
#
#   scripts/check.sh                     full tier, every part this machine can run
#   scripts/check.sh --fast              quick tier (pre-push, dashboard build): test modules
#                                        in parallel, no production build, no iOS
#   scripts/check.sh --part engine       one part; repeat --part (or use commas) for several
#
# Parts:
#   guard      the personal data guard's own tests
#   engine     the Python suites under runner/, runner/producers and runner/jobs
#   dashboard  the dashboard: svelte-check, the node tests and the server's Python suite,
#              plus a production build into a throwaway folder in the full tier
#   ios        the iPhone app and its widget, through the shared iOS check stage (macOS)
# With no --part: guard, engine and dashboard, and ios too in the full tier on a Mac with Xcode.
#
# The Python suites run with HELM_STATE, HELM_VAULT_ROOT and HELM_PROJECTS in a temporary
# folder, so a check never reads or writes the real state, vault or repos.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
# A hook exports git's repository variables, and a push from a linked worktree sets
# GIT_DIR. Tests that build throwaway repos would inherit it and write into this one:
# on 2026-12-07 a pre-push run set core.bare and a fake user in helm's own config.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX \
	GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_QUARANTINE_PATH
# A fix session helm starts runs with HELM_NO_SESSION_NOTE=1, which turns the session note
# hook off and would fail its own tests in every check that session runs.
unset HELM_NO_SESSION_NOTE

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; }

fast=0
parts=()
while [ $# -gt 0 ]; do
	case $1 in
		--fast) fast=1 ;;
		--full) fast=0 ;;
		--part) [ $# -ge 2 ] || { usage >&2; exit 2; }; shift
			IFS=, read -r -a more <<<"$1"; parts+=("${more[@]}") ;;
		--part=*) IFS=, read -r -a more <<<"${1#--part=}"; parts+=("${more[@]}") ;;
		-h|--help) usage; exit 0 ;;
		*) echo "check.sh: unknown argument $1" >&2; usage >&2; exit 2 ;;
	esac
	shift
done
if [ ${#parts[@]} -eq 0 ]; then
	parts=(guard engine dashboard)
	if [ $fast = 0 ] && [ "$(uname)" = Darwin ] && command -v xcodebuild >/dev/null 2>&1; then
		parts+=(ios)
	fi
fi
for part in "${parts[@]}"; do
	case $part in guard|engine|dashboard|ios) ;; *) echo "check.sh: unknown part $part" >&2; exit 2 ;; esac
done
wants() { local p; for p in "${parts[@]}"; do [ "$p" = "$1" ] && return 0; done; return 1; }
tier=full; [ $fast = 1 ] && tier=fast

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export HELM_STATE="$scratch/state" HELM_VAULT_ROOT="$scratch/vault" HELM_PROJECTS="$scratch/projects"

failed=()
stage() {
	local name=$1 start=$SECONDS; shift
	echo "== $name: $*"
	if "$@"; then echo "== $name: ok ($((SECONDS - start))s)"
	else echo "== $name: failed ($((SECONDS - start))s)"; failed+=("$name"); fi
}

# The full tier: one discover per suite, the way a person runs it.
unittest_suite() { python3 -m unittest discover -s "$1" -p 'test_*.py'; }

# The fast tier: one process per test module, all at once, each printing only if it fails.
# Every test makes its own temporary folders; each module gets its own state and vault too.
parallel_unittest() {
	local dir=$1 logs pids=() names=() f i status=0
	logs=$(mktemp -d "$scratch/logs.XXXXXX")
	for f in "$dir"/test_*.py; do
		f=$(basename "$f" .py)
		(cd "$dir" && HELM_STATE="$logs/$f.state" HELM_VAULT_ROOT="$logs/$f.vault" \
			python3 -m unittest "$f") >"$logs/$f.log" 2>&1 &
		pids+=($!); names+=("$f")
	done
	for i in "${!pids[@]}"; do
		if ! wait "${pids[$i]}"; then
			echo "-- ${names[$i]} failed:"; tail -40 "$logs/${names[$i]}.log"; status=1
		fi
	done
	return $status
}

python_suite() { if [ $fast = 1 ]; then parallel_unittest "$1"; else unittest_suite "$1"; fi; }

# node_modules is installed from the lock file when it is missing (a fresh clone, or CI).
npm_ready() { [ -d dashboard/node_modules ] || npm --prefix dashboard ci --no-audit --no-fund; }
dashboard_types() { npm_ready && npm --prefix dashboard run --silent check; }
dashboard_node() { npm_ready && npm --prefix dashboard test --silent; }
# The production build, into a throwaway folder so the dist/ the server is serving is untouched.
dashboard_build() { npm_ready && (cd dashboard && npx --no-install vite build --logLevel warn --outDir "$scratch/dist" --emptyOutDir); }

# The shared iOS check stage (~/Projects/skills/scripts/ios/ADOPTION.md), set up by
# ios/ios.conf: preflight, xcodegen, then build-for-testing and the tests on the pinned
# simulator. --fast passes through and skips UI test targets.
ios_check() {
	local shared="$HOME/Projects/skills/scripts/ios/check.sh" args=()
	[ -x "$shared" ] || { echo "the shared iOS check is not at $shared (clone the skills repo)"; return 1; }
	[ $fast = 1 ] && args=(--fast)
	(cd ios && "$shared" ${args[@]+"${args[@]}"})
}

start=$SECONDS
if wants guard; then stage guard .githooks/test-guard.sh; fi
if wants engine; then
	stage runner python_suite runner
	stage producers python_suite runner/producers
	stage jobs python_suite runner/jobs
fi
if wants dashboard; then
	stage dashboard-types dashboard_types
	stage dashboard-node dashboard_node
	stage dashboard-server python_suite dashboard/server
	if [ $fast = 0 ]; then stage dashboard-build dashboard_build; fi
fi
if wants ios; then stage ios ios_check; fi

took="$((SECONDS - start))s"
if [ ${#failed[@]} -eq 0 ]; then
	echo "PASS: $tier tier, ${parts[*]} ($took)"
else
	echo "FAIL: ${failed[*]} ($tier tier, ${parts[*]}, $took)"
	exit 1
fi
