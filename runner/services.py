#!/usr/bin/env python3
"""Services: long-running processes any repo declares in a spec, run by launchd under helm.

A spec is a TOML file of `[service.<name>]` tables. helm finds specs in three places, every
time it looks, so nothing keeps a list of them:

    <helm>/helm-services.toml               helm's own services
    ~/Projects/<repo>/helm-services.toml    a repo's services, committed in that repo
    ~/.helm/services/*.toml                 registered by hand, for a spec that must not
                                            be committed (a public repo, a private port)

From the specs it builds one catalog: every service, labelled `com.helm.<name>`, every port
in one registry, and every mistake as an error line. A service whose spec is broken, or
whose name or port another service also claims, is left out of the catalog and named in
the errors, so one bad spec never stops the others.

    runner/services.py list                  one row per service
    runner/services.py ports                 the port registry
    runner/services.py check                 the errors, exit 1 if any
    runner/services.py plist <name>          the plist launchd would get
    runner/services.py install [<name>...]   generate, load, map tailscale serve
    runner/services.py uninstall [<name>...] unload, remove, unmap
    runner/services.py restart <name>        kill and start again
    runner/services.py status [<name>...]    probe now, print, write nothing
    runner/services.py probe --status        what the service-health routine runs

`install` and `uninstall` with no names act on every service, and `install` then removes any
`com.helm.*` agent that is neither a routine in models.json nor a service in the catalog, so
what is loaded is exactly what is declared. The spec format is in runner/README.md.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time
import tomllib
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Callable

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import launchd  # noqa: E402
from schedule import parse_schedule  # noqa: E402

ENGINE = HERE.parent
SPEC_FILE = "helm-services.toml"
NAME = re.compile(r"^[a-z0-9][a-z0-9-]{0,62}$")
LABEL = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,200}$")
PROCESS_TYPES = ("Background", "Standard", "Adaptive", "Interactive")
LOOPBACK = "127.0.0.1"
PROBE_TIMEOUT_S = 3
CRASH_LOOP = 3
HISTORY = timedelta(hours=1)
# A process younger than this whose health address does not answer yet is starting, not
# broken: the dashboard runs its checks and a build before it listens.
STARTING_S = 180

KEYS = {"does", "why", "writes", "repo", "program", "args", "working_dir", "env_file", "env",
        "keep_alive", "throttle_s", "schedule", "socket", "port", "ports", "health",
        "tailscale", "process_type", "replaces"}


def state_home() -> Path:
    return Path(os.environ.get("HELM_STATE") or Path.home() / ".helm").expanduser()


def projects_home() -> Path:
    return Path(os.environ.get("HELM_PROJECTS") or Path.home() / "Projects").expanduser()


# --- The spec ---------------------------------------------------------------------------------

@dataclass(frozen=True)
class Socket:
    """launchd listens and starts the program per connection, the socket on stdin and stdout
    (inetd style). Nothing runs between connections."""
    port: int
    host: str = LOOPBACK


@dataclass(frozen=True)
class Health:
    """`http`: a GET that answers 2xx or 3xx. `tcp`: a connect that succeeds."""
    kind: str
    host: str
    port: int
    url: str

    def __str__(self) -> str:
        return self.url


@dataclass(frozen=True)
class Tailscale:
    """`tailscale serve --bg --https=<https> http://127.0.0.1:<to>`."""
    https: int
    to: int


@dataclass(frozen=True)
class Service:
    name: str
    source: Path
    repo: str | None
    program: str
    args: tuple[str, ...]
    working_dir: Path
    env: tuple[tuple[str, str], ...] = ()
    env_file: Path | None = None
    keep_alive: bool = True
    throttle_s: int = 15
    schedule: str | None = None
    socket: Socket | None = None
    ports: tuple[int, ...] = ()
    health: Health | None = None
    tailscale: Tailscale | None = None
    process_type: str | None = None
    replaces: tuple[str, ...] = ()
    does: str | None = None
    why: str | None = None
    writes: str | None = None

    @property
    def label(self) -> str:
        return launchd.PREFIX + self.name

    @property
    def kind(self) -> str:
        if self.socket is not None:
            return "socket"
        if self.schedule is not None:
            return "timed"
        return "keep-alive"

    def claimed_ports(self) -> list[tuple[int, str]]:
        """Every port this service holds, and what for."""
        out = [(p, "listens") for p in self.ports]
        if self.socket is not None:
            out.append((self.socket.port, "socket"))
        if self.tailscale is not None:
            out.append((self.tailscale.https, f"tailscale serve to {self.tailscale.to}"))
        return out


class SpecError(ValueError):
    pass


def tilde(path: Path) -> str:
    try:
        return f"~/{path.relative_to(Path.home())}"
    except ValueError:
        return str(path)


def expand(token: str, base: Path) -> str:
    """`~` is home. A relative token with a slash in it is joined to `base`. A bare word
    (`python3`, `--no-open`) and an absolute path stay as they are."""
    if token == "~" or token.startswith("~/"):
        return str(Path(token).expanduser())
    if "/" in token and not token.startswith("/"):
        return str(base / token)
    return token


def place(path: str, base: Path) -> Path:
    """A value that is always a path (working_dir, env_file): `~` is home, an absolute path
    stays, anything else is relative to `base`."""
    if path == "~" or path.startswith("~/"):
        return Path(path).expanduser()
    return Path(path) if path.startswith("/") else (base / path).resolve()


def _port(value: object, what: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or not 1 <= value <= 65535:
        raise SpecError(f"{what} must be a port number from 1 to 65535, not {value!r}")
    return value


def _text(raw: dict, key: str) -> str | None:
    value = raw.get(key)
    if value is None:
        return None
    if not isinstance(value, str) or not value.strip():
        raise SpecError(f"{key} must be a non-empty string")
    return value.strip()


def _health(value: object, ports: tuple[int, ...], sock: Socket | None) -> Health | None:
    """`"http://127.0.0.1:8642/api/health"`, `"/api/health"` (on the first port),
    `"tcp://127.0.0.1:8711"` or `"tcp:8711"`."""
    if value is None:
        return None
    if not isinstance(value, str) or not value.strip():
        raise SpecError("health must be a URL string")
    text = value.strip()
    if text.startswith("/"):
        if not ports:
            raise SpecError("a health path needs a port to ask on")
        text = f"http://{LOOPBACK}:{ports[0]}{text}"
    m = re.fullmatch(r"tcp:(?://)?(?:(?P<host>[^:/]+):)?(?P<port>\d+)/?", text)
    if m:
        port = _port(int(m["port"]), "health's port")
        host = m["host"] or LOOPBACK
        return Health("tcp", host, port, f"tcp://{host}:{port}")
    m = re.fullmatch(r"(?P<scheme>https?)://(?P<host>[^:/]+)(?::(?P<port>\d+))?(?P<path>/.*)?", text)
    if not m:
        raise SpecError(f"health {text!r} is not http://host:port/path, a /path or tcp:port")
    port = _port(int(m["port"]), "health's port") if m["port"] else (443 if m["scheme"] == "https" else 80)
    return Health("http", m["host"], port, text)


def parse(name: str, raw: object, source: Path, registered: bool) -> Service:
    """One `[service.<name>]` table. `source` is the spec file; a repo's specs resolve
    relative paths against the repo, a registered spec has no repo and must say where."""
    if not NAME.match(name):
        raise SpecError("the name must be lowercase letters, digits and hyphens, starting with a letter or digit")
    if not isinstance(raw, dict):
        raise SpecError("must be a table")
    unknown = sorted(set(raw) - KEYS)
    if unknown:
        raise SpecError(f"unknown key{'s' if len(unknown) > 1 else ''} {', '.join(unknown)}")

    root = source.parent
    wd = raw.get("working_dir")
    if wd is not None and (not isinstance(wd, str) or not wd.strip()):
        raise SpecError("working_dir must be a path")
    if registered:
        if wd is None or not (wd.startswith("~") or wd.startswith("/")):
            raise SpecError("a registered spec needs working_dir, starting with ~ or /")
        working_dir = Path(wd).expanduser()
    else:
        working_dir = place(wd, root) if wd else root

    program = _text(raw, "program")
    if program is None:
        raise SpecError("program is required")
    args = raw.get("args", [])
    if not isinstance(args, list) or not all(isinstance(a, str) for a in args):
        raise SpecError("args must be a list of strings")

    env = raw.get("env", {})
    if not isinstance(env, dict) or not all(isinstance(k, str) and isinstance(v, str | int) and not isinstance(v, bool)
                                            for k, v in env.items()):
        raise SpecError("env must be a table of NAME = \"value\"")
    for key in env:
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
            raise SpecError(f"env name {key!r} is not a variable name")
        if key in ("PATH", "HOME"):
            raise SpecError(f"env cannot set {key}; helm sets it for every job")
    env_file = _text(raw, "env_file")

    if "port" in raw and "ports" in raw:
        raise SpecError("give port or ports, not both")
    raw_ports = [raw["port"]] if "port" in raw else raw.get("ports", [])
    if not isinstance(raw_ports, list):
        raise SpecError("ports must be a list of port numbers")
    ports = tuple(_port(p, "port") for p in raw_ports)
    if len(set(ports)) != len(ports):
        raise SpecError("ports lists a port twice")

    sock = None
    if "socket" in raw:
        s = raw["socket"]
        if isinstance(s, int) and not isinstance(s, bool):
            s = {"port": s}
        if not isinstance(s, dict) or set(s) - {"port", "host"} or "port" not in s:
            raise SpecError("socket must be { port = N } or { port = N, host = \"127.0.0.1\" }")
        sock = Socket(_port(s["port"], "socket's port"), str(s.get("host") or LOOPBACK))

    schedule = _text(raw, "schedule")
    if schedule is not None:
        try:
            parse_schedule(schedule)
        except ValueError as e:
            raise SpecError(f"schedule: {e}") from None

    keep_alive = raw.get("keep_alive")
    if keep_alive is not None and not isinstance(keep_alive, bool):
        raise SpecError("keep_alive must be true or false")
    if schedule is not None and sock is not None:
        raise SpecError("give schedule or socket, not both")
    if (schedule is not None or sock is not None) and keep_alive:
        raise SpecError("a service with a schedule or a socket is started by it, so keep_alive cannot be true")
    if schedule is None and sock is None and keep_alive is False:
        raise SpecError("keep_alive = false needs a schedule or a socket to start it")

    throttle = raw.get("throttle_s", 15)
    if isinstance(throttle, bool) or not isinstance(throttle, int) or throttle <= 0:
        raise SpecError("throttle_s must be a positive number of seconds, so a crash loop is bounded")

    health = _health(raw.get("health"), ports, sock)

    tailscale = None
    if "tailscale" in raw:
        t = raw["tailscale"]
        if not isinstance(t, dict) or set(t) - {"https", "to"} or "https" not in t:
            raise SpecError("tailscale must be { https = N } or { https = N, to = M }")
        to = t.get("to", ports[0] if ports else None)
        if to is None:
            raise SpecError("tailscale needs a port to send to: set to, or list ports")
        to = _port(to, "tailscale's to")
        if to not in ports:
            raise SpecError(f"tailscale sends to {to}, which is not in this service's ports")
        tailscale = Tailscale(_port(t["https"], "tailscale's https"), to)

    process_type = _text(raw, "process_type")
    if process_type is not None and process_type not in PROCESS_TYPES:
        raise SpecError(f"process_type must be one of {', '.join(PROCESS_TYPES)}")

    replaces = raw.get("replaces", [])
    if not isinstance(replaces, list) or not all(isinstance(r, str) and LABEL.match(r) for r in replaces):
        raise SpecError("replaces must be a list of launchd labels")
    if any(r.startswith(launchd.PREFIX) and r != launchd.PREFIX + name for r in replaces):
        raise SpecError(f"replaces cannot name another {launchd.PREFIX}* job; uninstall it instead")

    repo = _text(raw, "repo") if registered else root.name

    return Service(
        name=name, source=source, repo=repo, program=program, args=tuple(args), working_dir=working_dir,
        env=tuple((k, str(v)) for k, v in env.items()),
        env_file=place(env_file, working_dir) if env_file else None,
        keep_alive=schedule is None and sock is None, throttle_s=throttle, schedule=schedule, socket=sock,
        ports=ports, health=health, tailscale=tailscale, process_type=process_type,
        replaces=tuple(r for r in replaces if r != launchd.PREFIX + name),
        does=_text(raw, "does"), why=_text(raw, "why"), writes=_text(raw, "writes"))


# --- The catalog ------------------------------------------------------------------------------

@dataclass(frozen=True)
class Catalog:
    services: tuple[Service, ...]
    errors: tuple[str, ...]
    ports: tuple[tuple[int, str, str], ...] = field(default=())   # port, service, what for

    def by_name(self) -> dict[str, Service]:
        return {s.name: s for s in self.services}


def spec_files(engine: Path, projects: Path, state: Path) -> list[tuple[Path, bool]]:
    """(spec file, registered) for every spec, helm's first. Repos are the folders under
    `projects`, skipping `archive/` and dot-folders, as everywhere else in helm."""
    found: list[tuple[Path, bool]] = []
    own = engine / SPEC_FILE
    if own.is_file():
        found.append((own, False))
    if projects.is_dir():
        for repo in sorted(projects.iterdir()):
            spec = repo / SPEC_FILE
            if (repo.is_dir() and repo.name != "archive" and not repo.name.startswith(".")
                    and spec.is_file() and spec.resolve() != own.resolve()):
                found.append((spec, False))
    folder = state / "services"
    if folder.is_dir():
        found += [(p, True) for p in sorted(folder.glob("*.toml"))]
    return found


def build(files: list[tuple[Path, bool]], routines: set[str]) -> Catalog:
    """Parse every spec, then refuse every name or port two services claim. Pure apart from
    reading the files it is handed."""
    parsed: list[Service] = []
    errors: list[str] = []
    for path, registered in files:
        where = tilde(path)
        try:
            doc = tomllib.loads(path.read_text())
        except (OSError, tomllib.TOMLDecodeError) as e:
            errors.append(f"{where}: not readable TOML ({e})")
            continue
        extra = sorted(set(doc) - {"service"})
        if extra:
            errors.append(f"{where}: unknown top-level key {', '.join(extra)}; specs are [service.<name>] tables")
        tables = doc.get("service") or {}
        if not isinstance(tables, dict):
            errors.append(f"{where}: service must be a table of [service.<name>] tables")
            continue
        for name, raw in tables.items():
            try:
                parsed.append(parse(name, raw, path, registered))
            except SpecError as e:
                errors.append(f"{where}: service {name}: {e}")

    by_name: dict[str, list[Service]] = {}
    for s in parsed:
        by_name.setdefault(s.name, []).append(s)
    refused: set[int] = set()
    for name, same in by_name.items():
        if len(same) > 1:
            errors.append(f"service {name} is declared {len(same)} times: "
                          + ", ".join(tilde(s.source) for s in same) + "; names must be unique")
            refused |= {id(s) for s in same}
        if name in routines:
            errors.append(f"service {name} in {tilde(same[0].source)} has a routine's name; "
                          f"both would be labelled {launchd.PREFIX}{name}")
            refused |= {id(s) for s in same}

    holders: dict[int, list[tuple[Service, str]]] = {}
    for s in parsed:
        for port, what in s.claimed_ports():
            holders.setdefault(port, []).append((s, what))
    for port, held in sorted(holders.items()):
        if len({id(s) for s, _ in held}) > 1:
            errors.append(f"port {port} is claimed by " + " and ".join(f"{s.name} ({what})" for s, what in held)
                          + "; each port belongs to one service")
            refused |= {id(s) for s, _ in held}

    kept = tuple(s for s in parsed if id(s) not in refused)
    ports = tuple(sorted((p, s.name, what) for s in kept for p, what in s.claimed_ports()))
    return Catalog(kept, tuple(errors), ports)


def routine_names(engine: Path) -> set[str]:
    try:
        return set(json.loads((engine / "models.json").read_text()).get("routines") or {})
    except (OSError, ValueError):
        return set()


def catalog(engine: Path = ENGINE, projects: Path | None = None, state: Path | None = None) -> Catalog:
    return build(spec_files(engine, projects or projects_home(), state or state_home()), routine_names(engine))


def described(s: Service) -> dict:
    """The service as the rest of helm reads it: the Background tab, the alerts, the fix
    session's brief and the integrity check all take `registry()["services"][name]`."""
    return {
        "project": s.repo, "does": s.does, "why": s.why, "writes": s.writes,
        "command": [s.program, *s.args], "kind": s.kind, "label": s.label,
        "source": tilde(s.source), "working_dir": tilde(s.working_dir),
        "schedule": s.schedule, "ports": list(s.ports),
        "socket": None if s.socket is None else {"host": s.socket.host, "port": s.socket.port},
        "health": None if s.health is None else s.health.url,
        "tailscale": None if s.tailscale is None else {"https": s.tailscale.https, "to": s.tailscale.to},
    }


def registry(engine: Path = ENGINE, found: Catalog | None = None) -> dict:
    """models.json with `services` filled from the catalog. Every reader of the registry
    goes through here, so a service is described in one place: its spec."""
    doc = json.loads((engine / "models.json").read_text())
    found = found or catalog(engine)
    doc["services"] = {s.name: described(s) for s in found.services}
    return doc


# --- The plist --------------------------------------------------------------------------------

def search_path(home: Path) -> str:
    return launchd.job_path(home)


def resolve_program(s: Service, home: Path) -> str | None:
    """The absolute program launchd will start, found now with the PATH the job will have,
    so the plist never depends on how launchd searches. None when it is not there."""
    token = expand(s.program, s.working_dir)
    if "/" in token:
        return token if os.access(token, os.X_OK) and Path(token).is_file() else None
    return shutil.which(token, path=search_path(home))


def job(s: Service, engine: Path, home: Path) -> launchd.Job:
    """The launchd job for a service. An env file is read at every start by
    runner/service_run.py, which then becomes the program, so its secrets never sit in a
    plist under ~/Library/LaunchAgents."""
    program = resolve_program(s, home) or expand(s.program, s.working_dir)
    argv = (program, *(expand(a, s.working_dir) if a.startswith("~") else a for a in s.args))
    if s.env_file is not None:
        python = shutil.which("python3", path=search_path(home)) or "/usr/bin/python3"
        argv = (python, str(engine / "runner" / "service_run.py"), "--env-file", str(s.env_file), "--", *argv)
    if s.socket is not None:
        trigger: launchd.Trigger = launchd.Listener(s.socket.host, s.socket.port)
        when = f"on each connection to {s.socket.host}:{s.socket.port}"
    elif s.schedule is not None:
        trigger, when = launchd.schedule_trigger(s.schedule)
    else:
        trigger, when = launchd.Supervised(s.throttle_s), "at login, restarted if it exits"
    return launchd.Job(s.label, tuple(argv), trigger, when, cwd=s.working_dir, env=s.env,
                       process_type=s.process_type)


def plist(s: Service, engine: Path, home: Path) -> str:
    return launchd.plist(job(s, engine, home), engine, home)


# --- The machine ------------------------------------------------------------------------------

TAILSCALE_APP = Path("/Applications/Tailscale.app/Contents/MacOS/Tailscale")


def tailscale_bin() -> str | None:
    return shutil.which("tailscale") or (str(TAILSCALE_APP) if TAILSCALE_APP.exists() else None)


@dataclass
class Machine:
    """Everything that reaches outside the process, as attributes the tests replace."""
    agents: Path = field(default_factory=lambda: Path.home() / "Library" / "LaunchAgents")
    home: Path = field(default_factory=Path.home)
    run: Callable[[list[str]], tuple[int, str]] = None  # type: ignore[assignment]
    jobs: Callable[[], dict] = None  # type: ignore[assignment]
    reach: Callable[[Health], tuple[bool, int | None, int | None, str | None]] = None  # type: ignore[assignment]
    serve_status: Callable[[], dict | None] = None  # type: ignore[assignment]
    age: Callable[[int], int | None] = None  # type: ignore[assignment]
    boot: Callable[[], datetime | None] = None  # type: ignore[assignment]
    sleep: Callable[[float], None] = time.sleep

    def __post_init__(self) -> None:
        self.run = self.run or run_command
        self.jobs = self.jobs or launchctl_jobs
        self.reach = self.reach or reach
        self.serve_status = self.serve_status or tailscale_serve_status
        self.age = self.age or process_age
        self.boot = self.boot or boot_time


def run_command(argv: list[str]) -> tuple[int, str]:
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired) as e:
        return 1, type(e).__name__
    return r.returncode, (r.stdout + r.stderr).strip()


@dataclass(frozen=True)
class LaunchdJob:
    pid: int | None
    last_exit: int | None


def launchctl_jobs() -> dict[str, LaunchdJob]:
    code, out = run_command(["launchctl", "list"])
    jobs = {}
    for line in out.splitlines()[1:] if code == 0 else []:
        parts = line.split("\t")
        if len(parts) == 3:
            pid, status, label = parts
            jobs[label] = LaunchdJob(int(pid) if pid.lstrip("-").isdigit() else None,
                                     int(status) if status.lstrip("-").isdigit() else None)
    return jobs


def process_age(pid: int) -> int | None:
    """Seconds since the process started, from `ps -o etime` ([[dd-]hh:]mm:ss)."""
    code, out = run_command(["ps", "-o", "etime=", "-p", str(pid)])
    m = re.fullmatch(r"(?:(?:(\d+)-)?(\d+):)?(\d+):(\d+)", out.strip()) if code == 0 else None
    if not m:
        return None
    days, hours, minutes, seconds = (int(g or 0) for g in m.groups())
    return ((days * 24 + hours) * 60 + minutes) * 60 + seconds


def boot_time() -> datetime | None:
    """When this machine last started: `sysctl kern.boottime` on macOS, `btime` in
    /proc/stat on Linux, None when neither answers."""
    code, out = run_command(["sysctl", "-n", "kern.boottime"])
    if code == 0 and (m := re.search(r"sec = (\d+)", out)):
        return datetime.fromtimestamp(int(m.group(1)), timezone.utc)
    try:
        for line in Path("/proc/stat").read_text().splitlines():
            if line.startswith("btime "):
                return datetime.fromtimestamp(int(line.split()[1]), timezone.utc)
    except (OSError, ValueError):
        pass
    return None


def reach(h: Health) -> tuple[bool, int | None, int | None, str | None]:
    """(ok, HTTP status, milliseconds, error)."""
    start = time.monotonic()
    ms = lambda: int((time.monotonic() - start) * 1000)  # noqa: E731
    if h.kind == "tcp":
        try:
            with socket.create_connection((h.host, h.port), timeout=PROBE_TIMEOUT_S):
                return True, None, ms(), None
        except OSError as e:
            return False, None, None, type(e).__name__
    try:
        with urllib.request.urlopen(urllib.request.Request(h.url, method="GET"), timeout=PROBE_TIMEOUT_S) as r:
            return 200 <= r.status < 400, r.status, ms(), None
    except urllib.error.HTTPError as e:
        return False, e.code, ms(), f"HTTP {e.code}"
    except (OSError, ValueError) as e:
        reason = getattr(e, "reason", None)
        return False, None, None, type(reason).__name__ if isinstance(reason, BaseException) else type(e).__name__


def tailscale_serve_status() -> dict | None:
    binary = tailscale_bin()
    if binary is None:
        return None
    code, out = run_command([binary, "serve", "status", "--json"])
    if code != 0:
        return None
    try:
        return json.loads(out or "{}")
    except ValueError:
        return None


def mapped(status: dict | None, t: Tailscale) -> bool | None:
    """Whether `tailscale serve` sends https port `t.https` to loopback port `t.to`. None
    when tailscale could not be asked."""
    if status is None:
        return None
    for host, web in (status.get("Web") or {}).items():
        if not str(host).endswith(f":{t.https}"):
            continue
        for handler in ((web or {}).get("Handlers") or {}).values():
            proxy = str((handler or {}).get("Proxy") or "")
            if re.fullmatch(rf"https?://(127\.0\.0\.1|localhost):{t.to}/?", proxy):
                return True
    return False


# --- Install, uninstall, restart --------------------------------------------------------------

def domain() -> str:
    return f"gui/{os.getuid()}"


def load(m: Machine, label: str, path: Path) -> bool:
    m.run(["launchctl", "bootout", f"{domain()}/{label}"])
    # A bootstrap right after a bootout fails with error 5 while launchd is still tearing
    # the old job down, so retry for a few seconds before calling it a failure.
    for _ in range(8):
        if m.run(["launchctl", "bootstrap", domain(), str(path)])[0] == 0:
            break
        m.sleep(2)
    return m.run(["launchctl", "print", f"{domain()}/{label}"])[0] == 0


def unload(m: Machine, label: str) -> bool:
    """Boot the job out and remove its plist. True if there was anything to remove."""
    path = m.agents / f"{label}.plist"
    held = label in m.jobs()
    m.run(["launchctl", "bootout", f"{domain()}/{label}"])
    existed = path.exists()
    path.unlink(missing_ok=True)
    return held or existed


def install(s: Service, engine: Path, m: Machine, out: Callable[[str], None] = print) -> bool:
    if resolve_program(s, m.home) is None:
        out(f"FAIL  {s.name}: program {s.program} is not found or not executable "
            f"(working_dir {tilde(s.working_dir)})")
        return False
    if not s.working_dir.is_dir():
        out(f"FAIL  {s.name}: working_dir {tilde(s.working_dir)} does not exist")
        return False
    for old in s.replaces:
        if unload(m, old):
            out(f"removed {old}, which {s.name} replaces")
    m.agents.mkdir(parents=True, exist_ok=True)
    (state_home() / "logs").mkdir(parents=True, exist_ok=True)
    path = m.agents / f"{s.label}.plist"
    path.write_text(plist(s, engine, m.home))
    if not load(m, s.label, path):
        out(f"FAIL  {s.label} did not load")
        return False
    out(f"installed {s.label}, {job(s, engine, m.home).when}")
    if s.tailscale is not None and mapped(m.serve_status(), s.tailscale) is not True:
        binary = tailscale_bin()
        if binary is None:
            out(f"FAIL  {s.name}: tailscale is not installed, so https {s.tailscale.https} is not mapped")
            return False
        code, said = m.run([binary, "serve", "--bg", f"--https={s.tailscale.https}",
                            f"http://{LOOPBACK}:{s.tailscale.to}"])
        if code != 0:
            out(f"FAIL  {s.name}: tailscale serve {s.tailscale.https} did not map: {said.splitlines()[-1] if said else code}")
            return False
        out(f"mapped tailscale https {s.tailscale.https} to {LOOPBACK}:{s.tailscale.to}")
    return True


def uninstall(s: Service, m: Machine, out: Callable[[str], None] = print) -> None:
    if unload(m, s.label):
        out(f"removed {s.label}")
    if s.tailscale is not None and mapped(m.serve_status(), s.tailscale):
        binary = tailscale_bin()
        if binary is not None:
            m.run([binary, "serve", f"--https={s.tailscale.https}", "off"])
            out(f"unmapped tailscale https {s.tailscale.https}")


def orphans(found: Catalog, routines: set[str], m: Machine, disabled: Path) -> list[str]:
    """`com.helm.*` agents installed or loaded that nothing declares. A paused routine's plist
    lives in `disabled` instead and is not an orphan."""
    declared = {launchd.PREFIX + n for n in routines} | {s.label for s in found.services}
    on_disk = {p.stem for p in m.agents.glob(f"{launchd.PREFIX}*.plist")} if m.agents.is_dir() else set()
    loaded = {label for label in m.jobs() if label.startswith(launchd.PREFIX)}
    paused = {p.stem for p in disabled.glob("*.plist")} if disabled.is_dir() else set()
    return sorted((on_disk | loaded) - declared - paused)


def restart(s: Service, m: Machine) -> tuple[int, str]:
    return m.run(["launchctl", "kickstart", "-k", f"{domain()}/{s.label}"])


# --- Health -----------------------------------------------------------------------------------

def stamp(dt: datetime) -> str:
    return dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def restarts(history: dict, name: str, pid: int | None, now: datetime,
             boot: datetime | None = None) -> tuple[list, int]:
    """The pids seen for one service in the last hour, oldest first, with this probe's added
    when it differs, and how many times the pid changed in that hour. A process launchd
    restarts after a crash comes back with a new pid, which is the only trace a quick
    restart leaves. Pids seen before the machine last booted are dropped: every service
    starts again with a new pid after a reboot, which is not a crash."""
    cutoff = now - HISTORY
    seen = [e for e in history.get(name) or [] if isinstance(e, list) and len(e) == 2]
    if boot is not None:
        seen = [e for e in seen if datetime.fromisoformat(e[0].replace("Z", "+00:00")) >= boot]
    if pid is not None and (not seen or seen[-1][1] != pid):
        seen.append([stamp(now), pid])
    recent = [e for e in seen if datetime.fromisoformat(e[0].replace("Z", "+00:00")) >= cutoff]
    # Keep the last entry before the window too, so the first change inside it still counts.
    older = [e for e in seen if e not in recent]
    kept = older[-1:] + recent
    return kept, max(0, len(kept) - 1) if older else max(0, len(recent) - 1)


def probe_one(s: Service, jobs: dict, m: Machine, serve: dict | None, history: dict, now: datetime,
              boot: datetime | None = None) -> tuple[dict, list]:
    """One service's record for service-health.json and its new pid history."""
    jd = jobs.get(s.label)
    pid = getattr(jd, "pid", None)
    last_exit = getattr(jd, "last_exit", None)
    kept, changes = restarts(history, s.name, pid, now, boot)
    health = None
    if s.health is not None and (s.kind != "keep-alive" or pid is not None):
        ok, status, ms, error = m.reach(s.health)
        health = {"url": s.health.url, "ok": ok, "status": status, "ms": ms, "error": error}
    if jd is None:
        state = "not loaded"
    elif s.kind == "keep-alive":
        state = "down" if pid is None else "unhealthy" if health is not None and not health["ok"] else "up"
        if state == "unhealthy" and (age := m.age(pid)) is not None and age < STARTING_S:
            state = "starting"
    elif s.kind == "timed":
        state = "up" if pid is not None else "failed" if last_exit not in (None, 0) else "idle"
    else:
        state = "unhealthy" if health is not None and not health["ok"] else "idle"
    tail = None if s.tailscale is None else {"https": s.tailscale.https, "to": s.tailscale.to,
                                             "present": mapped(serve, s.tailscale)}
    record = {"repo": s.repo, "label": s.label, "kind": s.kind, "state": state, "pid": pid,
              "last_exit": last_exit, "restarts_1h": changes, "ports": list(s.ports),
              "health": health, "tailscale": tail, "checked": stamp(now)}
    return record, kept


def problem_of(name: str, r: dict) -> str | None:
    """The one line a record earns, or None when it is healthy."""
    state, health, tail = r["state"], r["health"], r["tailscale"]
    exit_note = f" (last exit {r['last_exit']})" if r["last_exit"] not in (None, 0) else ""
    if state == "not loaded":
        return f"{name}: launchd does not hold {r['label']}; run runner/services.py install {name}"
    if state == "down":
        return f"{name}: not running{exit_note}; read ~/.helm/logs/{r['label']}.err"
    if state == "failed":
        return f"{name}: its last run failed{exit_note}; read ~/.helm/logs/{r['label']}.err"
    if state == "starting":
        return None
    if state == "unhealthy":
        why = health["error"] or (f"HTTP {health['status']}" if health["status"] else "no answer")
        return f"{name}: running but {health['url']} does not answer ({why})"
    if r["restarts_1h"] >= CRASH_LOOP:
        return f"{name}: restarted {r['restarts_1h']} times in the last hour{exit_note}"
    if tail is not None and tail["present"] is False:
        return f"{name}: tailscale serve has no https {tail['https']} to {LOOPBACK}:{tail['to']}"
    return None


def probe(found: Catalog, m: Machine, history: dict, now: datetime) -> tuple[dict, dict, list[str]]:
    """Every service's record, the pid history to keep, and the problem lines (the catalog's
    errors first)."""
    jobs = m.jobs()
    serve = m.serve_status() if any(s.tailscale for s in found.services) else None
    boot = m.boot()
    records, kept = {}, {}
    for s in found.services:
        records[s.name], kept[s.name] = probe_one(s, jobs, m, serve, history, now, boot)
    lines = list(found.errors) + [p for n, r in records.items() if (p := problem_of(n, r))]
    return records, kept, lines


def write_json(path: Path, payload: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(payload, indent=1) + "\n")
    tmp.replace(path)


def read_json(path: Path) -> dict:
    try:
        doc = json.loads(path.read_text())
    except (OSError, ValueError):
        return {}
    return doc if isinstance(doc, dict) else {}


def record_probe(found: Catalog, m: Machine, state: Path, now: datetime) -> tuple[int, list[str]]:
    """What the service-health routine does: probe, keep the history, write the status. The
    result is `fail` only for a broken catalog; a service that is down is that service's
    alert (`service:<name>`), not this routine's failure."""
    import status as status_file
    history_path = state / "services" / "history.json"
    records, kept, lines = probe(found, m, read_json(history_path), now)
    write_json(history_path, kept)
    result = "fail" if found.errors else "pass"
    status_file.write("service-health", result, len(found.errors),
                      {"problems": lines, "services": records}, state=state, now=stamp(now))
    return (1 if found.errors else 0), lines


# --- The command line -------------------------------------------------------------------------

def pick(found: Catalog, names: list[str]) -> list[Service]:
    have = found.by_name()
    missing = [n for n in names if n not in have]
    if missing:
        sys.exit(f"services.py: no service named {', '.join(missing)} in the catalog; "
                 f"runner/services.py list shows them, runner/services.py check the errors")
    return [have[n] for n in names] if names else list(found.services)


def print_errors(found: Catalog) -> None:
    for line in found.errors:
        print(f"FAIL  {line}")


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("list")
    sub.add_parser("ports")
    sub.add_parser("check")
    p = sub.add_parser("plist")
    p.add_argument("name")
    for cmd in ("install", "uninstall", "status"):
        p = sub.add_parser(cmd)
        p.add_argument("names", nargs="*")
        if cmd == "status":
            p.add_argument("--json", action="store_true")
    p = sub.add_parser("restart")
    p.add_argument("name")
    p = sub.add_parser("probe")
    p.add_argument("--status", action="store_true", help="write ~/.helm/status/service-health.json")
    args = ap.parse_args(argv)

    found = catalog()
    m = Machine()
    now = datetime.now(timezone.utc)

    if args.cmd == "list":
        for s in found.services:
            ports = ",".join(str(p) for p, _ in s.claimed_ports()) or "-"
            print(f"{s.name}\t{s.repo or '-'}\t{s.kind}\t{ports}\t{tilde(s.source)}")
        print_errors(found)
        return 1 if found.errors else 0
    if args.cmd == "ports":
        for port, name, what in found.ports:
            print(f"{port}\t{name}\t{what}")
        print_errors(found)
        return 1 if found.errors else 0
    if args.cmd == "check":
        print_errors(found)
        print(f"{'FAIL' if found.errors else 'PASS'}  {len(found.services)} services, "
              f"{len(found.ports)} ports, {len(found.errors)} errors")
        return 1 if found.errors else 0
    if args.cmd == "plist":
        sys.stdout.write(plist(pick(found, [args.name])[0], ENGINE, m.home))
        return 0
    if args.cmd == "install":
        print_errors(found)
        ok = all([install(s, ENGINE, m) for s in pick(found, args.names)])
        if not args.names:
            for label in orphans(found, routine_names(ENGINE), m, state_home() / "disabled"):
                unload(m, label)
                print(f"removed {label}, which no routine or service spec declares")
        return 0 if ok and not found.errors else 1
    if args.cmd == "uninstall":
        for s in pick(found, args.names):
            uninstall(s, m)
        return 0
    if args.cmd == "restart":
        code, said = restart(pick(found, [args.name])[0], m)
        print(said or f"restarted {launchd.PREFIX}{args.name}")
        return code
    if args.cmd == "status":
        chosen = Catalog(tuple(pick(found, args.names)), found.errors if not args.names else (), found.ports)
        records, _, lines = probe(chosen, m, read_json(state_home() / "services" / "history.json"), now)
        if args.json:
            print(json.dumps({"services": records, "problems": lines}, indent=1))
        else:
            for name, r in records.items():
                health = "-" if r["health"] is None else ("ok" if r["health"]["ok"] else "failing")
                print(f"{name}\t{r['state']}\tpid {r['pid'] or '-'}\tlast exit {r['last_exit'] if r['last_exit'] is not None else '-'}"
                      f"\thealth {health}\trestarts {r['restarts_1h']}")
            for line in lines:
                print(f"FAIL  {line}")
        return 1 if lines else 0
    if args.cmd == "probe":
        if args.status:
            code, lines = record_probe(found, m, state_home(), now)
        else:
            _, _, lines = probe(found, m, read_json(state_home() / "services" / "history.json"), now)
            code = 0
        for line in lines:
            print(f"FAIL  {line}")
        print(f"{'FAIL' if found.errors else 'PASS'}  {len(found.services)} services probed, {len(lines)} problems")
        return code
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
