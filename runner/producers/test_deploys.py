"""The fleet's capture sources: deploys (Fly and TestFlight), issues, and the commit facts
the repos source adds. Real git repos in a temp folder; Fly and GitHub are fakes.

    python3 -m unittest runner/producers/test_deploys.py
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent)]

import common  # noqa: E402
from sources import deploys, github, issues, repos  # noqa: E402

NOW = datetime(2026, 11, 4, 12, 0, tzinfo=timezone.utc)
JORDAN = "jordan@example.com"


def sh(cwd: Path, *argv: str, when: str = "2026-11-01T10:00:00+00:00") -> str:
    env = {**os.environ, "GIT_AUTHOR_NAME": "jordan", "GIT_AUTHOR_EMAIL": JORDAN,
           "GIT_COMMITTER_NAME": "jordan", "GIT_COMMITTER_EMAIL": JORDAN,
           "GIT_AUTHOR_DATE": when, "GIT_COMMITTER_DATE": when}
    return subprocess.run(["git", "-C", str(cwd), *argv], capture_output=True, text=True, check=True,
                          env=env).stdout.strip()


def repo(path: Path, remote: str | None) -> Path:
    path.mkdir(parents=True)
    sh(path, "init", "-q", "-b", "main")
    if remote:
        sh(path, "remote", "add", "origin", f"https://github.com/{remote}.git")
    commit(path, "Start", "2026-11-01T10:00:00+00:00")
    return path


def commit(path: Path, subject: str, when: str) -> str:
    (path / f"{len(list(path.iterdir()))}.txt").write_text(subject)
    sh(path, "add", ".")
    sh(path, "commit", "-q", "-m", subject, when=when)
    return sh(path, "rev-parse", "HEAD")


class FakeFly:
    def __init__(self) -> None:
        self.releases: dict[str, object] = {}
        self.images: dict[str, object] = {}
        self.down: set[str] = set()
        self.calls: list[tuple[str, ...]] = []

    def __call__(self, *args: str) -> tuple[object | None, str | None]:
        self.calls.append(args)
        app = args[args.index("-a") + 1]
        if app in self.down:
            return None, f"fly {args[0]} exceeded 20s"
        table = self.releases if args[0] == "releases" else self.images
        return table.get(app), None


class Fixture(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.projects = root / "Projects"
        self.state = root / "state"
        self.projects.mkdir()
        self.fly = FakeFly()
        for module, name, value in ((common, "PROJECTS_DIR", self.projects), (common, "STATE", self.state),
                                    (deploys, "fly", self.fly)):
            self.addCleanup(setattr, module, name, getattr(module, name))
            setattr(module, name, value)

    def by_repo(self) -> dict[str, list[dict]]:
        return {r["repo"]: r["deploys"] for r in deploys.collect({}, NOW)}


class FlyDeploys(Fixture):
    def setUp(self) -> None:
        super().setUp()
        self.keel = repo(self.projects / "keel", "example/keel")
        (self.keel / "fly.toml").write_text('app = "keel-web"\nprimary_region = "lis"\n')
        self.released = commit(self.keel, "Export leads", "2026-11-02T10:00:00+00:00")
        commit(self.keel, "Fix the export", "2026-11-03T10:00:00+00:00")
        commit(self.keel, "Tidy", "2026-11-03T11:00:00+00:00")
        self.fly.releases["keel-web"] = [
            {"Version": 31, "Status": "complete", "CreatedAt": "2026-11-02T12:00:00Z",
             "ImageRef": "registry.fly.io/keel-web:deployment-01ABCDEFGHJKMNPQRSTVWXYZ00"},
            {"Version": 32, "Status": "failed", "CreatedAt": "2026-11-03T12:00:00Z", "ImageRef": ""},
            {"Version": 30, "Status": "complete", "CreatedAt": "2026-10-30T12:00:00Z", "ImageRef": ""}]

    def test_without_a_revision_label_behind_is_counted_by_time_and_marked_approximate(self) -> None:
        self.fly.images["keel-web"] = [{"Labels": "", "Tag": "deployment-01ABCDEFGHJKMNPQRSTVWXYZ00"}]
        [fly] = self.by_repo()["keel"]
        self.assertEqual((fly["kind"], fly["target"], fly["version"]), ("fly", "keel-web", "31"))
        self.assertEqual(fly["at"], "2026-11-02T12:00:00Z")
        self.assertEqual((fly["behind"], fly["approximate"], fly["revision"], fly["error"]), (2, True, None, None))

    def test_a_revision_label_is_compared_by_commit(self) -> None:
        self.fly.images["keel-web"] = [{"Labels": {"org.opencontainers.image.revision": self.released[:12]},
                                        "Tag": "deployment-x"}]
        [fly] = self.by_repo()["keel"]
        self.assertEqual((fly["revision"], fly["behind"], fly["approximate"]), (self.released, 2, False))

    def test_a_sha_tag_counts_as_the_revision(self) -> None:
        self.fly.releases["keel-web"][0]["ImageRef"] = f"registry.fly.io/keel-web:{self.released[:7]}"
        self.fly.images["keel-web"] = None
        [fly] = self.by_repo()["keel"]
        self.assertEqual((fly["revision"], fly["behind"]), (self.released, 2))

    def test_fly_failing_is_that_target_s_error_and_other_repos_still_answer(self) -> None:
        priya = repo(self.projects / "compiler", "example/compiler")
        (priya / "server").mkdir()
        (priya / "server" / "fly.toml").write_text("app = 'compiler-api'\n")
        self.fly.releases["compiler-api"] = [{"Version": 4, "Status": "complete", "CreatedAt": "2026-11-01T00:00:00Z"}]
        self.fly.down.add("keel-web")
        found = self.by_repo()
        self.assertEqual(found["keel"][0]["error"], "fly releases exceeded 20s")
        self.assertIsNone(found["keel"][0]["behind"])
        self.assertEqual(found["compiler"][0]["target"], "compiler-api")
        self.assertIsNone(found["compiler"][0]["error"])

    def test_a_repo_with_no_target_has_no_row(self) -> None:
        repo(self.projects / "lisbon-planner", None)
        self.fly.images["keel-web"] = None
        self.assertEqual(sorted(self.by_repo()), ["keel"])


class TestFlightDeploys(Fixture):
    def setUp(self) -> None:
        super().setUp()
        self.compiler = repo(self.projects / "compiler", "example/compiler")
        self.shipped = commit(self.compiler, "Ship 1.2", "2026-11-02T10:00:00+00:00")
        for n in range(3):
            commit(self.compiler, f"After {n}", "2026-11-03T10:00:00+00:00")
        repo(self.projects / "keel", "example/keel")

    def ledger(self, path: Path, *entries: dict) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("".join(json.dumps(e) + "\n" for e in entries) + "not json\n")

    def line(self, build: str, commit_sha: str, shipped: str | None) -> dict:
        entry = {"app": "main", "name": "Compiler", "bundle_id": "org.example.compiler", "version": "1.2",
                 "build": build, "commit": commit_sha, "tag": f"v1.2+{build}", "pending": "uploading"}
        return {**entry, "shipped": shipped} if shipped else entry

    def test_a_ledger_in_the_default_folder_belongs_to_the_repo_with_its_commit(self) -> None:
        self.ledger(self.state / "shipped" / "org.example.compiler.jsonl",
                    self.line("1", self.shipped, None), self.line("1", self.shipped, "2026-11-02T11:00:00Z"),
                    self.line("2", self.shipped, None))
        found = self.by_repo()
        self.assertEqual(sorted(found), ["compiler"])
        [tf] = found["compiler"]
        self.assertEqual((tf["kind"], tf["target"], tf["name"], tf["version"]),
                         ("testflight", "org.example.compiler", "Compiler", "1.2+1"))
        self.assertEqual((tf["at"], tf["revision"], tf["behind"], tf["error"]),
                         ("2026-11-02T11:00:00Z", self.shipped, 3, None))

    def test_a_ledger_named_in_ios_conf_belongs_to_that_repo(self) -> None:
        keel = self.projects / "keel"
        (keel / "ios").mkdir()
        (keel / "ios" / "ios.conf").write_text("[ios]\n\tproject = Keel.xcodeproj\n"
                                               "[app \"main\"]\n\tledger = ../ledgers/keel.jsonl  # kept here\n")
        self.ledger(keel / "ledgers" / "keel.jsonl", self.line("7", self.shipped, "2026-11-02T11:00:00Z"))
        [tf] = self.by_repo()["keel"]
        self.assertEqual(tf["version"], "1.2+7")
        self.assertIsNone(tf["behind"])
        self.assertEqual(tf["error"], "the shipped commit is not in this repo")

    def test_an_ios_conf_at_the_repo_root_names_its_ledgers_too(self) -> None:
        keel = self.projects / "keel"
        (keel / "ios.conf").write_text("[ios]\n\tpaths = .\n[app \"main\"]\n\tledger = ledgers/keel.jsonl\n")
        self.ledger(keel / "ledgers" / "keel.jsonl", self.line("8", self.shipped, "2026-11-02T11:00:00Z"))
        [tf] = self.by_repo()["keel"]
        self.assertEqual(tf["version"], "1.2+8")

    def test_a_ledger_no_repo_can_place_is_left_out(self) -> None:
        self.ledger(self.state / "shipped" / "org.example.other.jsonl", self.line("1", "f" * 40, "2026-11-02T11:00:00Z"))
        self.assertEqual(self.by_repo(), {})


class RepoCommits(Fixture):
    def test_rows_carry_head_default_head_workflows_and_workspace_members(self) -> None:
        keel = repo(self.projects / "keel", "example/keel")
        tip = commit(keel, "Export leads", "2026-11-02T10:00:00+00:00")
        sh(keel, "checkout", "-q", "-b", "parser")
        side = commit(keel, "Try a parser", "2026-11-03T10:00:00+00:00")
        (keel / ".github" / "workflows").mkdir(parents=True)
        (keel / ".github" / "workflows" / "ci.yml").write_text("on: push\n")
        importer = repo(self.projects / "compiler" / "repos" / "importer", "example/compiler-importer")
        rows = {r["name"]: r for r in (repos._repo_row(keel, NOW), repos._workspace_row(self.projects / "compiler", NOW))}
        self.assertEqual(rows["keel"]["default_head"], {"sha": tip, "subject": "Export leads",
                                                        "at": "2026-11-02T10:00:00+00:00"})
        self.assertEqual(rows["keel"]["head"]["sha"], side)
        self.assertTrue(rows["keel"]["workflows"])
        [member] = rows["compiler"]["members"]
        self.assertEqual((member["name"], member["remote"], member["workflows"]),
                         ("importer", "example/compiler-importer", False))
        self.assertEqual(member["default_head"]["sha"], sh(importer, "rev-parse", "HEAD"))
        self.assertEqual(repos.git_repos(), [("compiler/importer", importer), ("keel", keel)])


class FakeGh:
    def __init__(self) -> None:
        self.calls: list[tuple[str, ...]] = []
        self.down = False

    def __call__(self, *args: str) -> str:
        self.calls.append(args)
        if self.down:
            raise common.SourceError("network", "gh repo list: could not connect")
        owner = args[2]
        listed = {"example": [{"nameWithOwner": "example/keel", "issues": {"totalCount": 4}, "hasIssuesEnabled": True},
                              {"nameWithOwner": "example/compiler", "issues": {"totalCount": 9},
                               "hasIssuesEnabled": False}],
                  "lisbon-crew": [{"nameWithOwner": "lisbon-crew/planner", "issues": {"totalCount": 0},
                                   "hasIssuesEnabled": True}]}
        return json.dumps(listed[owner])


class IssueCounts(Fixture):
    def setUp(self) -> None:
        super().setUp()
        repo(self.projects / "keel", "example/keel")
        repo(self.projects / "compiler", "example/compiler")
        repo(self.projects / "planner", "lisbon-crew/planner")
        repo(self.projects / "notes", None)
        self.gh = FakeGh()
        self.addCleanup(setattr, github, "gh", github.gh)
        github.gh = self.gh

    def test_one_call_per_owner_and_a_turned_off_tracker_is_none(self) -> None:
        rows = issues.collect({}, NOW)
        self.assertEqual([c[:3] for c in self.gh.calls], [("repo", "list", "example"), ("repo", "list", "lisbon-crew")])
        self.assertEqual(rows, [{"repo": "example/compiler", "issues": None}, {"repo": "example/keel", "issues": 4},
                                {"repo": "lisbon-crew/planner", "issues": 0}])

    def test_gh_failing_fails_the_source_so_the_last_counts_stay(self) -> None:
        self.gh.down = True
        with self.assertRaises(common.SourceError):
            issues.collect({}, NOW)


if __name__ == "__main__":
    unittest.main()
