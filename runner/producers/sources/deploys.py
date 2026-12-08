"""Deploys: what is live for each git repo under ~/Projects, against its default branch.

Two kinds of target, both found at run time, never listed:

- **Fly**: a `fly.toml` at the repo's root or one folder down names an `app`. Asked:

      fly releases -a <app> --image --json   the latest finished release: when, and its image
      fly image show -a <app> --json         the running image's labels and tag

  An image label or tag that is a git sha (`org.opencontainers.image.revision`, or any
  label whose value is 7 to 40 hex digits) is compared to the default branch: `behind` is
  `git rev-list --count <sha>..<default>`. Without one, `behind` counts the default
  branch's commits made after the release, and `approximate` is true.
- **TestFlight**: the shared iOS ship's ledgers, one JSON object per line, the last line
  with `shipped` being what TestFlight has. A ledger belongs to the repo whose
  `ios/ios.conf` names it with `ledger = <path>`; one in the default folder
  (`~/.helm/shipped/`) belongs to the repo that contains its commit. `behind` is
  `git rev-list --count <commit>..<default>`.

Row contract, one per repo with at least one target:

    {"repo": "<folder>" or "<workspace>/<member>", "path": "~/Projects/...",
     "deploys": [{"kind": "fly" | "testflight" | "unknown", "target": app name | bundle id | None,
                  "name": str | None (the app's display name, TestFlight only),
                  "version": str | None (Fly release number, or TestFlight "<version>+<build>"),
                  "at": ISO | None (release created, or shipped),
                  "revision": sha | None (the commit that is live, when known),
                  "behind": int | None (default branch commits not live),
                  "approximate": bool (behind counted by time, not by commit),
                  "error": str | None}]}

Each target is its own failure domain inside the source: Fly timing out or signed out is
that target's `error`, and every other row is still written. A repo whose reading crashed
is one `unknown` row carrying the error. Calls have a 20 second limit.
"""
from __future__ import annotations

import json
import re
import subprocess
import tomllib
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from pathlib import Path

import common
from sources import repos

FLY_TIMEOUT_S = 20
WORKERS = 4
ERROR_CHARS = 200
SHA = re.compile(r"[0-9a-f]{7,40}")
REVISION_LABELS = ("org.opencontainers.image.revision", "org.label-schema.vcs-ref")
FINISHED = {"complete", "succeeded", "successful"}
APP_LINE = re.compile(r"""^\s*app\s*=\s*["']([^"']+)["']""", re.M)
LEDGER_LINE = re.compile(r"^\s*ledger\s*=\s*(.+?)\s*$")


def fly(*args: str) -> tuple[object | None, str | None]:
    """One `fly` call's parsed JSON, or why there is none. The seam the tests replace."""
    try:
        r = subprocess.run(["fly", *args], capture_output=True, text=True, timeout=FLY_TIMEOUT_S)
    except subprocess.TimeoutExpired:
        return None, f"fly {args[0]} exceeded {FLY_TIMEOUT_S}s"
    except OSError:
        return None, "fly is not installed"
    if r.returncode != 0:
        lines = (r.stderr.strip() or r.stdout.strip() or f"exit {r.returncode}").splitlines()
        return None, f"fly {args[0]}: {lines[0][:ERROR_CHARS]}"
    try:
        return json.loads(r.stdout or "null"), None
    except ValueError:
        return None, f"fly {args[0]} answered something that is not JSON"


def count(path: Path, *args: str) -> int | None:
    out = repos.git(path, "rev-list", "--count", *args)
    return int(out) if out and out.isdigit() else None


def full_sha(path: Path, sha: str) -> str | None:
    """The full sha of a commit this repo has, or None when it does not have it."""
    return repos.git(path, "rev-parse", "--verify", "--quiet", f"{sha}^{{commit}}")


# --- Fly ---------------------------------------------------------------------------------

def fly_configs(path: Path) -> list[Path]:
    """fly.toml at the root, then one folder down, skipping dot-folders and build output."""
    found = [path / "fly.toml"] if (path / "fly.toml").is_file() else []
    for child in sorted(path.iterdir()):
        if child.is_dir() and not child.name.startswith(".") and child.name not in repos.UNSCANNED:
            if (child / "fly.toml").is_file():
                found.append(child / "fly.toml")
    return found


def fly_app(config: Path) -> str | None:
    text = config.read_text(errors="replace")
    try:
        app = tomllib.loads(text).get("app")
        return app if isinstance(app, str) and app else None
    except tomllib.TOMLDecodeError:
        m = APP_LINE.search(text)
        return m.group(1) if m else None


def latest_release(releases: object) -> dict | None:
    """The newest finished release, else the newest of any status."""
    rows = [r for r in releases if isinstance(r, dict)] if isinstance(releases, list) else []
    rows.sort(key=lambda r: (r.get("Version") or 0, r.get("CreatedAt") or ""), reverse=True)
    finished = [r for r in rows if str(r.get("Status", "")).lower() in FINISHED]
    return (finished or rows or [None])[0]


def image_tag(ref: object) -> str | None:
    if not isinstance(ref, str) or ":" not in ref.rsplit("/", 1)[-1]:
        return None
    return ref.rsplit(":", 1)[1]


def revision_of(images: object, release: dict | None) -> str | None:
    """A git sha the image carries: a revision label first, then any label, then the tag."""
    items = images if isinstance(images, list) else [images] if isinstance(images, dict) else []
    candidates: list[str] = []
    for image in (i for i in items if isinstance(i, dict)):
        labels = image.get("Labels")
        if isinstance(labels, dict):
            candidates += [str(labels[k]) for k in REVISION_LABELS if k in labels]
            candidates += [str(v) for v in labels.values()]
        candidates.append(str(image.get("Tag") or ""))
    if release:
        candidates.append(image_tag(release.get("ImageRef")) or "")
    return next((c for c in candidates if SHA.fullmatch(c)), None)


def fly_deploy(path: Path, app: str, default_ref: str | None) -> dict:
    row = {"kind": "fly", "target": app, "name": None, "version": None, "at": None,
           "revision": None, "behind": None, "approximate": False, "error": None}
    releases, error = fly("releases", "-a", app, "--image", "--json")
    if error:
        return {**row, "error": error}
    release = latest_release(releases)
    if release is None:
        return {**row, "error": "no releases yet"}
    row["version"] = str(release["Version"]) if release.get("Version") is not None else None
    row["at"] = release.get("CreatedAt")
    images, _ = fly("image", "show", "-a", app, "--json")  # labels are a bonus, never a failure
    sha = revision_of(images, release)
    if sha:
        row["revision"] = full_sha(path, sha) or sha
        if default_ref and full_sha(path, sha):
            row["behind"] = count(path, f"{sha}..{default_ref}")
        return row
    if default_ref and row["at"]:
        row["behind"] = count(path, f"--since={row['at']}", default_ref)
        row["approximate"] = True
    return row


# --- TestFlight --------------------------------------------------------------------------

def shipped_dir() -> Path:
    return common.STATE / "shipped"


def ios_confs(path: Path) -> list[Path]:
    """A repo's shared iOS ship config: `ios/ios.conf`, or `ios.conf` at the root of a repo
    whose app is the whole repo."""
    return [c for c in (path / "ios" / "ios.conf", path / "ios.conf") if c.is_file()]


def named_ledgers(path: Path) -> list[Path]:
    """The ledgers a repo's ios.conf names. A relative path is from the config folder."""
    found = []
    for conf in ios_confs(path):
        for line in conf.read_text(errors="replace").splitlines():
            m = LEDGER_LINE.match(line.split("#", 1)[0])
            if not m:
                continue
            raw = m.group(1).strip("'\"").replace("$HOME", str(Path.home()))
            p = Path(raw).expanduser()
            found.append(p if p.is_absolute() else conf.parent / p)
    return found


def last_shipped(ledger: Path) -> dict | None:
    """The last line that says it shipped. A torn or foreign line is skipped."""
    latest = None
    try:
        lines = ledger.read_text(errors="replace").splitlines()
    except OSError:
        return None
    for line in lines:
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if isinstance(entry, dict) and entry.get("shipped"):
            latest = entry
    return latest


def testflight_deploy(path: Path, entry: dict, default_ref: str | None) -> dict:
    commit = str(entry.get("commit") or "")
    sha = full_sha(path, commit) if SHA.fullmatch(commit) else None
    version = entry.get("version")
    build = entry.get("build")
    return {"kind": "testflight", "target": entry.get("bundle_id"), "name": entry.get("name"),
            "version": f"{version}+{build}" if version and build else (version or None),
            "at": entry.get("shipped"), "revision": sha or (commit or None),
            "behind": count(path, f"{sha}..{default_ref}") if sha and default_ref else None,
            "approximate": False,
            "error": None if sha else "the shipped commit is not in this repo"}


def contains(path: Path, commit: str) -> bool:
    return bool(SHA.fullmatch(commit)) and repos.git(path, "cat-file", "-e", f"{commit}^{{commit}}") is not None


def ledger_owners(found: list[tuple[str, Path]]) -> dict[str, list[dict]]:
    """Each repo's latest shipped ledger lines: named ones first, then the default folder's
    by which repo has the commit, trying repos with an ios/ios.conf before the rest."""
    owned: dict[str, list[dict]] = {}
    claimed: set[Path] = set()
    for name, path in found:
        for ledger in named_ledgers(path):
            claimed.add(ledger.resolve())
            entry = last_shipped(ledger)
            if entry:
                owned.setdefault(name, []).append(entry)
    folder = shipped_dir()
    if not folder.is_dir():
        return owned
    order = sorted(found, key=lambda f: not ios_confs(f[1]))
    for ledger in sorted(folder.glob("*.jsonl")):
        if ledger.resolve() in claimed:
            continue
        entry = last_shipped(ledger)
        if not entry:
            continue
        owner = next((name for name, path in order if contains(path, str(entry.get("commit") or ""))), None)
        if owner:
            owned.setdefault(owner, []).append(entry)
    return owned


# --- The source --------------------------------------------------------------------------

def repo_deploys(name: str, path: Path, shipped: list[dict]) -> list[dict]:
    _, default_ref = repos.default_branch(path)
    out = []
    for config in fly_configs(path):
        app = fly_app(config)
        if app:
            out.append(fly_deploy(path, app, default_ref))
    out += [testflight_deploy(path, entry, default_ref) for entry in shipped]
    return out


def safely(name: str, path: Path, shipped: list[dict]) -> list[dict]:
    """One repo's targets, or one error row: a repo that trips the code costs only itself."""
    try:
        return repo_deploys(name, path, shipped)
    except Exception as e:  # noqa: BLE001
        return [{"kind": "unknown", "target": None, "name": None, "version": None, "at": None, "revision": None,
                 "behind": None, "approximate": False, "error": f"crash: {type(e).__name__}: {e}"[:ERROR_CHARS]}]


def collect(env: dict[str, str], now: datetime) -> list[dict]:
    found = repos.git_repos()
    shipped = ledger_owners(found)
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        results = list(pool.map(lambda f: safely(f[0], f[1], shipped.get(f[0], [])), found))
    return [{"repo": name, "path": repos.tilde(path), "deploys": deploys}
            for (name, path), deploys in zip(found, results) if deploys]
