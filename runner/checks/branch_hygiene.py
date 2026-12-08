#!/usr/bin/env python3
"""Branch hygiene: delete merged branches and clean merged worktrees, list everything else.

    python3 runner/checks/branch_hygiene.py --dry-run   what it would delete, nothing changed
    python3 runner/checks/branch_hygiene.py             delete, then print what it did
    python3 runner/checks/branch_hygiene.py --status    the same, plus the vault report and
                                                        status/branch-hygiene.json

The repos are every folder under `HELM_PROJECTS` (default `~/Projects`) with a `.git`
folder, one level deep, skipping `archive/` and dot-folders, plus the member repos of a
workspace (`<folder>/repos/<member>`). The default branch is origin/HEAD, then `main`, then
`master`, as capture reads it.

The safety rules, and why they are enough, are ADR 0052. In short, a branch is merged when
its tip is an ancestor of the default branch (local or origin's), or when `git cherry` finds
every one of its commits already upstream (a rebase or a one-commit squash merge). Only a
merged branch is deleted, and only a worktree whose branch is merged (or whose detached HEAD
is an ancestor of the default branch) and whose `git status --porcelain` is empty is removed,
with `git worktree remove` and never `--force`. The default branch, the long-lived names in
PROTECTED, and a branch checked out in a worktree that stays are never deleted. Nothing is
fetched or pushed.

Unmerged work is never touched: it is listed per repo with its age, last commit subject,
commits ahead and worktree, and so are worktrees kept because they are dirty. That list is
the owner's to decide, so it goes in `Inbox/runs/branch-hygiene/<day>.md`; with nothing left
to decide, today's report is deleted. Unmerged work is not a failure and does not alert: the
status says `pass` whenever every repo could be read, and `fail` with one line per repo that
could not.

Exit 0 on a pass, 2 when a repo could not be read.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROUTINE = "branch-hygiene"
SKIP = {"archive"}
# Long-lived branch names, never deleted even when merged: an environment branch like
# `staging` is often an ancestor of main between deploys, and its local ref is wanted.
PROTECTED = {"main", "master", "develop", "dev", "staging", "production", "prod"}
GIT_TIMEOUT_S = 60
RECENT = timedelta(hours=24)  # a worktree used this recently is kept, even merged and clean
MAX_LINE = 400


def projects_root() -> Path:
    return Path(os.environ.get("HELM_PROJECTS") or Path.home() / "Projects").expanduser()


def vault_root() -> Path:
    return Path(os.environ.get("HELM_VAULT_ROOT") or Path.home() / "Vault").expanduser()


def state_root() -> Path:
    return Path(os.environ.get("HELM_STATE") or Path.home() / ".helm").expanduser()


def tilde(path: Path | str) -> str:
    p = Path(path)
    try:
        return f"~/{p.relative_to(Path.home())}"
    except ValueError:
        return str(p)


class GitError(Exception):
    pass


def git(repo: Path, *args: str, ok: tuple[int, ...] = (0,)) -> str:
    try:
        r = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True,
                           timeout=GIT_TIMEOUT_S, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired as e:
        raise GitError(f"git {args[0]} took over {GIT_TIMEOUT_S}s") from e
    except OSError as e:
        raise GitError(f"git is not runnable ({e})") from e
    if r.returncode not in ok:
        detail = (r.stderr.strip() or r.stdout.strip() or f"exit {r.returncode}").splitlines()[-1]
        raise GitError(f"git {' '.join(args[:2])}: {detail}")
    return r.stdout


def succeeds(repo: Path, *args: str) -> bool:
    try:
        git(repo, *args)
    except GitError:
        return False
    return True


# --- Finding the repos ----------------------------------------------------------------------

def is_workspace(path: Path) -> bool:
    """As capture's repos source: no git at the root, and a `repos/` folder of git repos."""
    if (path / ".git").exists():
        return False
    members = path / "repos"
    return members.is_dir() and any((p / ".git").is_dir() for p in members.iterdir() if p.is_dir())


def find_repos(root: Path) -> list[tuple[str, Path]]:
    """(key, path) per repo, in name order. A folder whose `.git` is a file (a linked worktree
    or a submodule checkout) is not a repo of its own here."""
    found = []
    for p in sorted(root.iterdir()):
        if not p.is_dir() or p.name in SKIP or p.name.startswith("."):
            continue
        if (p / ".git").is_dir():
            found.append((p.name, p))
        elif is_workspace(p):
            for m in sorted((p / "repos").iterdir()):
                if m.is_dir() and not m.name.startswith(".") and (m / ".git").is_dir():
                    found.append((f"{p.name}/{m.name}", m))
    return found


# --- Reading one repo -----------------------------------------------------------------------

def default_branch(repo: Path) -> tuple[str | None, list[str]]:
    """(name, the refs that count as the default branch). origin/HEAD first, then main, then
    master; both the local branch and origin's count, since a branch merged into either has
    its commits kept by a ref that stays."""
    head = git(repo, "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD", ok=(0, 1)).strip()
    prefix = "refs/remotes/origin/"
    name = head[len(prefix):] if head.startswith(prefix) else None
    if name is None:
        for candidate in ("main", "master"):
            if succeeds(repo, "rev-parse", "--verify", "--quiet", f"refs/heads/{candidate}"):
                name = candidate
                break
    if name is None:
        return None, []
    refs = [r for r in (f"refs/heads/{name}", f"refs/remotes/origin/{name}")
            if succeeds(repo, "rev-parse", "--verify", "--quiet", r)]
    return name, refs


@dataclass
class Worktree:
    path: Path
    head: str | None = None
    branch: str | None = None  # short name, None when detached
    main: bool = False
    bare: bool = False
    locked: bool = False
    prunable: bool = False


def worktrees(repo: Path) -> list[Worktree]:
    out: list[Worktree] = []
    for block in git(repo, "worktree", "list", "--porcelain").split("\n\n"):
        wt = None
        for line in block.splitlines():
            key, _, value = line.partition(" ")
            if key == "worktree":
                wt = Worktree(Path(value), main=not out)
                out.append(wt)
            elif wt is None:
                continue
            elif key == "HEAD":
                wt.head = value
            elif key == "branch":
                wt.branch = value.removeprefix("refs/heads/")
            elif key == "bare":
                wt.bare = True
            elif key == "locked":
                wt.locked = True
            elif key == "prunable":
                wt.prunable = True
    return out


@dataclass(frozen=True)
class Branch:
    name: str
    sha: str
    stamp: int
    subject: str


def branches(repo: Path) -> list[Branch]:
    out = []
    fmt = "%(refname:short)%00%(objectname)%00%(committerdate:unix)%00%(subject)"
    for line in git(repo, "for-each-ref", f"--format={fmt}", "refs/heads").splitlines():
        parts = line.split("\0")
        if len(parts) == 4:
            out.append(Branch(parts[0], parts[1], int(parts[2] or 0), parts[3]))
    return out


def merged_how(repo: Path, tip: str, targets: list[str]) -> str | None:
    """`ancestor` when the tip is in a default ref's history, `cherry` when every commit on it
    is already upstream by patch id, else None (unmerged)."""
    for target in targets:
        if succeeds(repo, "merge-base", "--is-ancestor", tip, target):
            return "ancestor"
    for target in targets:
        lines = git(repo, "cherry", target, tip).splitlines()
        if lines and all(line.startswith("-") for line in lines):
            return "cherry"
    return None


def is_clean(path: Path) -> bool:
    """No staged, modified or untracked file. Ignored files do not count. No optional locks,
    so the check never rewrites the worktree's index."""
    return git(path, "--no-optional-locks", "status", "--porcelain").strip() == ""


def recently_used(path: Path, now: datetime) -> bool:
    """A checkout or commit in the worktree within RECENT, read from the mtimes of its HEAD
    and HEAD reflog. A worktree made this morning on a branch with no commits yet is merged
    by ancestry and clean, and an agent may be about to work in it."""
    gitdir = Path(git(path, "rev-parse", "--absolute-git-dir").strip())
    stamps = []
    for f in (gitdir / "HEAD", gitdir / "logs" / "HEAD"):
        try:
            stamps.append(f.stat().st_mtime)
        except OSError:
            continue
    return bool(stamps) and now.timestamp() - max(stamps) < RECENT.total_seconds()


# --- One repo, acted on ---------------------------------------------------------------------

@dataclass
class RepoResult:
    path: str
    default_branch: str | None
    deleted: list[str] = field(default_factory=list)
    removed_worktrees: list[str] = field(default_factory=list)
    unmerged: list[dict] = field(default_factory=list)
    kept_worktrees: list[dict] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)  # an action git refused; the rest still ran

    def to_json(self) -> dict:
        return {"path": self.path, "default_branch": self.default_branch, "deleted": self.deleted,
                "removed_worktrees": self.removed_worktrees, "unmerged": self.unmerged,
                "kept_worktrees": self.kept_worktrees}


def delete_branch(repo: Path, b: Branch) -> None:
    try:
        git(repo, "branch", "-d", b.name)
        return
    except GitError:
        pass
    # `git branch -d` judges against HEAD or the branch's upstream, and refuses here because
    # the merge was not by ancestry from those: a squash or rebase merge whose every commit
    # `git cherry` found already upstream, or a tip in the default branch while HEAD is
    # elsewhere. Either way the work is in the default branch, which is this routine's rule
    # (ADR 0052), so it is force-deleted, and only if the tip is still the one judged.
    if git(repo, "rev-parse", f"refs/heads/{b.name}").strip() != b.sha:
        raise GitError(f"{b.name} moved while it was being judged")
    git(repo, "branch", "-D", b.name)


def removable(wt: Worktree, now: datetime) -> str | None:
    """None when a merged worktree may go, else the reason it stays."""
    if wt.locked:
        return "locked"
    if not is_clean(wt.path):
        return "dirty"
    if recently_used(wt.path, now):
        return "recent"
    return None


def clean_repo(repo: Path, result: RepoResult, dry_run: bool, now: datetime) -> None:
    """Fills `result`. Raises GitError when the repo cannot be read; an action git refuses
    is recorded in `result.errors` and the rest still run."""
    if not dry_run:
        git(repo, "worktree", "prune")
    name, targets = default_branch(repo)
    result.default_branch = name
    if not name or not targets:
        return  # no default branch to judge against, so nothing counts as merged

    trees = [w for w in worktrees(repo) if not w.bare and not w.prunable and w.path.exists()]
    checked_out = {w.branch: w for w in trees if w.branch}
    primary = targets[-1]  # origin's when there is one, the published history
    for b in branches(repo):
        if b.name == name or b.name in PROTECTED:
            continue
        wt = checked_out.get(b.name)
        how = merged_how(repo, b.sha, targets)
        if how is None:
            ahead = int(git(repo, "rev-list", "--count", f"{primary}..{b.sha}").strip() or 0)
            age = max(0, int((now.timestamp() - b.stamp) // 86400))
            result.unmerged.append({"branch": b.name, "age_days": age, "subject": b.subject, "ahead": ahead,
                                    "worktree": tilde(wt.path) if wt else None})
            if wt and not wt.main:
                result.kept_worktrees.append({"path": tilde(wt.path), "branch": b.name, "reason": "unmerged"})
            continue
        if wt and wt.main:
            continue  # the repo's own checkout stays on it, so the branch stays too
        try:
            if wt:
                reason = removable(wt, now)
                if reason:
                    result.kept_worktrees.append({"path": tilde(wt.path), "branch": b.name, "reason": reason})
                    continue
                if not dry_run:
                    git(repo, "worktree", "remove", str(wt.path))
                result.removed_worktrees.append(tilde(wt.path))
            if not dry_run:
                delete_branch(repo, b)
            result.deleted.append(b.name)
        except GitError as e:
            result.errors.append(str(e))

    for wt in trees:
        if wt.main or wt.branch:
            continue
        # A detached worktree: removable when its HEAD is already in the default branch.
        merged = wt.head is not None and any(
            succeeds(repo, "merge-base", "--is-ancestor", wt.head, t) for t in targets)
        try:
            reason = removable(wt, now) if merged else "unmerged"
            if reason:
                result.kept_worktrees.append({"path": tilde(wt.path), "branch": None, "reason": reason})
                continue
            if not dry_run:
                git(repo, "worktree", "remove", str(wt.path))
            result.removed_worktrees.append(tilde(wt.path))
        except GitError as e:
            result.errors.append(str(e))


# --- The run --------------------------------------------------------------------------------

def run(root: Path, dry_run: bool, now: datetime) -> tuple[dict[str, RepoResult], list[str]]:
    results: dict[str, RepoResult] = {}
    problems: list[str] = []
    for key, path in find_repos(root):
        results[key] = RepoResult(tilde(path), None)
        try:
            clean_repo(path, results[key], dry_run, now)
        except GitError as e:
            problems.append(f"{key}: could not read: {e}"[:MAX_LINE])
        problems += [f"{key}: {e}"[:MAX_LINE] for e in results[key].errors]
    return results, problems


def left_to_decide(results: dict[str, RepoResult]) -> bool:
    """Unmerged work, or a merged worktree kept for a reason only the owner can clear. One
    kept because it was used today is next week's to judge, not the owner's."""
    return any(r.unmerged or any(k["reason"] != "recent" for k in r.kept_worktrees) for r in results.values())


def cell(text: str) -> str:
    return text.replace("|", "\\|").replace("\n", " ")


def report_text(day: str, results: dict[str, RepoResult]) -> str:
    deleted = sum(len(r.deleted) for r in results.values())
    removed = sum(len(r.removed_worktrees) for r in results.values())
    out = ["---", "type: reference", f"title: Branch hygiene {day}", f"updated: {day}",
           "tags: [helm, branch-hygiene, routine]", "---", f"# Branch hygiene: {day}", "",
           f"Deleted {deleted} merged branch{'' if deleted == 1 else 'es'} and removed {removed} "
           f"worktree{'' if removed == 1 else 's'} across {len(results)} repos. What is below is unmerged "
           "or dirty, left for you to decide.", ""]
    acted = {k: r for k, r in results.items() if r.deleted or r.removed_worktrees}
    if acted:
        out += ["## Deleted", ""]
        for key, r in acted.items():
            parts = []
            if r.deleted:
                parts.append(", ".join(f"`{b}`" for b in r.deleted))
            if r.removed_worktrees:
                parts.append("worktrees " + ", ".join(f"`{w}`" for w in r.removed_worktrees))
            out.append(f"- **{key}**: " + "; ".join(parts))
        out.append("")
    out += ["## Left to decide", ""]
    for key, r in results.items():
        if not (r.unmerged or r.kept_worktrees):
            continue
        out += [f"### {key}", ""]
        if r.unmerged:
            out += [f"Against `{r.default_branch}`.", "",
                    "| Branch | Age | Ahead | Last commit | Worktree |", "|---|---|---|---|---|"]
            for u in sorted(r.unmerged, key=lambda u: u["age_days"]):
                out.append(f"| `{cell(u['branch'])}` | {u['age_days']}d | {u['ahead']} | {cell(u['subject'])} | "
                           f"{'`' + u['worktree'] + '`' if u['worktree'] else ''} |")
            out.append("")
        dirty = [k for k in r.kept_worktrees if k["reason"] != "unmerged"]
        if dirty:
            out += ["Worktrees kept although merged:", ""]
            out += [f"- `{k['path']}` ({k['branch'] or 'detached'}): {k['reason']}" for k in dirty]
            out.append("")
    return "\n".join(out)


def write_status(result: str, failures: int, extra: dict, state: Path) -> None:
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    import status
    status.write(ROUTINE, result, failures, extra, state=state)


def main(argv: list[str] | None = None, now: datetime | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--dry-run", action="store_true", help="print what would go, change nothing, write nothing")
    ap.add_argument("--status", action="store_true", help="write the vault report and status/branch-hygiene.json")
    ap.add_argument("--day", help="the report's day, YYYY-MM-DD (default: today, local time)")
    args = ap.parse_args(argv)
    now = now or datetime.now(timezone.utc)
    day = args.day or datetime.now().astimezone().strftime("%Y-%m-%d")
    root = projects_root()

    try:
        results, problems = run(root, args.dry_run, now)
    except OSError as e:
        results, problems = {}, [f"could not list {tilde(root)}: {e}"[:MAX_LINE]]

    would = "WOULD " if args.dry_run else ""
    for key, r in results.items():
        for b in r.deleted:
            print(f"{would}DELETE  {key}: {b}")
        for w in r.removed_worktrees:
            print(f"{would}REMOVE  {key}: worktree {w}")
    for p in problems:
        print(f"ERROR {p}")
    deleted = sum(len(r.deleted) for r in results.values())
    removed = sum(len(r.removed_worktrees) for r in results.values())
    unmerged = sum(len(r.unmerged) for r in results.values())
    kept = sum(1 for r in results.values() for k in r.kept_worktrees if k["reason"] != "unmerged")
    summary = (f"{len(results)} repos: {'would delete' if args.dry_run else 'deleted'} {deleted} branches, "
               f"{'would remove' if args.dry_run else 'removed'} {removed} worktrees; {unmerged} unmerged "
               f"branches and {kept} kept worktrees left to decide")

    report_rel = f"Inbox/runs/branch-hygiene/{day}.md"
    if args.status and not args.dry_run:
        report = vault_root() / report_rel
        if left_to_decide(results):
            report.parent.mkdir(parents=True, exist_ok=True)
            report.write_text(report_text(day, results))
            summary += f", report written to {tilde(report)}"
        else:
            report.unlink(missing_ok=True)
        write_status("fail" if problems else "pass", len(problems),
                     {"problems": problems, "report": report_rel if left_to_decide(results) else None,
                      "repos": {k: r.to_json() for k, r in results.items()}}, state_root())

    print(f"{'FAIL' if problems else 'PASS'}  {'dry run, ' if args.dry_run else ''}{summary}")
    return 2 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
