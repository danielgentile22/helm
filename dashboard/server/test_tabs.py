"""The four tabs' reads, through `dispatch`, against a copy of the demo vault, a temp state
folder and fake machine probes. Nothing here asks launchd, the tailnet or GitHub.

    python3 -m unittest dashboard/server/test_tabs.py
"""
from __future__ import annotations

import json
import os
import shutil
import sys
import tempfile
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import app  # noqa: E402
import history  # noqa: E402
import machine  # noqa: E402
import routes  # noqa: E402
import common  # noqa: E402  after routes, which puts the producers on the path

DEMO = common.ENGINE / "demo-vault"


def get(path: str, query: str = "") -> tuple[int, dict]:
    request = app.Request(method="GET", path=path, headers={"host": "127.0.0.1:8642"}, body=b"",
                          peer="127.0.0.1", port=8642, query=query)
    out = app.dispatch(request, routes.ROUTES)
    return out.status, json.loads(out.body)


def project(slug: str, **over: object) -> dict:
    entry = {"slug": slug, "title": slug.title(), "note": f"Atlas/Projects/{slug.title()}.md", "status": "active",
             "pinned": False, "tracker": "github", "pull_requests_scope": "all", "repos": [],
             "branches": [], "last_commit": None, "problems": [], "pull_requests": [], "ideas_open": 0,
             "issues": {"open": 1, "by_status": {"open": 1}},
             "issues_list": [{"id": f"{slug}#1", "title": "One", "status": "open", "url": None, "path": None,
                              "repo": slug, "updated": None}]}
    entry.update(over)
    return entry


def envelope(ok: bool = True, reason: str | None = None) -> dict:
    return {"produced": "2026-11-04T08:00:00-05:00", "attempted": "2026-11-04T08:30:00-05:00", "ok": ok,
            "reason": reason, "count": 1, "cadence_s": 1800}


class TabTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        self.vault = root / "vault"
        shutil.copytree(DEMO, self.vault)
        self.state = root / "state"
        (self.state / "status").mkdir(parents=True)
        self.jobs: dict[str, machine.LaunchdJob] = {}
        self.tailnet = machine.Tailnet(None, "no tailnet in the tests")
        self.usage = {"memory": {"used": 40, "total": 64, "pressure": "normal"}, "disk": {"used": 1, "total": 2},
                      "load": {"one": 4.5, "cpus": 18}, "booted": "2026-10-18T16:34:38Z"}
        for module, name, value in ((machine, "usage", lambda: self.usage), (common, "VAULT", self.vault), (common, "STATE", self.state),
                                    (common, "STATUS", self.state / "status"), (common, "PROJECTS_DIR", root / "projects"),
                                    (machine, "launchctl_list", lambda: self.jobs),
                                    (machine, "tailscale_status", lambda: self.tailnet)):
            self.addCleanup(setattr, module, name, getattr(module, name))
            setattr(module, name, value)

    def write(self, rel: str, text: str, mtime: float | None = None) -> Path:
        path = self.state / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        if mtime is not None:
            os.utime(path, (mtime, mtime))
        return path


class ProjectsTabTest(TabTest):
    def capture(self, sources: dict, projects: list[dict]) -> None:
        self.write("status/projects.json", json.dumps({"produced": "2026-11-04T08:00:00-05:00",
                                                       "sources": sources, "projects": projects}))

    def test_no_capture_yet_is_an_empty_list_that_says_why(self) -> None:
        status, body = get("/api/projects")
        self.assertEqual(status, 200)
        self.assertEqual(body["projects"], [])
        self.assertIn("capture", body["error"])

    def test_the_list_is_the_file_without_issue_lists_and_names_a_failing_source(self) -> None:
        self.capture({"projects": envelope(), "github": envelope(False, "network: gh pr list: offline")},
                     [project("keel", pinned=True), project("compiler")])
        status, body = get("/api/projects")
        self.assertEqual(status, 200)
        self.assertEqual(body["error"], "github: network: gh pr list: offline")
        self.assertEqual([p["slug"] for p in body["projects"]], ["keel", "compiler"])
        self.assertNotIn("issues_list", body["projects"][0])
        self.assertEqual(body["projects"][0]["issues"], {"open": 1, "by_status": {"open": 1}})

    def test_one_project_carries_its_issues_and_its_open_ideas_from_the_vault(self) -> None:
        self.capture({"projects": envelope()}, [project("keel", ideas_open=5)])
        status, body = get("/api/projects/keel")
        self.assertEqual(status, 200)
        self.assertIsNone(body["error"])
        self.assertEqual([i["id"] for i in body["issues_list"]], ["keel#1"])
        self.assertEqual([i["project"] for i in body["ideas"]], ["Keel"])
        self.assertEqual(body["ideas_open"], 1)

    def test_an_unknown_slug_is_404(self) -> None:
        self.capture({"projects": envelope()}, [project("keel")])
        status, body = get("/api/projects/nope")
        self.assertEqual(status, 404)
        self.assertEqual(body["error"]["code"], "not_found")


class IdeasTabTest(TabTest):
    def note(self, name: str) -> Path:
        return self.vault / "Atlas" / "Ideas" / name

    def test_open_is_the_default_soonest_due_first_then_newest(self) -> None:
        status, body = get("/api/ideas")
        self.assertEqual(status, 200)
        self.assertEqual(body["errors"], [])
        dues = [i["due"] for i in body["ideas"]]
        dated = [d for d in dues if d]
        self.assertEqual(dated, sorted(dated))
        self.assertEqual(dues[:len(dated)], dated)
        self.assertEqual(len(body["ideas"]), 15)

    def test_a_status_filter_and_all(self) -> None:
        done = self.note("2026-09-26-order-the-desk-lamp.md")
        done.write_text(done.read_text().replace("status: open", "status: done"))
        self.assertEqual([i["status"] for i in get("/api/ideas", "status=done")[1]["ideas"]], ["done"])
        self.assertEqual(len(get("/api/ideas", "status=open")[1]["ideas"]), 14)
        self.assertEqual(len(get("/api/ideas", "status=all")[1]["ideas"]), 15)

    def test_an_unknown_status_is_400(self) -> None:
        status, body = get("/api/ideas", "status=later")
        self.assertEqual(status, 400)
        self.assertEqual(body["error"]["code"], "bad_request")

    def test_a_broken_note_is_reported_and_the_rest_still_come(self) -> None:
        self.note("2026-11-01-broken.md").write_text("---\ntype: idea\nstatus: someday\n---\nA broken one\n")
        status, body = get("/api/ideas")
        self.assertEqual(status, 200)
        self.assertEqual(len(body["ideas"]), 15)
        self.assertEqual(len(body["errors"]), 1)
        self.assertIn("2026-11-01-broken.md", body["errors"][0])


class BackgroundTabTest(TabTest):
    def routine(self, body: dict, name: str) -> dict:
        return next(r for r in body["routines"] if r["name"] == name)

    def test_every_routine_in_models_json_with_its_status_normalised(self) -> None:
        self.jobs = {
            "com.helm.capture": machine.LaunchdJob("com.helm.capture", None, 0),
            "com.helm.backup": machine.LaunchdJob("com.helm.backup", None, 0),
            "com.helm.integrity-check": machine.LaunchdJob("com.helm.integrity-check", 512, 1),
            "com.helm.dashboard": machine.LaunchdJob("com.helm.dashboard", 900, -15),
            "com.helm.caffeinate": machine.LaunchdJob("com.helm.caffeinate", 901, 0),
            "com.helm.orphan": machine.LaunchdJob("com.helm.orphan", None, None),
        }
        self.write("status/service-health.json", json.dumps({"services": {"dashboard": {
            "state": "unhealthy", "restarts_1h": 2, "checked": "2026-11-04T12:20:00Z",
            "health": {"url": "http://127.0.0.1:8642/api/health", "ok": False, "status": None, "ms": None,
                       "error": "ConnectionRefusedError"},
            "tailscale": {"https": 8643, "to": 8644, "present": True}}}}))
        self.write("status/capture.json", json.dumps({"routine": "capture", "last_run": "2026-11-04T12:25:12Z",
                                                      "result": "pass", "failures": 0}))
        self.write("status/backup.json", json.dumps({"ran": "2026-11-03T14:00:05Z", "result": "volume absent",
                                                     "last_success": 1792945851}))
        self.write("disabled/com.helm.doorbook-listings.plist", "<plist/>")
        self.write("status/doorbook-listings.json", json.dumps({"last_run": "2026-11-01T09:01:01Z", "result": "fail",
                                                         "failures": 1}))
        self.write("status/ci-health.json", json.dumps({
            "routine": "ci-health", "last_run": "2026-11-04T12:00:00Z", "result": "flagged", "failures": 2,
            "problems": ['keel: "CI" failed on main, 2 hours ago', 7, "compiler: job queued\nsecond line", " "],
            "fingerprint": "abc"}))
        status, body = get("/api/background")
        self.assertEqual(status, 200)
        self.assertEqual([r["name"] for r in body["routines"]],
                         ["integrity-check", "capture", "money", "doorbook-listings", "doorbook-market", "doorbook-debrief", "doorbook-health", "doorbook-cycle-review", "doorbook-year-review", "crash-watch", "backup", "ci-health",
                          "service-health", "doctor", "branch-hygiene"])

        capture = self.routine(body, "capture")
        self.assertEqual((capture["result"], capture["result_text"], capture["loaded"], capture["running"]),
                         ("pass", "pass", True, False))
        self.assertEqual(capture["last_success"], "2026-11-04T12:25:12+00:00")
        self.assertIsNotNone(capture["next_run"])
        self.assertEqual(capture["schedule"], "every 30m")

        ci = self.routine(body, "ci-health")
        self.assertEqual((ci["result"], ci["result_text"]), ("fail", "flagged"))
        self.assertEqual(ci["problems"], ['keel: "CI" failed on main, 2 hours ago', "compiler: job queued"])
        self.assertEqual(capture["problems"], [])

        backup = self.routine(body, "backup")
        self.assertEqual((backup["result"], backup["result_text"]), ("fail", "volume absent"))
        self.assertEqual(backup["last_run"], "2026-11-03T14:00:05+00:00")
        self.assertEqual(backup["last_success"], "2026-10-25T16:30:51+00:00")

        paused = self.routine(body, "doorbook-listings")
        self.assertEqual((paused["result"], paused["result_text"], paused["paused"], paused["loaded"]),
                         ("paused", "fail", True, False))
        self.assertIsNone(paused["next_run"])

        never = self.routine(body, "integrity-check")
        self.assertEqual((never["result"], never["running"], never["last_exit"]), ("unknown", True, 1))
        self.assertEqual((never["project"], never["command"], never["pid"]),
                         ("helm", "runner/routines/integrity-check.sh", 512))
        self.assertTrue(never["does"])

        # The services are helm's own spec's, and a loaded com.helm.* job no spec declares.
        self.assertEqual([(s["name"], s["listed"], s["last_exit"]) for s in body["services"]],
                         [("caffeinate", True, 0), ("dashboard", True, -15), ("orphan", False, None)])
        self.assertEqual([(s["project"], s["command"], s["pid"], s["runs"]) for s in body["services"]],
                         [("helm", "caffeinate -ims", 901, "keep-alive"),
                          ("helm", "dashboard/serve.py --no-open", 900, "keep-alive"),
                          (None, None, None, None)])
        dashboard = body["services"][1]
        self.assertEqual((dashboard["ports"], dashboard["tailscale"]), ([8642, 8644], {"https": 8643, "to": 8644}))
        self.assertEqual(dashboard["health"], {"state": "unhealthy", "ok": False, "url": "http://127.0.0.1:8642/api/health",
                                               "error": "ConnectionRefusedError", "restarts_1h": 2,
                                               "tailscale_mapped": True, "checked": "2026-11-04T12:20:00+00:00"})
        self.assertIsNone(body["services"][0]["health"])

    def test_the_log_tail_is_the_last_forty_lines_of_the_newer_log(self) -> None:
        now = time.time()
        self.write("logs/com.helm.capture.out", "old out\n", mtime=now - 600)
        self.write("logs/com.helm.capture.err", "".join(f"line {n}\n" for n in range(100)), mtime=now - 60)
        capture = self.routine(get("/api/background")[1], "capture")
        self.assertEqual(capture["log_tail"], [f"line {n}" for n in range(60, 100)])
        self.assertIsNotNone(capture["log_updated"])
        self.assertEqual(self.routine(get("/api/background")[1], "backup")["log_tail"], [])

    def test_launchctl_output_is_parsed_into_jobs(self) -> None:
        jobs = machine.parse_launchctl("PID\tStatus\tLabel\n-\t0\tcom.helm.capture\n88791\t-15\tcom.helm.dashboard\n"
                                       "garbage\n")
        self.assertEqual(jobs["com.helm.capture"], machine.LaunchdJob("com.helm.capture", None, 0))
        self.assertEqual(jobs["com.helm.dashboard"], machine.LaunchdJob("com.helm.dashboard", 88791, -15))
        self.assertEqual(len(jobs), 2)


class DevicesTabTest(TabTest):
    TAILNET = {
        "Self": {"DNSName": "studio-desk.example.ts.net.", "HostName": "Studio Desk", "Online": True,
                 "LastSeen": "0001-01-01T00:00:00Z"},
        "Peer": {"k1": {"DNSName": "travel-laptop.example.ts.net.", "HostName": "Travel-Laptop", "Online": False,
                        "LastSeen": "2026-11-03T21:14:00Z"}},
    }

    def by_title(self) -> dict[str, dict]:
        status, body = get("/api/devices")
        self.assertEqual(status, 200)
        return {d["title"]: d for d in body["devices"]}

    def test_device_notes_joined_to_presence_on_the_tailnet_name(self) -> None:
        self.tailnet = machine.Tailnet(self.TAILNET, None)
        found = self.by_title()
        self.assertEqual(sorted(found), ["Desk display", "Studio desk Mac", "Travel laptop"])
        mac = found["Studio desk Mac"]
        self.assertEqual(mac["presence"], {"online": True, "last_seen": None})
        self.assertEqual(mac["specs"], {"chip": "M5 Max", "memory": "64 GB", "storage": "2 TB"})
        self.assertEqual((mac["kind"], mac["t3"], mac["purchased"], mac["warranty_until"]),
                         ("desktop", "host", "2026-09-23", "2029-09-23"))
        self.assertEqual(mac["path"], "Atlas/Life/Devices/Studio desk Mac.md")
        self.assertEqual(found["Travel laptop"]["presence"], {"online": False, "last_seen": "2026-11-03T21:14:00Z"})
        self.assertIsNone(found["Desk display"]["presence"])

    def test_usage_is_shown_on_this_machine_alone(self) -> None:
        self.tailnet = machine.Tailnet(self.TAILNET, None)
        history.record({"at": "2026-11-04T19:00:00Z", "cpu": 0.25, "memory": 40})
        self.addCleanup(history._points.clear)
        found = self.by_title()
        self.assertEqual(found["Studio desk Mac"]["usage"],
                         {**self.usage, "history": [{"at": "2026-11-04T19:00:00Z", "cpu": 0.25, "memory": 40}]})
        self.assertIsNone(found["Travel laptop"]["usage"])
        self.assertIsNone(found["Desk display"]["usage"])

    def test_a_sample_measures_cpu_from_the_ticks_before_it(self) -> None:
        ticks = iter([(130, 60, 860, 0), None])
        for name, value in (("cpu_ticks", lambda: next(ticks)), ("memory_now", lambda: 7), ("gpu_now", lambda: 0.36)):
            self.addCleanup(setattr, machine, name, getattr(machine, name))
            setattr(machine, name, value)
        first, after = history.sample((100, 50, 800, 0), 1793820000)
        self.assertEqual(first, {"at": "2026-11-04T19:20:00Z", "cpu": 0.4, "gpu": 0.36, "memory": 7})
        # A failed tick read is a gap in CPU and the next sample starts over.
        second, after = history.sample(after, 1793820010)
        self.assertEqual((second["cpu"], second["memory"], after), (None, 7, None))

    def test_without_the_tailnet_no_device_is_known_to_be_this_machine(self) -> None:
        self.assertTrue(all(d["usage"] is None for d in self.by_title().values()))

    def test_vm_stat_is_counted_the_way_activity_monitor_counts_memory_used(self) -> None:
        counts = machine.parse_vm_stat(
            "Mach Virtual Memory Statistics: (page size of 16384 bytes)\nPages free:  149504.\n"
            "Pages wired down:  302206.\nPages purgeable:  75801.\n\"Translation faults\":  11620813642.\n"
            "Anonymous pages:  2389532.\nPages occupied by compressor:  44300.\n")
        self.assertEqual(counts["page size"], 16384)
        self.assertEqual(counts["translation faults"], 11620813642)
        self.assertEqual(machine.memory_used(counts), (2389532 - 75801 + 302206 + 44300) * 16384)
        self.assertIsNone(machine.memory_used({"page size": 16384}))
        self.assertEqual(machine.busy_share((100, 50, 800, 0), (130, 60, 860, 0)), 0.4)
        self.assertIsNone(machine.busy_share((100, 50, 800, 0), (100, 50, 800, 0)))
        self.assertIsNone(machine.busy_share((100, 50, 800, 0), (90, 50, 900, 0)))
        self.assertEqual(machine.parse_boottime("{ sec = 1792341278, usec = 417449 } Sun Oct 18"), 1792341278)

    def test_gpu_use_is_the_busiest_accelerator_the_driver_reports(self) -> None:
        import plistlib
        raw = plistlib.dumps([
            {"PerformanceStatistics": {"Device Utilization %": 36, "Renderer Utilization %": 35}},
            {"PerformanceStatistics": {"Device Utilization %": 80}},
            {"PerformanceStatistics": {"Device Utilization %": 140}},
            {"model": "no statistics"},
        ])
        self.assertEqual(machine.parse_gpu(raw), 0.8)
        self.assertIsNone(machine.parse_gpu(plistlib.dumps([{"model": "no statistics"}])))
        self.assertIsNone(machine.parse_gpu(b"not a plist"))

    def test_no_tailnet_means_no_presence_and_says_why(self) -> None:
        status, body = get("/api/devices")
        self.assertEqual(body["tailnet_error"], "no tailnet in the tests")
        self.assertTrue(all(d["presence"] is None for d in body["devices"]))

    def test_a_name_the_tailnet_does_not_know_is_offline_never_seen(self) -> None:
        self.tailnet = machine.Tailnet({"Self": {}, "Peer": {}}, None)
        self.assertEqual(self.by_title()["Travel laptop"]["presence"], {"online": False, "last_seen": None})

    def test_a_bad_note_is_validated_not_fatal(self) -> None:
        (self.vault / "Atlas" / "Life" / "Devices" / "Odd.md").write_text(
            "---\ntype: device\ntitle: Odd\nkind: toaster\nspecs: lots\npurchased: last spring\n---\n")
        odd = self.by_title()["Odd"]
        self.assertEqual(odd["kind"], "toaster")
        self.assertIsNone(odd["specs"])
        self.assertIsNone(odd["purchased"])
        self.assertEqual(len(odd["problems"]), 3)


if __name__ == "__main__":
    unittest.main()
