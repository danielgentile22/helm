"""The backup routine, run for real against a throwaway home, vault and drive.

The script is bash under `set -u`, so an unbound variable only shows up when it runs.
These cases run it the way launchd does and read what it wrote."""
import json
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "routines" / "backup.sh"
GIT_ID = ["-c", "user.name=t", "-c", "user.email=t@example.com"]


def git(repo: Path, *argv: str) -> str:
    return subprocess.run(["git", "-C", str(repo), *GIT_ID, *argv],
                          check=True, capture_output=True, text=True).stdout


def make_repo(path: Path, commit: bool = True) -> Path:
    path.mkdir(parents=True)
    git(path, "init", "-q", "-b", "main")
    if commit:
        (path / "README.md").write_text("committed\n")
        git(path, "add", "-A")
        git(path, "commit", "-qm", "first")
    return path


class BackupTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.home, self.vault, self.drive = self.root / "home", self.root / "vault", self.root / "drive"
        for p in (self.home, self.vault, self.drive):
            p.mkdir()
        (self.vault / "note.md").write_text("hello\n")
        for argv in (["init", "-q", "-b", "main"], ["add", "-A"], ["commit", "-qm", "v"]):
            git(self.vault, *argv)
        self.state = self.home / ".helm"
        (self.state / "backup").mkdir(parents=True)
        (self.state / "threads").mkdir()
        (self.state / "threads" / "t.json").write_text("{}")
        (self.state / "doorbook" / "backups").mkdir(parents=True)
        (self.state / "doorbook" / "latest.json").write_text("{}")
        (self.state / "services").mkdir()
        (self.state / "services" / "compiler.toml").write_text("[service.compiler]\n")
        (self.state / "services" / "history.json").write_text("{}")

        self.projects = self.home / "Projects"

    def run_backup(self) -> dict:
        env = {"HOME": str(self.home), "PATH": os.environ["PATH"], "HELM_VAULT_ROOT": str(self.vault)}
        subprocess.run(["/bin/bash", str(SCRIPT)], env=env, capture_output=True, text=True, timeout=120)
        return json.loads((self.state / "status" / "backup.json").read_text())

    def configure(self) -> Path:
        (self.state / "backup" / "target").write_text(f"{self.drive}/latest\n")
        return self.drive / "latest" / "repos"

    def listing(self, tarball: Path) -> list[str]:
        return sorted(subprocess.run(["tar", "-tzf", str(tarball)],
                                     capture_output=True, text=True, check=True).stdout.split())

    def test_unconfigured_does_nothing(self) -> None:
        self.assertEqual(self.run_backup()["result"], "not configured")

    def test_a_present_drive_gets_the_bundle_the_tree_and_the_state(self) -> None:
        (self.state / "backup" / "target").write_text(f"{self.drive}/latest\n")
        self.assertEqual(self.run_backup()["result"], "ok")
        self.assertEqual(sorted(p.name for p in (self.drive / "latest").iterdir()),
                         ["state.tar.gz", "vault-tree.tar.gz", "vault.bundle"])
        listed = subprocess.run(["tar", "-tzf", str(self.drive / "latest" / "state.tar.gz")],
                                capture_output=True, text=True, check=True).stdout.split()
        self.assertIn("doorbook/latest.json", listed)
        self.assertIn("services/compiler.toml", listed, "a hand-registered spec is in no repo")
        self.assertNotIn("services/history.json", listed, "restart history rebuilds itself")
        self.assertEqual(self.run_backup()["result"], "fresh", "a second run within 12 hours skips")

    def test_an_absent_drive_is_a_pass_while_the_last_copy_is_recent(self) -> None:
        (self.state / "backup" / "target").write_text(f"{self.root}/missing/latest\n")
        (self.state / "backup" / "last-success").write_text(str(int(time.time()) - 13 * 86400))
        self.assertEqual(self.run_backup()["result"], "away")

    def test_an_absent_drive_fails_once_the_last_copy_is_over_14_days_old(self) -> None:
        (self.state / "backup" / "target").write_text(f"{self.root}/missing/latest\n")
        (self.state / "backup" / "last-success").write_text(str(int(time.time()) - 15 * 86400))
        self.assertEqual(self.run_backup()["result"], "volume absent")


    def test_a_local_only_repo_gets_a_verified_bundle_and_its_uncommitted_files(self) -> None:
        keel = make_repo(self.projects / "keel")
        (keel / ".gitignore").write_text("build/\n")
        (keel / "build").mkdir()
        (keel / "build" / "huge.bin").write_text("ignored\n")
        (keel / "draft.md").write_text("untracked, not ignored\n")
        repos = self.configure()
        self.assertEqual(self.run_backup()["result"], "ok")
        bundle = repos / "keel.bundle"
        subprocess.run(["git", "bundle", "verify", str(bundle)], check=True, capture_output=True)
        clone = self.root / "restored"
        subprocess.run(["git", "clone", "-q", str(bundle), str(clone)], check=True, capture_output=True)
        self.assertEqual((clone / "README.md").read_text(), "committed\n")
        self.assertEqual(self.listing(repos / "keel-tree.tar.gz"),
                         ["keel/.gitignore", "keel/README.md", "keel/draft.md"])

    def test_repos_with_a_remote_archived_or_excluded_are_skipped(self) -> None:
        git(make_repo(self.projects / "compiler"), "remote", "add", "origin", "https://example.com/compiler.git")
        make_repo(self.projects / "archive" / "old-keel")
        make_repo(self.projects / "lisbon-trip")
        make_repo(self.projects / "group" / "superseded")
        make_repo(self.projects / "group" / "tools")
        make_repo(self.projects / "keel" / ".claude" / "worktrees" / "copy")
        (self.state / "backup" / "exclude").write_text(
            "# never read these\nlisbon-trip\n  /group/superseded/  # replaced\n\n")
        repos = self.configure()
        self.assertEqual(self.run_backup()["result"], "ok")
        found = sorted(str(p.relative_to(repos)) for p in repos.rglob("*") if p.is_file())
        self.assertEqual(found, ["group/tools-tree.tar.gz", "group/tools.bundle"])

    def test_an_empty_repo_keeps_its_files_without_a_bundle(self) -> None:
        sam = make_repo(self.projects / "sam-notes", commit=False)
        (sam / "idea.md").write_text("no commits yet\n")
        repos = self.configure()
        self.assertEqual(self.run_backup()["result"], "ok")
        self.assertEqual(sorted(p.name for p in repos.iterdir()), ["sam-notes-tree.tar.gz"])
        self.assertEqual(self.listing(repos / "sam-notes-tree.tar.gz"), ["sam-notes/idea.md"])

    def test_a_repo_that_gains_a_remote_drops_out_of_the_next_backup(self) -> None:
        keel = make_repo(self.projects / "keel")
        make_repo(self.projects / "compiler")
        repos = self.configure()
        self.assertEqual(self.run_backup()["result"], "ok")
        self.assertEqual(len(list(repos.iterdir())), 4)
        git(keel, "remote", "add", "origin", "https://example.com/keel.git")
        (self.state / "backup" / "last-success").write_text("0")
        self.assertEqual(self.run_backup()["result"], "ok")
        self.assertEqual(sorted(p.name for p in repos.iterdir()), ["compiler-tree.tar.gz", "compiler.bundle"])
        self.assertFalse((self.drive / "latest" / ".incoming").exists())
        self.assertFalse((self.drive / "latest" / "repos.old").exists())

    def test_a_repo_that_fails_keeps_its_last_copy_and_fails_the_run(self) -> None:
        keel = make_repo(self.projects / "keel")
        repos = self.configure()
        self.assertEqual(self.run_backup()["result"], "ok")
        before = (repos / "keel.bundle").read_bytes()
        (self.state / "backup" / "last-success").write_text("0")
        # A branch naming an object that does not exist makes the bundle fail.
        (keel / ".git" / "refs" / "heads" / "broken").write_text("1" * 40 + "\n")
        status = self.run_backup()
        self.assertEqual(status["result"], "failed: repo keel")
        self.assertEqual((repos / "keel.bundle").read_bytes(), before)
        self.assertTrue((self.drive / "latest" / "vault.bundle").exists(), "the vault still lands")


if __name__ == "__main__":
    unittest.main()
