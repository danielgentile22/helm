"""The fleet panel's assembly from fixture dicts, and its route over a temp state folder.

    python3 -m unittest dashboard/server/test_fleet.py
"""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import app  # noqa: E402
import fleet  # noqa: E402
import routes  # noqa: E402
import common  # noqa: E402  after routes, which puts the producers on the path

META = {"produced": "2026-11-04T08:00:00-05:00", "attempted": "2026-11-04T08:00:00-05:00", "ok": True,
        "reason": None, "count": 0, "cadence_s": 1800}
KEEL_TIP = {"sha": "a" * 40, "subject": "Export leads as CSV", "at": "2026-11-03T10:00:00+00:00"}


def repo(name: str, **over: object) -> dict:
    row = {"kind": "repo", "name": name, "dept": "Projects", "path": f"~/Projects/{name}", "git": True,
           "branch": "main", "default_branch": "main", "unmerged_commits": 0, "unpushed_commits": 0,
           "dirty": 0, "touched": None, "remote": f"example/{name}", "head": KEEL_TIP,
           "default_head": KEEL_TIP, "workflows": True, "last_session": None}
    row.update(over)
    return row


def doc(rows: list[dict]) -> dict:
    return {"meta": META, "items": rows}


REPOS = doc([
    repo("keel"),
    repo("lisbon-planner", workflows=False, dirty=3, remote="Example/Lisbon-Planner"),
    {"kind": "workspace", "name": "compiler", "dept": "Projects", "path": "~/Projects/compiler",
     "repos": ["importer", "notes"], "efforts": [], "touched": None, "last_session": None,
     "members": [repo("importer", path="~/Projects/compiler/repos/importer", remote="example/compiler-importer"),
                 repo("notes", git=False, remote=None)]},
    repo("scratchpad", git=False, remote=None),
])

CI = {"routine": "ci-health", "last_run": "2026-11-04T06:00:00Z", "result": "flagged", "failures": 2,
      "problems": ["account: GitHub Actions starts no jobs, the account is locked for billing "
                   "(2 repos: compiler-importer, Keel)",
                   "keel: Dependabot pull request #12 open 3 weeks",
                   "dependabot: could not search (HTTP 502)"]}

HYGIENE = {"routine": "branch-hygiene", "last_run": "2026-11-04T05:00:00Z", "result": "pass", "failures": 0,
           "problems": [], "report": None,
           "repos": {"compiler/importer": {"path": "~/Projects/compiler/repos/importer", "default_branch": "main",
                                           "deleted": ["old"], "removed_worktrees": [],
                                           "unmerged": [{"branch": "stream-pgn", "age_days": 4, "subject": "Stream",
                                                         "ahead": 2, "worktree": None}],
                                           "kept_worktrees": [{"path": "~/Projects/compiler/wt", "branch": "x",
                                                               "reason": "dirty"}]},
                     "keel": {"path": "~/Projects/keel", "default_branch": "main", "deleted": [],
                              "removed_worktrees": [], "unmerged": [], "kept_worktrees": []}}}

SERVICES = {"routine": "service-health", "last_run": "2026-11-04T08:00:00Z", "result": "fail", "failures": 1,
            "problems": [], "services": {
                "keel-api": {"repo": "keel", "label": "com.helm.keel-api", "kind": "keep-alive", "state": "up",
                             "pid": 10, "last_exit": None, "restarts_1h": 0, "ports": [9000],
                             "health": {"url": "http://127.0.0.1:9000/health", "ok": True, "status": 200,
                                        "ms": 12, "error": None}, "tailscale": None, "checked": "2026-11-04T08:00:00Z"},
                "planner-sync": {"repo": "lisbon-planner", "label": "com.helm.planner-sync", "kind": "keep-alive",
                                 "state": "down", "pid": None, "last_exit": 1, "restarts_1h": 4, "ports": [],
                                 "health": None, "tailscale": None, "checked": "2026-11-04T08:00:00Z"},
                "dashboard": {"repo": None, "label": "com.helm.dashboard", "kind": "keep-alive", "state": "up",
                              "pid": 11, "last_exit": None, "restarts_1h": 0, "ports": [], "health": None,
                              "tailscale": None, "checked": "2026-11-04T08:00:00Z"}}}

DEPLOYS = doc([{"repo": "keel", "path": "~/Projects/keel", "deploys": [
    {"kind": "fly", "target": "keel-web", "name": None, "version": "31", "at": "2026-11-02T10:00:00Z",
     "revision": None, "behind": 0, "approximate": True, "error": None}]},
    {"repo": "compiler/importer", "path": "~/Projects/compiler/repos/importer", "deploys": [
        {"kind": "testflight", "target": "org.example.compiler", "name": "Compiler", "version": "1.2+20261101",
         "at": "2026-11-01T12:00:00Z", "revision": "b" * 40, "behind": 5, "approximate": False, "error": None}]}])

ISSUES = doc([{"repo": "example/keel", "issues": 4}, {"repo": "example/lisbon-planner", "issues": 0},
              {"repo": "example/compiler-importer", "issues": None}])


class Assemble(unittest.TestCase):
    def full(self) -> dict:
        return fleet.assemble(REPOS, DEPLOYS, ISSUES, CI, HYGIENE, SERVICES)

    def rows(self, out: dict | None = None) -> dict[str, dict]:
        return {r["name"]: r for r in (out or self.full())["repos"]}

    def test_rows_are_every_git_repo_with_workspace_members_named_by_their_folder(self) -> None:
        self.assertEqual(sorted(self.rows()), ["compiler/importer", "keel", "lisbon-planner"])

    def test_ci_joins_on_the_remote_name_whatever_its_case(self) -> None:
        rows = self.rows()
        self.assertEqual(rows["keel"]["ci"]["state"], "failing")
        self.assertEqual(rows["keel"]["ci"]["lines"][1], "keel: Dependabot pull request #12 open 3 weeks")
        self.assertTrue(rows["keel"]["ci"]["lines"][0].startswith("account:"))
        self.assertEqual(rows["compiler/importer"]["ci"]["state"], "account-blocked")
        self.assertEqual(len(rows["compiler/importer"]["ci"]["lines"]), 1)

    def test_a_repo_with_no_workflows_and_no_lines_is_unknown_and_one_with_workflows_is_ok(self) -> None:
        self.assertEqual(self.rows()["lisbon-planner"]["ci"], {"state": "unknown", "lines": []})
        quiet = {**CI, "problems": []}
        self.assertEqual(self.rows(fleet.assemble(REPOS, None, None, quiet, None, None))["keel"]["ci"]["state"], "ok")

    def test_ci_is_unknown_everywhere_without_a_status_or_after_a_failed_read(self) -> None:
        for ci in (None, {**CI, "result": "fail", "problems": ["could not read the account: gh"]}):
            with self.subTest(ci=ci is None):
                rows = self.rows(fleet.assemble(REPOS, None, None, ci, None, None))
                self.assertEqual({r["ci"]["state"] for r in rows.values()}, {"unknown"})

    def test_a_remote_that_is_not_github_has_no_ci_and_no_issues(self) -> None:
        repos = doc([repo("keel", remote="https://git.example.org/keel.git")])
        row = self.rows(fleet.assemble(repos, None, ISSUES, CI, None, None))["keel"]
        self.assertEqual(row["ci"]["state"], "unknown")
        self.assertIsNone(row["issues"])

    def test_commit_is_the_default_branch_tip_and_says_when_head_is_elsewhere(self) -> None:
        other = {"sha": "c" * 40, "subject": "Try a new parser", "at": "2026-11-04T09:00:00+00:00"}
        repos = doc([repo("keel", branch="parser", head=other)])
        commit = self.rows(fleet.assemble(repos, None, None, None, None, None))["keel"]["commit"]
        self.assertEqual(commit["short"], "aaaaaaa")
        self.assertEqual(commit["subject"], "Export leads as CSV")
        self.assertEqual(commit["branch"], "parser")
        self.assertTrue(commit["head_elsewhere"])
        self.assertFalse(self.rows()["keel"]["commit"]["head_elsewhere"])

    def test_a_local_default_branch_ahead_of_origin_shows_its_own_newest_commit(self) -> None:
        local = {"sha": "d" * 40, "subject": "Not pushed yet", "at": "2026-11-04T09:00:00+00:00"}
        repos = doc([repo("keel", head=local)])
        commit = self.rows(fleet.assemble(repos, None, None, None, None, None))["keel"]["commit"]
        self.assertEqual((commit["subject"], commit["head_elsewhere"]), ("Not pushed yet", False))

    def test_issues_deploys_and_dirt_come_through_and_missing_means_unknown(self) -> None:
        rows = self.rows()
        self.assertEqual(rows["keel"]["issues"], 4)
        self.assertEqual(rows["lisbon-planner"]["issues"], 0)
        self.assertIsNone(rows["compiler/importer"]["issues"])
        self.assertEqual(rows["keel"]["deploys"][0]["target"], "keel-web")
        self.assertEqual(rows["compiler/importer"]["deploys"][0]["behind"], 5)
        self.assertEqual(rows["lisbon-planner"]["deploys"], [])
        self.assertEqual(rows["lisbon-planner"]["dirty"], 3)

    def test_branches_come_from_hygiene_and_are_unknown_before_its_first_run(self) -> None:
        rows = self.rows()
        self.assertEqual(rows["compiler/importer"]["branches"]["unmerged"][0]["branch"], "stream-pgn")
        self.assertEqual(rows["compiler/importer"]["branches"]["worktrees"][0]["reason"], "dirty")
        self.assertEqual(rows["keel"]["branches"], {"unmerged": [], "worktrees": []})
        self.assertIsNone(rows["lisbon-planner"]["branches"])
        before = self.rows(fleet.assemble(REPOS, None, None, None, None, None))
        self.assertEqual({r["branches"] is None for r in before.values()}, {True})

    def test_services_attach_by_repo_and_the_rest_are_listed_apart(self) -> None:
        out = self.full()
        rows = self.rows(out)
        self.assertEqual([(s["name"], s["healthy"]) for s in rows["keel"]["services"]], [("keel-api", True)])
        self.assertNotIn("url", rows["keel"]["services"][0]["health"])
        self.assertEqual(rows["lisbon-planner"]["services"][0]["state"], "down")
        self.assertEqual(rows["compiler/importer"]["services"], [])
        self.assertEqual([s["name"] for s in out["other_services"]], ["dashboard"])

    def test_worst_first_then_by_name(self) -> None:
        out = self.full()
        self.assertEqual([(r["name"], r["tone"]) for r in out["repos"]],
                         [("keel", "bad"), ("lisbon-planner", "bad"), ("compiler/importer", "warn")])
        clean = fleet.assemble(doc([repo("keel"), repo("compiler")]), None, None, None, None, None)
        self.assertEqual([(r["name"], r["tone"]) for r in clean["repos"]], [("compiler", "ok"), ("keel", "ok")])

    def test_the_envelopes_and_the_routines_runs_ride_along(self) -> None:
        out = self.full()
        self.assertEqual(out["sources"]["repos"], META)
        self.assertEqual(out["inputs"]["ci-health"], {"last_run": "2026-11-04T06:00:00Z", "result": "flagged"})
        empty = fleet.assemble(None, None, None, None, None, None)
        self.assertEqual(empty, {"sources": {"repos": None, "deploys": None, "issues": None},
                                 "inputs": {"ci-health": None, "branch-hygiene": None, "service-health": None},
                                 "repos": [], "other_services": []})

    def test_a_repos_cache_from_before_members_still_assembles(self) -> None:
        old = doc([{"kind": "workspace", "name": "compiler", "repos": ["importer"], "efforts": []},
                   {"kind": "repo", "name": "keel", "git": True}])
        rows = self.rows(fleet.assemble(old, None, None, CI, None, None))
        self.assertEqual(list(rows), ["keel"])
        self.assertIsNone(rows["keel"]["commit"])


class Route(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        status = Path(tmp.name) / "status"
        (status / "sources").mkdir(parents=True)
        for module, name, value in ((common, "STATUS", status), (common, "SOURCES_DIR", status / "sources")):
            self.addCleanup(setattr, module, name, getattr(module, name))
            setattr(module, name, value)
        (status / "sources" / "repos.json").write_text(json.dumps(REPOS))
        (status / "ci-health.json").write_text(json.dumps(CI))

    def test_the_route_reads_the_files_and_a_missing_one_is_unknown(self) -> None:
        request = app.Request(method="GET", path="/api/fleet", headers={"host": "127.0.0.1:8642"}, body=b"",
                              peer="127.0.0.1", port=8642, query="")
        out = app.dispatch(request, routes.ROUTES)
        self.assertEqual(out.status, 200)
        body = json.loads(out.body)
        self.assertEqual(body["repos"][0]["name"], "keel")
        self.assertIsNone(body["sources"]["deploys"])
        self.assertIsNone(body["inputs"]["service-health"])


if __name__ == "__main__":
    unittest.main()
