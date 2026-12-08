"""Issues: the open issue count of every GitHub repo the fleet's remotes point at.

One call per owner, never one per repo:

    gh repo list <owner> --limit 1000 --json nameWithOwner,issues,hasIssuesEnabled

The owners are read off the `origin` remotes of the git repos under ~/Projects, so the
signed-in account and any organisation a repo lives in are both covered, and nothing is
named in code. `issues` in that answer is GitHub's count of open issues, pull requests
not included.

Row contract, one per repo GitHub listed:

    {"repo": "owner/name", "issues": int | None (None when the repo has issues turned off)}

Any call failing fails the source, so the last good counts stay and the envelope says
why, as with the github source: a count of zero because the network blinked would be
worse than an old count.
"""
from __future__ import annotations

from datetime import datetime

from sources import github, repos

LIMIT = 1000
FIELDS = "nameWithOwner,issues,hasIssuesEnabled"


def owners() -> list[str]:
    slugs = (repos.github_slug(path) for _, path in repos.git_repos())
    return sorted({s.split("/", 1)[0] for s in slugs if s}, key=str.lower)


def row(raw: dict) -> dict | None:
    name = raw.get("nameWithOwner")
    if not isinstance(name, str):
        return None
    issues = raw.get("issues")
    total = issues.get("totalCount") if isinstance(issues, dict) else None
    enabled = raw.get("hasIssuesEnabled", True)
    return {"repo": name, "issues": total if enabled and isinstance(total, int) else None}


def collect(env: dict[str, str], now: datetime) -> list[dict]:
    rows: list[dict] = []
    for owner in owners():
        listed = github.gh_json("repo", "list", owner, "--limit", str(LIMIT), "--json", FIELDS)
        rows += [r for r in (row(raw) for raw in listed if isinstance(raw, dict)) if r]
    return sorted(rows, key=lambda r: r["repo"].lower())
