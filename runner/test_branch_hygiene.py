"""Branch hygiene, run for real against git repos built in a temporary projects folder.

Each test builds what its case needs: a repo `compiler` with branches merged in each way git
knows, unmerged work, and worktrees clean, dirty and detached. Worktrees are made to look a
few days old by moving the mtimes of their HEAD files back, since one used in the last day is
kept on purpose. The git environment ignores the machine's own git config."""
from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
ENGINE = HERE.parent
sys.path.insert(0, str(HERE / "checks"))

import branch_hygiene  # noqa: E402

GIT_ENV = {"GIT_AUTHOR_NAME": "Jordan", "GIT_AUTHOR_EMAIL": "jordan@example.com",
           "GIT_COMMITTER_NAME": "Jordan", "GIT_COMMITTER_EMAIL": "jordan@example.com",
           "GIT_CONFIG_NOSYSTEM": "1"}


class Base(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.projects, self.vault, self.state, self.trees = (
            self.root / n for n in ("Projects", "vault", "state", "worktrees"))
        for p in (self.projects, self.vault, self.trees):
            p.mkdir()
        gitconfig = self.root / "gitconfig"
        gitconfig.write_text("[init]\n\tdefaultBranch = main\n")
        self.env = {**GIT_ENV, "GIT_CONFIG_GLOBAL": str(gitconfig), "HELM_PROJECTS": str(self.projects),
                    "HELM_VAULT_ROOT": str(self.vault), "HELM_STATE": str(self.state)}
        patch = mock.patch.dict(os.environ, self.env)
        patch.start()
        self.addCleanup(patch.stop)
        self.day = "2026-12-06"

    # --- building repos ---

    def git(self, repo: Path, *argv: str) -> str:
        return subprocess.run(["git", "-C", str(repo), *argv], check=True, capture_output=True, text=True).stdout

    def repo(self, name: str) -> Path:
        path = self.projects / name
        path.mkdir(parents=True)
        self.git(path, "init", "-q", "-b", "main")
        self.commit(path, "README.md", "Compiler\n", "Start")
        return path

    def commit(self, repo: Path, file: str, text: str, subject: str) -> str:
        (repo / file).parent.mkdir(parents=True, exist_ok=True)
        (repo / file).write_text(text)
        self.git(repo, "add", file)
        self.git(repo, "commit", "-qm", subject)
        return self.git(repo, "rev-parse", "HEAD").strip()

    def branch_with(self, repo: Path, branch: str, file: str, subject: str) -> None:
        self.git(repo, "switch", "-q", "-c", branch, "main")
        self.commit(repo, file, f"{branch}\n", subject)
        self.git(repo, "switch", "-q", "main")

    def worktree(self, repo: Path, name: str, *args: str) -> Path:
        path = self.trees / name
        self.git(repo, "worktree", "add", "-q", str(path), *args)
        return path

    def age(self, worktree: Path, days: int = 3) -> None:
        gitdir = Path(self.git(worktree, "rev-parse", "--absolute-git-dir").strip())
        then = time.time() - days * 86400
        for f in (gitdir / "HEAD", gitdir / "logs" / "HEAD"):
            if f.exists():
                os.utime(f, (then, then))

    def branches(self, repo: Path) -> set[str]:
        return set(self.git(repo, "for-each-ref", "--format=%(refname:short)", "refs/heads").split())

    def worktree_paths(self, repo: Path) -> set[str]:
        return {line.split(" ", 1)[1] for line in self.git(repo, "worktree", "list", "--porcelain").splitlines()
                if line.startswith("worktree ")}

    # --- running ---

    def run_hygiene(self, *args: str) -> tuple[int, str]:
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = branch_hygiene.main(["--day", self.day, *args])
        return rc, buf.getvalue()

    def status(self) -> dict:
        return json.loads((self.state / "status" / "branch-hygiene.json").read_text())

    def report(self) -> Path:
        return self.vault / "Inbox" / "runs" / "branch-hygiene" / f"{self.day}.md"


class BranchesTest(Base):
    def setUp(self) -> None:
        super().setUp()
        r = self.compiler = self.repo("compiler")
        # Merged with a merge commit: an ancestor of main.
        self.branch_with(r, "merged", "a.txt", "Add a")
        self.git(r, "merge", "-q", "--no-ff", "-m", "Merge a", "merged")
        # Rebased or squashed onto main as one commit with the same patch: `git cherry` says upstream.
        self.branch_with(r, "squashed", "b.txt", "Add b")
        self.git(r, "cherry-pick", "squashed")
        # Unmerged work.
        self.branch_with(r, "wip", "c.txt", "Try the Lisbon itinerary")
        # An old master and an environment branch, merged, which are still never deleted.
        self.git(r, "branch", "master", "HEAD~1")
        self.git(r, "branch", "staging", "main")

    def test_merged_and_squash_merged_go_unmerged_and_protected_stay(self) -> None:
        rc, out = self.run_hygiene("--status")
        self.assertEqual(rc, 0, out)
        self.assertEqual(self.branches(self.compiler), {"main", "master", "staging", "wip"})
        self.assertIn("DELETE  compiler: merged\n", out)
        self.assertIn("DELETE  compiler: squashed\n", out)
        s = self.status()
        self.assertEqual((s["routine"], s["result"], s["failures"], s["problems"]),
                         ("branch-hygiene", "pass", 0, []))
        repo = s["repos"]["compiler"]
        self.assertEqual(repo["default_branch"], "main")
        self.assertEqual(sorted(repo["deleted"]), ["merged", "squashed"])
        [u] = repo["unmerged"]
        self.assertEqual((u["branch"], u["age_days"], u["subject"], u["ahead"], u["worktree"]),
                         ("wip", 0, "Try the Lisbon itinerary", 1, None))
        self.assertEqual(repo["kept_worktrees"], [])
        self.assertEqual(repo["removed_worktrees"], [])

    def test_the_checked_out_branch_is_never_deleted(self) -> None:
        self.git(self.compiler, "branch", "topic", "main")
        self.git(self.compiler, "switch", "-q", "topic")
        self.run_hygiene("--status")
        self.assertIn("topic", self.branches(self.compiler))
        self.assertIn("main", self.branches(self.compiler))
        self.assertNotIn("topic", self.status()["repos"]["compiler"]["deleted"])

    def test_a_dry_run_changes_and_writes_nothing(self) -> None:
        clean = self.worktree(self.compiler, "clean", "-b", "done", "main")
        self.age(clean)
        before = (self.branches(self.compiler), self.worktree_paths(self.compiler))
        rc, out = self.run_hygiene("--dry-run", "--status")
        self.assertEqual(rc, 0, out)
        self.assertEqual((self.branches(self.compiler), self.worktree_paths(self.compiler)), before)
        self.assertIn("WOULD DELETE  compiler: merged\n", out)
        self.assertIn(f"WOULD REMOVE  compiler: worktree {clean}\n", out)
        self.assertIn("PASS  dry run, 1 repos: would delete 3 branches, would remove 1 worktrees", out)
        self.assertFalse(self.state.exists())
        self.assertFalse(self.report().exists())

    def test_unmerged_work_is_reported_and_a_clean_run_clears_the_report(self) -> None:
        self.run_hygiene("--status")
        self.assertEqual(self.status()["report"], f"Inbox/runs/branch-hygiene/{self.day}.md")
        text = self.report().read_text()
        self.assertIn(f"title: Branch hygiene {self.day}", text)
        self.assertIn("Deleted 2 merged branches and removed 0 worktrees across 1 repos.", text)
        self.assertIn("- **compiler**: `merged`, `squashed`", text)
        self.assertIn("### compiler", text)
        self.assertIn("| `wip` | 0d | 1 | Try the Lisbon itinerary |  |", text)

        self.git(self.compiler, "branch", "-D", "wip")
        rc, out = self.run_hygiene("--status")
        self.assertEqual(rc, 0)
        self.assertIsNone(self.status()["report"])
        self.assertFalse(self.report().exists())
        self.assertEqual(self.status()["repos"]["compiler"]["deleted"], [])

    def test_a_branch_merged_only_into_origin_is_deleted(self) -> None:
        origin = self.root / "origin.git"
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(origin)], check=True)
        self.git(self.compiler, "remote", "add", "origin", str(origin))
        self.git(self.compiler, "push", "-q", "origin", "main")
        self.git(self.compiler, "remote", "set-head", "origin", "main")
        self.branch_with(self.compiler, "shipped", "d.txt", "Ship d")
        self.git(self.compiler, "push", "-q", "origin", "shipped:main")
        self.git(self.compiler, "fetch", "-q", "origin")
        self.run_hygiene("--status")
        self.assertNotIn("shipped", self.branches(self.compiler))
        self.assertIn("shipped", self.status()["repos"]["compiler"]["deleted"])


class WorktreesTest(Base):
    def setUp(self) -> None:
        super().setUp()
        self.keel = self.repo("keel")
        self.branch_with(self.keel, "landed", "e.txt", "Land e")
        self.git(self.keel, "merge", "-q", "--ff-only", "landed")

    def test_a_clean_merged_worktree_is_removed_with_its_branch(self) -> None:
        wt = self.worktree(self.keel, "landed", "landed")
        self.age(wt)
        rc, out = self.run_hygiene("--status")
        self.assertEqual(rc, 0, out)
        self.assertFalse(wt.exists())
        self.assertNotIn("landed", self.branches(self.keel))
        repo = self.status()["repos"]["keel"]
        self.assertEqual(repo["removed_worktrees"], [str(wt)])
        self.assertEqual(repo["deleted"], ["landed"])
        self.assertIsNone(self.status()["report"], "nothing is left to decide")

    def test_a_dirty_worktree_is_kept_even_merged(self) -> None:
        wt = self.worktree(self.keel, "landed", "landed")
        self.age(wt)
        (wt / "notes.txt").write_text("untracked counts as dirty\n")
        self.run_hygiene("--status")
        self.assertTrue(wt.exists())
        self.assertIn("landed", self.branches(self.keel))
        repo = self.status()["repos"]["keel"]
        self.assertEqual(repo["kept_worktrees"], [{"path": str(wt), "branch": "landed", "reason": "dirty"}])
        self.assertEqual(repo["deleted"], [])
        self.assertIn(f"- `{wt}` (landed): dirty", self.report().read_text())

    def test_a_worktree_used_today_is_kept_and_not_reported(self) -> None:
        wt = self.worktree(self.keel, "fresh", "-b", "fresh", "main")
        self.run_hygiene("--status")
        self.assertTrue(wt.exists())
        self.assertIn("fresh", self.branches(self.keel))
        self.assertEqual(self.status()["repos"]["keel"]["kept_worktrees"],
                         [{"path": str(wt), "branch": "fresh", "reason": "recent"}])
        self.assertIsNone(self.status()["report"])

    def test_an_unmerged_worktree_is_kept_and_listed(self) -> None:
        wt = self.worktree(self.keel, "draft", "-b", "draft", "main")
        self.commit(wt, "f.txt", "f\n", "Draft the Priya intro")
        self.age(wt, days=10)
        self.run_hygiene("--status")
        self.assertTrue(wt.exists())
        repo = self.status()["repos"]["keel"]
        [u] = repo["unmerged"]
        self.assertEqual((u["branch"], u["ahead"], u["subject"], u["worktree"]), ("draft", 1, "Draft the Priya intro", str(wt)))
        self.assertEqual(repo["kept_worktrees"], [{"path": str(wt), "branch": "draft", "reason": "unmerged"}])

    def test_detached_worktrees_go_when_their_head_is_merged(self) -> None:
        old = self.worktree(self.keel, "old", "--detach", "main~1")
        self.age(old)
        ahead = self.worktree(self.keel, "ahead", "--detach", "main")
        self.commit(ahead, "g.txt", "g\n", "Detached work")
        self.age(ahead)
        self.run_hygiene("--status")
        self.assertFalse(old.exists())
        self.assertTrue(ahead.exists())
        repo = self.status()["repos"]["keel"]
        self.assertEqual(repo["removed_worktrees"], [str(old)])
        self.assertEqual(repo["kept_worktrees"], [{"path": str(ahead), "branch": None, "reason": "unmerged"}])

    def test_a_stale_worktree_entry_is_pruned(self) -> None:
        wt = self.worktree(self.keel, "gone", "-b", "gone-branch", "main")
        shutil.rmtree(wt)
        self.run_hygiene("--status")
        self.assertNotIn(str(wt), self.worktree_paths(self.keel))
        self.assertNotIn("gone-branch", self.branches(self.keel), "once pruned, its merged branch goes too")


class ReposTest(Base):
    def test_workspace_members_are_scanned_archive_and_dot_folders_are_not(self) -> None:
        self.repo("compiler")
        member = self.projects / "keel" / "repos" / "app"
        member.mkdir(parents=True)
        self.git(member, "init", "-q", "-b", "main")
        self.commit(member, "x.txt", "x\n", "Start")
        self.git(member, "branch", "merged-member", "main")
        for hidden in ("archive", ".scratch"):
            path = self.repo(hidden)
            self.git(path, "branch", "left-alone", "main")
        (self.projects / "notes").mkdir()
        self.run_hygiene("--status")
        s = self.status()
        self.assertEqual(sorted(s["repos"]), ["compiler", "keel/app"])
        self.assertEqual(s["repos"]["keel/app"]["deleted"], ["merged-member"])
        self.assertEqual(s["repos"]["compiler"],
                         {"path": str(self.projects / "compiler"), "default_branch": "main", "deleted": [],
                          "removed_worktrees": [], "unmerged": [], "kept_worktrees": []})
        self.assertIn("left-alone", self.branches(self.projects / "archive"))

    def test_a_repo_that_cannot_be_read_fails_with_one_line_and_the_rest_still_run(self) -> None:
        good = self.repo("compiler")
        self.git(good, "branch", "merged", "main")
        (self.projects / "broken" / ".git").mkdir(parents=True)
        rc, out = self.run_hygiene("--status")
        self.assertEqual(rc, 2)
        s = self.status()
        self.assertEqual((s["result"], s["failures"]), ("fail", 1))
        self.assertRegex(s["problems"][0], r"^broken: could not read: git ")
        self.assertIn("broken", s["repos"])
        self.assertEqual(s["repos"]["compiler"]["deleted"], ["merged"])
        self.assertIn("ERROR broken: could not read", out)

    def test_paths_are_in_tilde_form_under_home(self) -> None:
        self.repo("compiler")
        with mock.patch.object(Path, "home", return_value=self.root):
            self.run_hygiene("--status")
        self.assertEqual(self.status()["repos"]["compiler"]["path"], "~/Projects/compiler")


class RoutineTest(Base):
    """branch-hygiene.sh for real: a vault commit of only its report folder."""

    def test_the_routine_commits_only_its_report_folder(self) -> None:
        r = self.repo("compiler")
        self.branch_with(r, "wip", "c.txt", "Keep me")
        engine = self.root / "engine"
        for rel in ("runner/routines/branch-hygiene.sh", "runner/checks/branch_hygiene.py", "runner/status.py"):
            (engine / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ENGINE / rel, engine / rel)
        (engine / "runner" / "alerts.py").write_text("")
        self.git(self.vault, "init", "-q", "-b", "main")
        self.commit(self.vault, "note.md", "hello\n", "v")
        (self.vault / "loose.md").write_text("not the routine's\n")
        run = subprocess.run(["/bin/bash", str(engine / "runner" / "routines" / "branch-hygiene.sh")],
                             env={**os.environ, "HOME": str(self.root / "home")}, capture_output=True, text=True,
                             timeout=60)
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertIn("PASS  1 repos: deleted 0 branches", run.stdout)
        [day_file] = self.git(self.vault, "ls-files", "Inbox").split()
        self.assertRegex(day_file, r"^Inbox/runs/branch-hygiene/\d{4}-\d{2}-\d{2}\.md$")
        self.assertEqual(self.git(self.vault, "status", "--porcelain").strip(), "?? loose.md")
        self.assertEqual(self.status()["result"], "pass")


if __name__ == "__main__":
    unittest.main()
