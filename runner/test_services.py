"""Service specs, the catalog, the plists, install and the health probe, all without launchd.

Every spec is written into a temporary folder, every machine answer is a function the test
hands in, and plists are read back with `plistlib` the way launchd reads them. Repo names
and ports are the demo cast's.

    python3 -m unittest runner/test_services.py
"""
from __future__ import annotations

import json
import os
import plistlib
import stat
import subprocess
import sys
import tempfile
import textwrap
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import launchd  # noqa: E402
import service_run  # noqa: E402
import services  # noqa: E402

NOW = datetime(2026, 9, 20, 12, 0, tzinfo=timezone.utc)


class Folder(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.projects = self.root / "Projects"
        self.state = self.root / "state"
        self.engine = self.root / "engine"
        self.home = self.root / "home"
        for folder in (self.projects, self.state, self.engine, self.home):
            folder.mkdir()
        (self.engine / "models.json").write_text(json.dumps({"routines": {"capture": {"schedule": "every 30m"}}}))

    def repo(self, name: str, spec: str, programs: tuple[str, ...] = ("serve.py",)) -> Path:
        repo = self.projects / name
        repo.mkdir(parents=True, exist_ok=True)
        (repo / services.SPEC_FILE).write_text(textwrap.dedent(spec))
        for program in programs:
            path = repo / program
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("#!/bin/sh\n")
            path.chmod(path.stat().st_mode | stat.S_IXUSR)
        return repo

    def registered(self, name: str, spec: str) -> Path:
        folder = self.state / "services"
        folder.mkdir(exist_ok=True)
        path = folder / f"{name}.toml"
        path.write_text(textwrap.dedent(spec))
        return path

    def catalog(self) -> services.Catalog:
        return services.catalog(self.engine, self.projects, self.state)

    def one(self, spec: str, registered: bool = False) -> services.Service:
        path = self.root / "spec.toml" if registered else self.projects / "keel" / services.SPEC_FILE
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(textwrap.dedent(spec))
        doc = __import__("tomllib").loads(path.read_text())
        [(name, raw)] = doc["service"].items()
        return services.parse(name, raw, path, registered)


class SpecTest(Folder):
    def test_a_repo_spec_runs_in_its_repo_and_belongs_to_it(self) -> None:
        s = self.one("""
            [service.keel]
            program = "./serve.py"
            port = 8700
        """)
        self.assertEqual((s.repo, s.working_dir, s.kind, s.label), ("keel", self.projects / "keel", "keep-alive", "com.helm.keel"))
        self.assertEqual((s.ports, s.throttle_s, s.keep_alive), ((8700,), 15, True))

    def test_a_registered_spec_must_say_where_it_runs_and_may_name_its_repo(self) -> None:
        with self.assertRaisesRegex(services.SpecError, "working_dir"):
            self.one('[service.keel]\nprogram = "python3"\n', registered=True)
        s = self.one('[service.keel]\nrepo = "keel"\nworking_dir = "~/Projects/keel"\nprogram = "python3"\n', registered=True)
        self.assertEqual((s.repo, s.working_dir), ("keel", Path.home() / "Projects/keel"))

    def test_mistakes_are_refused_in_words(self) -> None:
        cases = {
            'program = "a"\ncolour = "red"': "unknown key colour",
            'args = []': "program is required",
            'program = "a"\nport = 1\nports = [2]': "port or ports, not both",
            'program = "a"\nport = 70000': "1 to 65535",
            'program = "a"\nports = [8700]\ntailscale = { https = 8701, to = 8702 }': "not in this service's ports",
            'program = "a"\ntailscale = { https = 8701 }': "needs a port to send to",
            'program = "a"\nschedule = "daily 07:00"\nkeep_alive = true': "keep_alive cannot be true",
            'program = "a"\nkeep_alive = false': "needs a schedule or a socket",
            'program = "a"\nschedule = "daily 07:00"\nsocket = 8700': "schedule or socket, not both",
            'program = "a"\nschedule = "sometimes"': "schedule",
            'program = "a"\nenv = { PATH = "/x" }': "cannot set PATH",
            'program = "a"\nthrottle_s = 0': "positive",
            'program = "a"\nhealth = "/health"': "needs a port",
            'program = "a"\nreplaces = ["com.helm.capture"]': "another com.helm",
            'program = "a"\nprocess_type = "Urgent"': "process_type",
        }
        for body, words in cases.items():
            with self.subTest(body=body):
                with self.assertRaisesRegex(services.SpecError, words):
                    self.one(f"[service.keel]\n{body}\n")
        with self.assertRaisesRegex(services.SpecError, "lowercase"):
            services.parse("Keel", {"program": "a"}, self.root / "x.toml", False)

    def test_health_takes_a_path_a_url_or_a_tcp_port(self) -> None:
        def health(text: str) -> services.Health:
            return self.one(f'[service.keel]\nprogram = "a"\nport = 8700\nhealth = "{text}"\n').health
        self.assertEqual(health("/health"), services.Health("http", "127.0.0.1", 8700, "http://127.0.0.1:8700/health"))
        self.assertEqual(health("http://127.0.0.1:8700/api/health").port, 8700)
        self.assertEqual(health("tcp:8711"), services.Health("tcp", "127.0.0.1", 8711, "tcp://127.0.0.1:8711"))
        self.assertEqual(health("tcp://127.0.0.1:8711").url, "tcp://127.0.0.1:8711")
        with self.assertRaisesRegex(services.SpecError, "health"):
            health("ftp://nope")

    def test_tailscale_sends_to_the_first_port_unless_told(self) -> None:
        s = self.one('[service.keel]\nprogram = "a"\nports = [8700, 8702]\ntailscale = { https = 8701 }\n')
        self.assertEqual(s.tailscale, services.Tailscale(8701, 8700))
        self.assertEqual(s.claimed_ports(), [(8700, "listens"), (8702, "listens"), (8701, "tailscale serve to 8700")])

    def test_a_socket_or_a_schedule_is_its_own_kind(self) -> None:
        sock = self.one('[service.relay]\nprogram = "/bin/sh"\nsocket = { port = 18000 }\n')
        self.assertEqual((sock.kind, sock.socket, sock.keep_alive), ("socket", services.Socket(18000), False))
        timed = self.one('[service.weekly]\nprogram = "a"\nschedule = "weekly sun 08:00"\n')
        self.assertEqual(timed.kind, "timed")


class CatalogTest(Folder):
    def test_specs_are_found_in_helm_in_each_repo_and_registered_by_hand(self) -> None:
        (self.engine / services.SPEC_FILE).write_text('[service.own]\nprogram = "a"\n')
        self.repo("keel", '[service.keel]\nprogram = "./serve.py"\n')
        self.repo("archive", '[service.old]\nprogram = "./serve.py"\n')
        self.repo(".hidden", '[service.hidden]\nprogram = "./serve.py"\n')
        self.registered("compiler", '[service.compiler]\nworking_dir = "/tmp"\nprogram = "a"\n')
        found = self.catalog()
        self.assertEqual([s.name for s in found.services], ["own", "keel", "compiler"])
        self.assertEqual([s.repo for s in found.services], ["engine", "keel", None])
        self.assertEqual(found.errors, ())

    def test_a_name_declared_twice_refuses_both_and_says_where(self) -> None:
        self.repo("keel", '[service.keel]\nprogram = "./serve.py"\n')
        self.registered("keel", '[service.keel]\nworking_dir = "/tmp"\nprogram = "a"\n')
        found = self.catalog()
        self.assertEqual(found.services, ())
        [error] = found.errors
        self.assertIn("declared 2 times", error)
        self.assertIn("keel/helm-services.toml", error)

    def test_a_service_cannot_take_a_routine_s_name(self) -> None:
        self.repo("keel", '[service.capture]\nprogram = "./serve.py"\n')
        found = self.catalog()
        self.assertEqual(found.services, ())
        self.assertIn("routine's name", found.errors[0])

    def test_a_port_two_services_claim_refuses_both_and_keeps_the_rest(self) -> None:
        self.repo("keel", '[service.keel]\nprogram = "./serve.py"\nport = 8700\n')
        self.repo("compiler", '[service.compiler]\nprogram = "./serve.py"\nports = [8710]\ntailscale = { https = 8700 }\n')
        self.repo("lisbon", '[service.lisbon]\nprogram = "./serve.py"\nport = 8720\n')
        found = self.catalog()
        self.assertEqual([s.name for s in found.services], ["lisbon"])
        self.assertEqual(found.errors, ("port 8700 is claimed by compiler (tailscale serve to 8710) and keel (listens); "
                                        "each port belongs to one service",))
        self.assertEqual(found.ports, ((8720, "lisbon", "listens"),))

    def test_a_broken_file_is_an_error_and_the_others_still_load(self) -> None:
        self.repo("keel", "[service.keel\n")
        self.repo("lisbon", '[service.lisbon]\nprogram = "./serve.py"\n[other]\nx = 1\n')
        found = self.catalog()
        self.assertEqual([s.name for s in found.services], ["lisbon"])
        self.assertIn("not readable TOML", found.errors[0])
        self.assertIn("unknown top-level key other", found.errors[1])

    def test_the_registry_describes_each_service_for_the_rest_of_helm(self) -> None:
        self.repo("keel", '[service.keel]\ndoes = "Serves Keel."\nprogram = "./serve.py"\nargs = ["--quiet"]\nport = 8700\nhealth = "/health"\n')
        doc = services.registry(self.engine, self.catalog())
        self.assertEqual(doc["routines"], {"capture": {"schedule": "every 30m"}})
        keel = doc["services"]["keel"]
        self.assertEqual((keel["project"], keel["does"], keel["command"], keel["kind"], keel["health"]),
                         ("keel", "Serves Keel.", ["./serve.py", "--quiet"], "keep-alive", "http://127.0.0.1:8700/health"))


class PlistTest(Folder):
    def read(self, s: services.Service) -> dict:
        return plistlib.loads(services.plist(s, self.engine, self.home).encode())

    def test_a_kept_alive_service_runs_from_its_working_dir_with_its_env(self) -> None:
        repo = self.repo("keel", """
            [service.keel]
            program = "app/serve.py"
            args = ["--port", "8700", "~/keel.db"]
            working_dir = "."
            env = { KEEL_MODE = "fast", WORKERS = 2 }
            process_type = "Interactive"
            port = 8700
        """, programs=("app/serve.py",))
        [s] = self.catalog().services
        job = self.read(s)
        self.assertEqual(job["Label"], "com.helm.keel")
        self.assertEqual(job["ProgramArguments"], [str(repo / "app/serve.py"), "--port", "8700", str(Path.home() / "keel.db")])
        self.assertEqual(job["WorkingDirectory"], str(repo))
        self.assertEqual(job["EnvironmentVariables"]["KEEL_MODE"], "fast")
        self.assertEqual(job["EnvironmentVariables"]["WORKERS"], "2")
        self.assertEqual(job["EnvironmentVariables"]["HOME"], str(self.home))
        self.assertEqual((job["KeepAlive"], job["RunAtLoad"], job["ThrottleInterval"]), (True, True, 15))
        self.assertEqual(job["ProcessType"], "Interactive")
        self.assertTrue(job["StandardErrorPath"].endswith("logs/com.helm.keel.err"))

    def test_a_bare_program_is_found_on_the_job_s_path_now(self) -> None:
        # The program sits only in the job's own ~/.local/bin, so the test passes on any host
        # and proves the job's PATH is searched, not this process's.
        tool = self.home / ".local" / "bin" / "keel-serve"
        tool.parent.mkdir(parents=True, exist_ok=True)
        tool.write_text("#!/bin/sh\n")
        tool.chmod(0o755)
        self.repo("keel", '[service.keel]\nprogram = "keel-serve"\nargs = ["--fast"]\n')
        [s] = self.catalog().services
        self.assertEqual(self.read(s)["ProgramArguments"][:2], [str(tool), "--fast"])

    def test_an_env_file_is_read_at_start_by_the_wrapper_never_copied(self) -> None:
        repo = self.repo("keel", '[service.keel]\nprogram = "./serve.py"\nenv_file = ".env"\n')
        (repo / ".env").write_text("KEEL_TOKEN=secret\n")
        [s] = self.catalog().services
        job = self.read(s)
        argv = job["ProgramArguments"]
        self.assertEqual(argv[1:6], [str(self.engine / "runner" / "service_run.py"), "--env-file", str(repo / ".env"),
                                     "--", str(repo / "./serve.py")])
        self.assertNotIn("secret", services.plist(s, self.engine, self.home))

    def test_a_timed_service_fires_on_its_schedule(self) -> None:
        self.repo("keel", '[service.keel-check]\nprogram = "./serve.py"\nschedule = "weekly sun 08:00"\n')
        [s] = self.catalog().services
        job = self.read(s)
        self.assertEqual(job["StartCalendarInterval"], {"Weekday": 0, "Hour": 8, "Minute": 0})
        self.assertNotIn("KeepAlive", job)

    def test_a_socket_service_is_started_per_connection_with_no_log_on_its_streams(self) -> None:
        self.repo("keel", '[service.keel-relay]\nprogram = "/bin/sh"\nargs = ["-c", "cat"]\nsocket = { port = 18000 }\n')
        [s] = self.catalog().services
        job = self.read(s)
        self.assertEqual(job["Sockets"], {"Listener": {"SockNodeName": "127.0.0.1", "SockServiceName": "18000"}})
        self.assertEqual(job["inetdCompatibility"], {"Wait": False})
        for key in ("KeepAlive", "StandardOutPath", "StandardErrorPath"):
            self.assertNotIn(key, job)


class FakeMachine:
    def __init__(self, agents: Path, home: Path) -> None:
        self.calls: list[list[str]] = []
        self.jobs: dict = {}
        self.serve: dict | None = {"Web": {}}
        self.answers: dict[str, tuple] = {}
        self.ages: dict[int, int] = {}
        self.booted: datetime | None = None
        self.machine = services.Machine(agents=agents, home=home, run=self.run, jobs=lambda: self.jobs,
                                        reach=lambda h: self.answers.get(h.url, (True, 200, 2, None)),
                                        serve_status=lambda: self.serve, age=lambda pid: self.ages.get(pid, 86400),
                                        boot=lambda: self.booted, sleep=lambda s: None)

    def run(self, argv: list[str]) -> tuple[int, str]:
        self.calls.append(argv)
        if argv[:2] == ["launchctl", "bootstrap"]:
            label = Path(argv[3]).stem
            self.jobs[label] = services.LaunchdJob(100, None)
        return 0, ""


class InstallTest(Folder):
    def setUp(self) -> None:
        super().setUp()
        self.agents = self.home / "Library" / "LaunchAgents"
        self.fake = FakeMachine(self.agents, self.home)
        patcher = mock.patch.dict(os.environ, {"HELM_STATE": str(self.state)})
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_install_writes_loads_maps_tailscale_and_removes_what_it_replaces(self) -> None:
        self.repo("keel", '[service.keel]\nprogram = "./serve.py"\nport = 8700\ntailscale = { https = 8701 }\n'
                          'replaces = ["dev.example.keel"]\n')
        self.agents.mkdir(parents=True)
        (self.agents / "dev.example.keel.plist").write_text("<plist/>")
        self.fake.jobs["dev.example.keel"] = services.LaunchdJob(5, None)
        [s] = self.catalog().services
        out: list[str] = []
        with mock.patch.object(services, "tailscale_bin", lambda: "/bin/tailscale"):
            self.assertTrue(services.install(s, self.engine, self.fake.machine, out.append))
        self.assertFalse((self.agents / "dev.example.keel.plist").exists())
        self.assertTrue((self.agents / "com.helm.keel.plist").exists())
        self.assertIn(["/bin/tailscale", "serve", "--bg", "--https=8701", "http://127.0.0.1:8700"], self.fake.calls)
        self.assertEqual(out[0], "removed dev.example.keel, which keel replaces")
        self.assertTrue(out[1].startswith("installed com.helm.keel"))

    def test_a_mapping_already_in_place_is_left_alone(self) -> None:
        self.repo("keel", '[service.keel]\nprogram = "./serve.py"\nport = 8700\ntailscale = { https = 8701 }\n')
        self.fake.serve = {"Web": {"mac.example.ts.net:8701": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:8700"}}}}}
        [s] = self.catalog().services
        self.assertTrue(services.install(s, self.engine, self.fake.machine, lambda line: None))
        self.assertFalse(any("serve" in call for call in self.fake.calls))

    def test_a_missing_program_installs_nothing(self) -> None:
        self.repo("keel", '[service.keel]\nprogram = "./nope.py"\n', programs=())
        [s] = self.catalog().services
        out: list[str] = []
        self.assertFalse(services.install(s, self.engine, self.fake.machine, out.append))
        self.assertIn("not found or not executable", out[0])
        self.assertFalse(self.agents.exists())

    def test_an_agent_nothing_declares_is_an_orphan_but_a_paused_routine_is_not(self) -> None:
        self.repo("keel", '[service.keel]\nprogram = "./serve.py"\n')
        self.agents.mkdir(parents=True)
        for label in ("com.helm.keel", "com.helm.capture", "com.helm.caffeinate", "com.helm.oldthing", "dev.example.x"):
            (self.agents / f"{label}.plist").write_text("<plist/>")
        (self.state / "disabled").mkdir()
        (self.state / "disabled" / "com.helm.paused.plist").write_text("<plist/>")
        self.fake.jobs["com.helm.paused"] = services.LaunchdJob(None, 0)
        self.fake.jobs["com.helm.loadedonly"] = services.LaunchdJob(9, 0)
        found = self.catalog()
        self.assertEqual(services.orphans(found, {"capture"}, self.fake.machine, self.state / "disabled"),
                         ["com.helm.caffeinate", "com.helm.loadedonly", "com.helm.oldthing"])

    def test_uninstall_unloads_removes_and_unmaps(self) -> None:
        self.repo("keel", '[service.keel]\nprogram = "./serve.py"\nport = 8700\ntailscale = { https = 8701 }\n')
        self.agents.mkdir(parents=True)
        (self.agents / "com.helm.keel.plist").write_text("<plist/>")
        self.fake.jobs["com.helm.keel"] = services.LaunchdJob(5, None)
        self.fake.serve = {"Web": {"mac.example.ts.net:8701": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:8700"}}}}}
        [s] = self.catalog().services
        with mock.patch.object(services, "tailscale_bin", lambda: "/bin/tailscale"):
            services.uninstall(s, self.fake.machine, lambda line: None)
        self.assertFalse((self.agents / "com.helm.keel.plist").exists())
        self.assertIn(["/bin/tailscale", "serve", "--https=8701", "off"], self.fake.calls)


class ProbeTest(Folder):
    def setUp(self) -> None:
        super().setUp()
        self.fake = FakeMachine(self.home / "agents", self.home)
        self.repo("keel", """
            [service.keel]
            program = "./serve.py"
            port = 8700
            health = "/health"
            tailscale = { https = 8701 }

            [service.keel-check]
            program = "./serve.py"
            schedule = "daily 07:00"

            [service.keel-relay]
            program = "/bin/sh"
            socket = 18000
        """)
        self.found = self.catalog()

    def probe(self, history: dict | None = None, now: datetime = NOW) -> tuple[dict, dict, list[str]]:
        return services.probe(self.found, self.fake.machine, history or {}, now)

    def test_states_from_launchd_and_the_health_address(self) -> None:
        records, _, lines = self.probe()
        self.assertEqual({n: r["state"] for n, r in records.items()},
                         {"keel": "not loaded", "keel-check": "not loaded", "keel-relay": "not loaded"})
        self.assertEqual(len(lines), 3)

        self.fake.jobs = {"com.helm.keel": services.LaunchdJob(None, -15),
                          "com.helm.keel-check": services.LaunchdJob(None, 1),
                          "com.helm.keel-relay": services.LaunchdJob(None, 0)}
        records, _, lines = self.probe()
        self.assertEqual({n: r["state"] for n, r in records.items()},
                         {"keel": "down", "keel-check": "failed", "keel-relay": "idle"})
        self.assertIn("keel: not running (last exit -15)", lines[0])
        self.assertIsNone(records["keel"]["health"])

        self.fake.jobs["com.helm.keel"] = services.LaunchdJob(42, -15)
        self.fake.jobs["com.helm.keel-check"] = services.LaunchdJob(None, 0)
        self.fake.answers["http://127.0.0.1:8700/health"] = (False, None, None, "ConnectionRefusedError")
        records, _, lines = self.probe()
        self.assertEqual((records["keel"]["state"], records["keel-check"]["state"]), ("unhealthy", "idle"))
        self.assertEqual(lines, ["keel: running but http://127.0.0.1:8700/health does not answer (ConnectionRefusedError)"])

    def test_a_process_under_three_minutes_old_that_does_not_answer_yet_is_starting(self) -> None:
        self.fake.serve = None
        self.fake.jobs = {"com.helm.keel": services.LaunchdJob(42, None), "com.helm.keel-check": services.LaunchdJob(None, 0),
                          "com.helm.keel-relay": services.LaunchdJob(None, 0)}
        self.fake.answers["http://127.0.0.1:8700/health"] = (False, None, None, "ConnectionRefusedError")
        self.fake.ages[42] = 40
        records, _, lines = self.probe()
        self.assertEqual((records["keel"]["state"], lines), ("starting", []))
        self.fake.ages[42] = 400
        self.assertEqual(self.probe()[0]["keel"]["state"], "unhealthy")

    def test_the_age_of_a_process_is_read_from_ps(self) -> None:
        for text, seconds in (("01:31", 91), ("02:00:05", 7205), ("3-01:00:00", 262800)):
            with mock.patch.object(services, "run_command", lambda argv, t=text: (0, f"  {t}\n")):
                self.assertEqual(services.process_age(1), seconds)
        with mock.patch.object(services, "run_command", lambda argv: (1, "")):
            self.assertIsNone(services.process_age(1))

    def test_a_missing_tailscale_mapping_is_a_problem_once_the_service_is_up(self) -> None:
        self.fake.jobs = {"com.helm.keel": services.LaunchdJob(42, None), "com.helm.keel-check": services.LaunchdJob(None, 0),
                          "com.helm.keel-relay": services.LaunchdJob(None, 0)}
        records, _, lines = self.probe()
        self.assertEqual(records["keel"]["state"], "up")
        self.assertEqual(records["keel"]["tailscale"], {"https": 8701, "to": 8700, "present": False})
        self.assertEqual(lines, ["keel: tailscale serve has no https 8701 to 127.0.0.1:8700"])
        self.fake.serve = None  # tailscale could not be asked: not judged
        self.assertEqual(self.probe()[2], [])

    def test_new_pids_within_the_hour_count_as_restarts(self) -> None:
        others = {"com.helm.keel-check": services.LaunchdJob(None, 0), "com.helm.keel-relay": services.LaunchdJob(None, 0)}
        self.fake.serve = None
        history: dict = {}
        for minute, pid in ((0, 10), (5, 10), (10, 11), (15, 12), (20, 13)):
            self.fake.jobs = {"com.helm.keel": services.LaunchdJob(pid, -15), **others}
            records, history, lines = self.probe(history, NOW + timedelta(minutes=minute))
        self.assertEqual(records["keel"]["restarts_1h"], 3)
        self.assertEqual(lines, ["keel: restarted 3 times in the last hour (last exit -15)"])
        records, history, _ = self.probe(history, NOW + timedelta(minutes=95))
        self.assertEqual(records["keel"]["restarts_1h"], 0)
        self.assertEqual(len(history["keel"]), 1)

    def test_a_reboot_is_not_a_restart(self) -> None:
        others = {"com.helm.keel-check": services.LaunchdJob(None, 0), "com.helm.keel-relay": services.LaunchdJob(None, 0)}
        self.fake.serve = None
        history: dict = {}
        # Three boots in twenty minutes: each starts keel again with a new pid.
        for minute, pid in ((0, 10), (10, 11), (20, 12)):
            self.fake.booted = NOW + timedelta(minutes=minute - 1)
            self.fake.jobs = {"com.helm.keel": services.LaunchdJob(pid, 0), **others}
            records, history, lines = self.probe(history, NOW + timedelta(minutes=minute))
        self.assertEqual((records["keel"]["restarts_1h"], lines), (0, []))
        self.assertEqual(history["keel"], [[services.stamp(NOW + timedelta(minutes=20)), 12]])
        # A crash after the last boot still counts.
        for minute, pid in ((25, 13), (30, 14), (35, 15)):
            self.fake.jobs = {"com.helm.keel": services.LaunchdJob(pid, -15), **others}
            records, history, lines = self.probe(history, NOW + timedelta(minutes=minute))
        self.assertEqual(records["keel"]["restarts_1h"], 3)

    def test_the_boot_time_is_read_from_sysctl(self) -> None:
        out = "{ sec = 1797558513, usec = 472808 } Thu Dec 17 20:48:33 2026"
        with mock.patch.object(services, "run_command", lambda argv: (0, out)):
            self.assertEqual(services.boot_time(), datetime.fromtimestamp(1797558513, timezone.utc))

    def test_the_routine_writes_its_status_and_fails_only_on_a_broken_catalog(self) -> None:
        code, _ = services.record_probe(self.found, self.fake.machine, self.state, NOW)
        doc = json.loads((self.state / "status" / "service-health.json").read_text())
        self.assertEqual((code, doc["result"], doc["routine"]), (0, "pass", "service-health"))
        self.assertEqual(set(doc["services"]), {"keel", "keel-check", "keel-relay"})
        self.assertEqual(len(doc["problems"]), 3)
        broken = services.Catalog(self.found.services, ("a spec is broken",))
        code, lines = services.record_probe(broken, self.fake.machine, self.state, NOW)
        self.assertEqual((code, lines[0]), (1, "a spec is broken"))
        self.assertEqual(json.loads((self.state / "status" / "service-health.json").read_text())["result"], "fail")


class ServiceRunTest(unittest.TestCase):
    def test_the_env_file_grammar(self) -> None:
        self.assertEqual(service_run.parse(textwrap.dedent("""
            # a comment
            KEEL_TOKEN=abc
            export KEEL_URL="http://127.0.0.1:8700"
            QUOTED='a # b'
            TRAILING=value # note
            not a line
        """)), {"KEEL_TOKEN": "abc", "KEEL_URL": "http://127.0.0.1:8700", "QUOTED": "a # b", "TRAILING": "value"})

    def test_it_loads_the_file_then_becomes_the_program(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            env = Path(tmp) / ".env"
            env.write_text("KEEL_TOKEN=abc\n")
            done = subprocess.run([sys.executable, str(HERE / "service_run.py"), "--env-file", str(env), "--",
                                   "sh", "-c", 'printf %s "$KEEL_TOKEN"'], capture_output=True, text=True, timeout=10)
            self.assertEqual((done.returncode, done.stdout), (0, "abc"))
            missing = subprocess.run([sys.executable, str(HERE / "service_run.py"), "--env-file", str(env) + ".gone", "--",
                                      "true"], capture_output=True, text=True, timeout=10)
            self.assertEqual(missing.returncode, 78)
            self.assertIn("cannot read the env file", missing.stderr)


class HelmsOwnSpecTest(unittest.TestCase):
    def test_helm_s_own_services_parse_and_claim_no_port_twice(self) -> None:
        found = services.build([(HERE.parent / services.SPEC_FILE, False)], services.routine_names(HERE.parent))
        self.assertEqual(found.errors, ())
        self.assertEqual([s.name for s in found.services], ["dashboard", "caffeinate"])
        dashboard = found.by_name()["dashboard"]
        self.assertEqual((dashboard.ports, dashboard.tailscale), ((8642, 8644), services.Tailscale(8643, 8644)))
        self.assertEqual(launchd.PREFIX + "dashboard", dashboard.label)


if __name__ == "__main__":
    unittest.main()
