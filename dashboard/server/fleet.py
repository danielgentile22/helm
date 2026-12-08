"""The fleet panel: one row per git repo under ~/Projects, assembled per request.

Every input is handed in as the parsed file, or None when the file is absent, so the tests
build each one and nothing here touches the disk or the network:

    repos     ~/.helm/status/sources/repos.json      capture's repos source (rows, commits, dirt)
    deploys   ~/.helm/status/sources/deploys.json    capture's deploys source (Fly, TestFlight)
    issues    ~/.helm/status/sources/issues.json     capture's issues source (open issue counts)
    ci        ~/.helm/status/ci-health.json          the ci-health routine's verdict
    hygiene   ~/.helm/status/branch-hygiene.json     the branch-hygiene routine's findings
    services  ~/.helm/status/service-health.json     the service-health routine's probes

The rows come from the repos source, never a list: a repo folder is one row, a workspace
member is `<workspace>/<member>`, and a folder with no git is left out. The shape is in
`dashboard/README.md` (Fleet) and `docs/data-shapes.md`.
"""
from __future__ import annotations

import re
from typing import Literal

Tone = Literal["bad", "warn", "ok"]
CiState = Literal["ok", "failing", "account-blocked", "unknown"]

HEALTHY_SERVICES = {"up", "idle", "starting"}
# A worktree kept because it holds work. `locked` and `recent` (in use) are not a nudge.
KEPT_FOR_WORK = {"unmerged", "dirty"}
ACCOUNT_REPOS = re.compile(r"\((\d+) repos?: (?P<names>[^)]*)\)\s*$")
TONE_ORDER: dict[str, int] = {"bad": 0, "warn": 1, "ok": 2}


def items(doc: dict | None) -> list[dict]:
    rows = doc.get("items") if isinstance(doc, dict) else None
    return [r for r in rows if isinstance(r, dict)] if isinstance(rows, list) else []


def meta(doc: dict | None) -> dict | None:
    m = doc.get("meta") if isinstance(doc, dict) else None
    return m if isinstance(m, dict) else None


def git_rows(repos: dict | None) -> list[dict]:
    """Every git repo in the repos source, each named the way the other inputs name it."""
    out: list[dict] = []
    for row in items(repos):
        if row.get("kind") == "repo" and row.get("git"):
            out.append(row)
        elif row.get("kind") == "workspace":
            for member in row.get("members") or []:
                if isinstance(member, dict) and member.get("git"):
                    out.append({**member, "name": f"{row['name']}/{member['name']}"})
    return out


def github_name(remote: object) -> str | None:
    """The repo half of an `owner/name` remote, which is what ci-health's lines start with.
    A remote that is a URL (not GitHub) has none."""
    if not isinstance(remote, str) or "://" in remote or "@" in remote or remote.count("/") != 1:
        return None
    return remote.split("/", 1)[1].lower()


# --- CI ----------------------------------------------------------------------------------

def ci_index(ci: dict | None) -> tuple[bool, dict[str, list[str]], dict[str, str]]:
    """(readable, lines by lowercased GitHub name, the account line by name it covers)."""
    if not isinstance(ci, dict) or str(ci.get("result", "")).lower() == "fail":
        return False, {}, {}
    lines: dict[str, list[str]] = {}
    account: dict[str, str] = {}
    for line in ci.get("problems") or []:
        if not isinstance(line, str) or ":" not in line:
            continue
        head = line.split(":", 1)[0].strip()
        if head == "account":
            m = ACCOUNT_REPOS.search(line)
            for name in (m.group("names").split(",") if m else []):
                if name.strip():
                    account[name.strip().lower()] = line
            continue
        lines.setdefault(head.lower(), []).append(line)
    return True, lines, account


def ci_state(row: dict, readable: bool, lines: dict[str, list[str]], account: dict[str, str]) -> dict:
    name = github_name(row.get("remote"))
    if not readable or name is None:
        return {"state": "unknown", "lines": []}
    own = lines.get(name, [])
    blocked = account.get(name)
    shown = ([blocked] if blocked else []) + own
    if own:
        return {"state": "failing", "lines": shown}
    if blocked:
        return {"state": "account-blocked", "lines": shown}
    return {"state": "ok" if row.get("workflows") else "unknown", "lines": []}


# --- The other inputs --------------------------------------------------------------------

def commit_of(row: dict) -> dict | None:
    """The newest commit on the default branch: the checkout's own when it is on that branch
    (it may be ahead of origin), else the default branch's tip. `head_elsewhere` says the
    checkout is on another branch or detached."""
    head = row.get("head") if isinstance(row.get("head"), dict) else None
    on_default = head is not None and row.get("branch") is not None and row.get("branch") == row.get("default_branch")
    tip = head if on_default else (row.get("default_head") or head)
    if not isinstance(tip, dict) or not tip.get("sha"):
        return None
    return {"sha": tip["sha"], "short": str(tip["sha"])[:7], "subject": tip.get("subject") or "",
            "at": tip.get("at"), "default_branch": row.get("default_branch"),
            "branch": row.get("branch"),
            "head_elsewhere": head is not None and not on_default and row.get("default_branch") is not None}


def branches_of(entry: object) -> dict | None:
    if not isinstance(entry, dict):
        return None
    unmerged = [u for u in entry.get("unmerged") or [] if isinstance(u, dict)]
    kept = [k for k in entry.get("kept_worktrees") or [] if isinstance(k, dict)]
    return {"unmerged": [{"branch": u.get("branch"), "age_days": u.get("age_days"), "ahead": u.get("ahead"),
                          "subject": u.get("subject"), "worktree": u.get("worktree")} for u in unmerged],
            "worktrees": [{"path": k.get("path"), "branch": k.get("branch"), "reason": k.get("reason")}
                          for k in kept]}


def service_of(name: str, svc: dict) -> dict:
    health = svc.get("health") if isinstance(svc.get("health"), dict) else None
    return {"name": name, "kind": svc.get("kind"), "state": svc.get("state"),
            "healthy": svc.get("state") in HEALTHY_SERVICES,
            "restarts_1h": svc.get("restarts_1h"),
            "health": None if health is None else {k: health.get(k) for k in ("ok", "status", "ms", "error")}}


def services_by_repo(services: dict | None) -> dict[str | None, list[dict]]:
    found = services.get("services") if isinstance(services, dict) else None
    out: dict[str | None, list[dict]] = {}
    for name, svc in sorted((found or {}).items()) if isinstance(found, dict) else []:
        if isinstance(svc, dict):
            out.setdefault(svc.get("repo"), []).append(service_of(name, svc))
    return out


def input_of(doc: dict | None) -> dict | None:
    """What the page says about a routine's file: when it last ran and how it went."""
    if not isinstance(doc, dict):
        return None
    return {"last_run": doc.get("last_run"), "result": doc.get("result")}


def tone_of(row: dict) -> Tone:
    if row["ci"]["state"] == "failing" or any(not s["healthy"] for s in row["services"]):
        return "bad"
    branches = row["branches"]
    if (row["ci"]["state"] == "account-blocked" or (row["dirty"] or 0) > 0
            or any((d.get("behind") or 0) > 0 or d.get("error") for d in row["deploys"])
            or (branches is not None and (branches["unmerged"] or any(
                w["reason"] in KEPT_FOR_WORK for w in branches["worktrees"])))):
        return "warn"
    return "ok"


def assemble(repos: dict | None, deploys: dict | None, issues: dict | None,
             ci: dict | None, hygiene: dict | None, services: dict | None) -> dict:
    readable, ci_lines, account = ci_index(ci)
    deploys_by = {d.get("repo"): [x for x in d.get("deploys") or [] if isinstance(x, dict)] for d in items(deploys)}
    issues_by = {str(i.get("repo", "")).lower(): i.get("issues") for i in items(issues)}
    hygiene_repos = hygiene.get("repos") if isinstance(hygiene, dict) else None
    hygiene_repos = hygiene_repos if isinstance(hygiene_repos, dict) else None
    svc = services_by_repo(services)

    rows = []
    for r in git_rows(repos):
        remote = r.get("remote")
        row = {
            "name": r["name"],
            "path": r.get("path"),
            "remote": remote,
            "commit": commit_of(r),
            "ci": ci_state(r, readable, ci_lines, account),
            "deploys": deploys_by.get(r["name"], []),
            "issues": issues_by.get(remote.lower()) if isinstance(remote, str) else None,
            "branches": branches_of(hygiene_repos.get(r["name"])) if hygiene_repos is not None else None,
            "dirty": r.get("dirty"),
            "services": svc.get(r["name"], []),
        }
        row["tone"] = tone_of(row)
        rows.append(row)
    rows.sort(key=lambda x: (TONE_ORDER[x["tone"]], x["name"].lower()))
    names = {r["name"] for r in rows}
    other = [s for repo, found in sorted(svc.items(), key=lambda kv: kv[0] or "") if repo not in names for s in found]
    return {
        "sources": {"repos": meta(repos), "deploys": meta(deploys), "issues": meta(issues)},
        "inputs": {"ci-health": input_of(ci), "branch-hygiene": input_of(hygiene),
                   "service-health": input_of(services)},
        "repos": rows,
        "other_services": other,
    }
