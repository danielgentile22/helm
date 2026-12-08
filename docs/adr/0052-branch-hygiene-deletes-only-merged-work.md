# Branch hygiene deletes only merged work

Agents and T3 leave merged branches and worktrees behind by the dozen: the policy is a
short-lived branch per worktree, deleted after it merges, and nobody does the deleting. A
`git branch` that lists thirty names hides the two that still hold work. The `branch-hygiene`
routine cleans every repo under `~/Projects` once a week with no one watching, so the rules
for what it may delete have to be ones that cannot lose work. Decided 2026-12-07.

## Decision

`runner/checks/branch_hygiene.py` deletes a local branch, or removes a worktree, only when
everything on it is already in the default branch, and lists everything else for the owner.

- **The repos.** Every folder under `HELM_PROJECTS` (default `~/Projects`) with a `.git`
  folder, one level deep, skipping `archive/` and dot-folders, plus each member of a
  workspace's `repos/` folder. The default branch is origin/HEAD, then `main`, then
  `master`, as capture reads it. A repo with none is read and left alone.
- **Merged.** A branch is merged when its tip is an ancestor of the default branch, local
  or origin's (`git merge-base --is-ancestor`), or when `git cherry` against either finds
  every one of its commits already upstream by patch id: a rebase, or a squash of a single
  commit. A squash of several commits has no matching patch id, so it reads as unmerged
  and is listed, never guessed at.
- **Deleting a branch.** `git branch -d` first. When it refuses, the branch was merged in a
  way `-d` does not see (by patch id, or into the default branch while the checkout is
  elsewhere), and only then is it deleted with `-D`, after checking that its tip is still the
  commit that was judged. `-D` never runs on a branch this routine judged unmerged.
- **Never deleted.** The default branch; the long-lived names `main`, `master`, `develop`,
  `dev`, `staging`, `production` and `prod` whatever the default is, since an environment
  branch is often an ancestor of main between deploys and its local ref is still wanted; and
  a branch checked out in a worktree that stays, including the repo's own checkout.
- **Removing a worktree.** Only a worktree git lists that is not the main one, whose branch
  is merged by the rule above or whose detached HEAD is an ancestor of the default branch,
  whose `git status --porcelain` is empty (an untracked file counts as dirty), which is not
  locked, and whose HEAD and HEAD reflog have not moved in 24 hours. `git worktree remove`,
  never `--force`, then the branch is deleted. `git worktree prune` clears entries whose
  folder is already gone.
- **Nothing remote.** No fetch, no push, no remote branch deleted. A stale origin/HEAD only
  makes the rule stricter.
- **Unmerged work is reported, not judged.** Each repo's unmerged branches, with age, last
  commit, commits ahead and worktree, and the merged worktrees kept dirty or locked, go in
  `Inbox/runs/branch-hygiene/<day>.md` and `status/branch-hygiene.json`. The status says
  `pass` whenever every repo was read: unmerged work is the normal state of a project and
  must not alert every Sunday. A repo that cannot be read is a `fail`, one line per repo.
- `--dry-run` prints what would go and changes and writes nothing.

## Considered options

- **Report only, delete nothing.** Rejected: the list is the problem. A report of forty
  merged branches every week is one nobody reads, and the two unmerged ones drown in it.
- **Treat any branch whose diff is already in main as merged** (a temporary commit of the
  branch's tree on the merge base, checked with `git cherry`). It would catch squashes of
  several commits, but it writes objects into each repo and a near miss reads as unmerged
  anyway. Left out until multi-commit squash merges show up in the report.
- **Remove dirty worktrees whose changes are only ignored or generated files.** Rejected:
  telling build output from work is a judgment, and the cost of a wrong guess is lost work.

## Consequences

- A merged worktree an agent is still using is safe for a day after its last checkout or
  commit, not forever. One left untouched for longer than that, clean and merged, goes.
- A branch whose only copy of some work is a stash is unaffected: stashes are not branches.
- Renaming the default branch (main to trunk) takes effect from origin/HEAD with no change
  here.
