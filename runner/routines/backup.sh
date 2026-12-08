#!/bin/bash
# Routine: backup.
#
# Refreshes a local snapshot of what cannot be rebuilt: the vault (a verified git bundle
# plus a tarball of the working tree, so uncommitted notes survive) and the state worth
# keeping (chat threads, push subscriptions, passkey credentials, the guard's deny list,
# Doorbook's copy of the phone's log with its daily backups, and the service specs registered
# by hand in ~/.helm/services, which no repo holds; their restart history is left out).
#
# It also saves every git repo under ~/Projects that has no remote, since nothing else holds
# a copy: a verified bundle and a tarball of the files git does not ignore, so uncommitted
# work survives and build folders are skipped. Repos are found by looking, never by name.
# Skipped: ~/Projects/archive, hidden folders, node_modules, and any path listed in
# ~/.helm/backup/exclude (one path per line relative to ~/Projects, covering everything under
# it; # starts a comment). The search never enters an excluded path.
#
# The destination is one line in ~/.helm/backup/target, a folder inside a folder that
# already exists on an external volume. The parent is never created.
# launchd runs this daily and whenever any volume mounts. If the volume is absent it does
# nothing and reports `away`, a pass, while the last good backup is under 14 days old. Past
# that it reports `volume absent`, which alerts, and sends one macOS notification until the
# next success. It writes only inside the target folder and
# ~/.helm/backup, never creates the volume path, and is silent on success.

set -u
ENGINE="$(cd "$(dirname "$0")/../.." && pwd)"
# The year-long Claude sign-in from .env, for every headless run this job starts.
. "$ENGINE/runner/claude-token.sh"
# Every exit below writes the status first, so alerts read this run's result (ADR 0039).
trap 'python3 "$ENGINE/runner/alerts.py"' EXIT
VAULT="${HELM_VAULT_ROOT:-$HOME/Vault}"
STATE="${HELM_STATE:-$HOME/.helm}"
HOME_STATE="$STATE/backup"
STATUS="$STATE/status/backup.json"
CONF="$HOME_STATE/target"
LAST="$HOME_STATE/last-success"
REMINDED="$HOME_STATE/reminded"
PROJECTS="$HOME/Projects"
EXCLUDE="$HOME_STATE/exclude"
STALE_S=$((14 * 86400))
MIN_GAP_S=$((12 * 3600))
mkdir -p "$HOME_STATE" "$(dirname "$STATUS")"

now=$(date +%s)
last=$(cat "$LAST" 2>/dev/null || echo 0)
status() { printf '{"ran": "%s", "result": "%s", "last_success": %s}\n' "$(date -u +%FT%TZ)" "$1" "$last" > "$STATUS"; }

[ -s "$CONF" ] || { status "not configured"; exit 0; }
TARGET="$(head -1 "$CONF")"
VOLUME="$(dirname "$TARGET")"  # the existing folder that must be present

# One notification once the last good backup is over 14 days old, whether the drive is
# missing or the backup keeps failing, and none again until a backup succeeds.
remind() {
	if [ $((now - last)) -gt "$STALE_S" ] && [ ! -e "$REMINDED" ]; then
		days=$(( (now - last) / 86400 ))
		osascript -e "display notification \"No backup in $days days: $1\" with title \"helm backup\"" 2>/dev/null
		touch "$REMINDED"
	fi
}

if [ ! -d "$VOLUME" ]; then
	if [ $((now - last)) -le "$STALE_S" ]; then status "away"; exit 0; fi
	remind "plug in the backup drive."
	status "volume absent"
	exit 0
fi

[ $((now - last)) -lt "$MIN_GAP_S" ] && { status "fresh"; exit 0; }

fail() { status "failed: $1"; echo "backup failed: $1" >&2; rm -rf "$TARGET/.incoming"; remind "$1."; exit 1; }
mkdir -p "$TARGET/.incoming" || fail "cannot write $TARGET"
IN="$TARGET/.incoming"

git -C "$VAULT" bundle create "$IN/vault.bundle" --all 2>/dev/null || fail "vault bundle"
git bundle verify "$IN/vault.bundle" >/dev/null 2>&1 || fail "vault bundle does not verify"
tar -czf "$IN/vault-tree.tar.gz" -C "$(dirname "$VAULT")" --exclude "$(basename "$VAULT")/.git" "$(basename "$VAULT")" 2>/dev/null || fail "vault tree"

state=()
for p in threads auth push dashboard-auth guard settings.json doorbook services; do
	[ -e "$STATE/$p" ] && state+=("$p")
done
if [ ${#state[@]} -gt 0 ]; then
	tar -czf "$IN/state.tar.gz" --exclude services/history.json -C "$STATE" "${state[@]}" 2>/dev/null || fail "state"
fi

# Local-only repos. Each lands at repos/<path under ~/Projects>.bundle and -tree.tar.gz.
# Pruned from the search: archive, hidden folders, node_modules, and each excluded path.
prune=(-path "$PROJECTS/archive" -o -name node_modules -o \( -name '.*' ! -name .git \))
if [ -f "$EXCLUDE" ]; then
	while IFS= read -r line || [ -n "$line" ]; do
		line="$(printf '%s' "${line%%#*}" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's#^/*##' -e 's#/*$##')"
		[ -n "$line" ] && prune+=(-o -path "$PROJECTS/$line")
	done < "$EXCLUDE"
fi
repo_failed=()
save_repo() {  # $1 the repo, $2 its path under ~/Projects
	local repo="$1" rel="$2" out="$IN/repos/$2"
	mkdir -p "$(dirname "$out")" || return 1
	# An empty repo has nothing to bundle; its files still go in the tarball. A repo whose refs
	# cannot be listed is not empty: the bundle is tried, and fails.
	local refs
	if ! refs="$(git -C "$repo" for-each-ref --count=1 2>/dev/null)" || [ -n "$refs" ]; then
		git -C "$repo" bundle create "$out.bundle" --all 2>/dev/null || return 1
		git bundle verify "$out.bundle" >/dev/null 2>&1 || return 1
	fi
	# Tracked and untracked files git does not ignore, minus tracked files deleted from disk.
	(cd "$repo" && git ls-files -z --cached --others --exclude-standard) |
		while IFS= read -r -d '' f; do
			if [ -e "$repo/$f" ] || [ -L "$repo/$f" ]; then printf '%s/%s\0' "$(basename "$rel")" "$f"; fi
		done | tar -czf "$out-tree.tar.gz" -C "$(dirname "$repo")" --null -T - 2>/dev/null || return 1
}
if [ -d "$PROJECTS" ]; then
	while IFS= read -r -d '' dotgit; do
		repo="$(dirname "$dotgit")"
		[ "$repo" = "$PROJECTS" ] && continue
		rel="${repo#"$PROJECTS"/}"
		git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || continue
		[ -n "$(git -C "$repo" remote 2>/dev/null)" ] && continue
		if ! save_repo "$repo" "$rel"; then
			repo_failed+=("$rel")
			# Keep the last good copy of a repo that failed this time.
			rm -f "$IN/repos/$rel.bundle" "$IN/repos/$rel-tree.tar.gz"
			mkdir -p "$IN/repos/$(dirname "$rel")"
			for old in "$TARGET/repos/$rel.bundle" "$TARGET/repos/$rel-tree.tar.gz"; do
				[ -e "$old" ] && cp -p "$old" "$IN/repos/$(dirname "$rel")/"
			done
		fi
	done < <(find "$PROJECTS" -mindepth 1 -maxdepth 4 \( "${prune[@]}" \) -prune -o -name .git -prune -print0 2>/dev/null)
fi

# The repos folder is swapped whole, so a repo that gained a remote or was excluded drops out.
# A run that found none leaves the last set in place.
if [ -d "$IN/repos" ]; then
	rm -rf "$TARGET/repos.old"
	if [ -d "$TARGET/repos" ]; then mv "$TARGET/repos" "$TARGET/repos.old" || fail "moving the old repos aside"; fi
	if ! mv "$IN/repos" "$TARGET/repos"; then
		[ -d "$TARGET/repos.old" ] && mv "$TARGET/repos.old" "$TARGET/repos"
		fail "moving repos into place"
	fi
	rm -rf "$TARGET/repos.old"
fi
for f in "$IN"/*; do
	[ -e "$f" ] || continue
	mv -f "$f" "$TARGET/" || fail "moving $(basename "$f") into place"
done
rmdir "$IN"
# The vault and state are in place, but a repo that did not save keeps the run failing, so
# last-success stays put and every trigger retries it.
if [ ${#repo_failed[@]} -gt 0 ]; then
	msg="repo ${repo_failed[*]}"
	status "failed: $msg"
	echo "backup failed: $msg" >&2
	remind "$msg."
	exit 1
fi
last=$now
echo "$now" > "$LAST"
rm -f "$REMINDED"
status "ok"
