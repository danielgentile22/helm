"""The money routine: account balances from Copilot Money, fetched through headless Claude.

Copilot's MCP server only admits approved clients, and Claude Code is one, so the fetch is a
`claude -p` run with nothing but two Copilot tools allowed: `get-accounts` and
`get-account-balance-history`. The numbers never pass through the model's own writing.
Claude calls the tools and replies with one line of strict JSON naming the account ids it
fetched; this module reads the tool results straight out of the run's event stream, checks
them against that reply and against each other, and only then writes. A model that retyped
two hundred balances could drop a digit and nothing would notice; copying the tool results
in code cannot, and it keeps the reply to a few dozen output tokens (docs/money.md, ADR 0046).

    python3 runner/money_fetch.py            # fetch, validate, write; exit 1 on any failure

Writes two files under `~/.helm/money/` (`HELM_STATE`), never the repo or the vault, each
0600 in a 0700 folder:

- `balances.json`: the last good fetch, `{"fetchedAt", "accounts"}`. Replaced only by a run
  that passed every check, so a failed run leaves the previous one in place.
- `attempt.json`: every run's `lastAttemptAt` and `lastError` (null on success), and the
  run's token counts, so the cost estimate can be checked against real runs.

Nothing personal is printed: a failure prints one short line built from fixed words and
counts, and the event stream is never kept on disk. `GET /api/money` serves the two files
merged (`dashboard/server/money.py`).
"""
from __future__ import annotations

import contextlib
import json
import math
import os
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE / "jobs")]

import claude as headless  # noqa: E402  runner/jobs/claude.py: the models.json policy check

STATE = Path(os.environ.get("HELM_STATE") or Path.home() / ".helm").expanduser()
FOLDER = STATE / "money"
BALANCES = FOLDER / "balances.json"
ATTEMPT = FOLDER / "attempt.json"
CLAUDE_BIN = os.environ.get("HELM_CLAUDE_BIN", "claude")
TIMEOUT_S = 300

SERVER = "copilot"
ACCOUNTS_TOOL = f"mcp__{SERVER}__get-accounts"
HISTORY_TOOL = f"mcp__{SERVER}__get-account-balance-history"
MCP_CONFIG = {"mcpServers": {SERVER: {"type": "http", "url": "https://mcp.copilot.money/mcp"}}}
# Copilot's other tools, kept out of the run's context. Only a size saving: the allowlist and
# the headless `default` permission mode already deny any tool not allowed, so a tool Copilot
# adds later is loaded but still refused.
UNUSED_TOOLS = [f"mcp__{SERVER}__{name}" for name in (
    "get-account-performance", "get-categories", "get-categories-aggregated-key-metrics",
    "get-categories-monthly-spent", "get-category-key-metrics", "get-category-monthly-spent",
    "get-goals", "get-household", "get-investment-aggregated-holdings", "get-investment-allocation",
    "get-investment-balance-history", "get-investment-benchmark-performance",
    "get-investment-benchmarks", "get-investment-holding-price-history", "get-investment-holdings",
    "get-investment-performance", "get-investment-top-movers", "get-monthly-income",
    "get-networth-history", "get-recurring-aggregated-key-metrics", "get-recurring-key-metrics",
    "get-recurring-payments", "get-recurrings", "get-tags", "get-transactions-summary",
    "search-transactions")]

FRAMES = {"ONE_WEEK": "1W", "ONE_MONTH": "1M"}
TYPES = ("depository", "credit", "investment", "loan", "other", "real-estate")

PROMPT = f"""Fetch account balances from Copilot Money. Steps:
1. Call {ACCOUNTS_TOOL} once, with no arguments.
2. For every account where isUserHidden and isUserClosed are both false, call {HISTORY_TOOL} twice, once with timeFrame ONE_WEEK and once with timeFrame ONE_MONTH, passing that account's id as accountId and its itemId as itemId. Make all of these calls together in a single turn.
3. Reply with exactly one line of strict JSON and nothing else, no code fence:
{{"ok": true, "accounts": [<the id of each account you fetched histories for>]}}
If a call fails, reply instead with {{"ok": false, "error": "<under 60 characters, no amounts or names>"}}.
Never write a balance, an account name or any other number in your reply."""


class Invalid(Exception):
    """A run that cannot be trusted. The message is short, plain and never personal: it is
    served as `lastError` and printed to the routine's log."""


# --- The run --------------------------------------------------------------------------------

def argv(model: str, effort: str) -> list[str]:
    return [CLAUDE_BIN, "-p", "--model", model, "--effort", effort,
            "--strict-mcp-config", "--mcp-config", json.dumps(MCP_CONFIG),
            "--permission-mode", "default", "--tools", "",
            "--allowedTools", f"{ACCOUNTS_TOOL},{HISTORY_TOOL}",
            "--disallowedTools", ",".join(UNUSED_TOOLS),
            "--verbose", "--output-format", "stream-json"]


def run_claude(model: str, effort: str) -> str:
    """The run's event stream, one JSON object per line. Runs in the state folder, so no
    project's CLAUDE.md is read into the run."""
    FOLDER.mkdir(mode=0o700, parents=True, exist_ok=True)
    env = dict(os.environ, HELM_NO_SESSION_NOTE="1")
    try:
        r = subprocess.run(argv(model, effort), cwd=str(FOLDER), env=env, input=PROMPT,
                           capture_output=True, text=True, timeout=TIMEOUT_S)
    except subprocess.TimeoutExpired:
        raise Invalid(f"claude timed out after {TIMEOUT_S}s") from None
    except OSError:
        raise Invalid("claude could not be started") from None
    if r.returncode != 0 and not r.stdout.strip():
        raise Invalid(f"claude exited {r.returncode}")
    return r.stdout


# --- Reading the stream ---------------------------------------------------------------------

@dataclass
class Stream:
    calls: dict[str, tuple[str, dict]] = field(default_factory=dict)   # tool_use id: (name, input)
    results: dict[str, tuple[bool, str]] = field(default_factory=dict)  # tool_use id: (is_error, text)
    reply: str | None = None
    subtype: str | None = None
    usage: dict = field(default_factory=dict)


def _text(content: object) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "".join(c.get("text", "") for c in content if isinstance(c, dict) and c.get("type") == "text")
    return ""


def read_stream(lines: str) -> Stream:
    s = Stream()
    for line in lines.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            event = json.loads(line)
        except json.JSONDecodeError:
            continue
        kind = event.get("type")
        blocks = (event.get("message") or {}).get("content") if kind in ("assistant", "user") else None
        for b in blocks if isinstance(blocks, list) else ():
            if not isinstance(b, dict):
                continue
            if b.get("type") == "tool_use":
                s.calls[str(b.get("id"))] = (str(b.get("name")), b.get("input") or {})
            elif b.get("type") == "tool_result":
                s.results[str(b.get("tool_use_id"))] = (bool(b.get("is_error")), _text(b.get("content")))
        if kind == "result":
            s.reply = event.get("result") if isinstance(event.get("result"), str) else None
            s.subtype = event.get("subtype")
            u = event.get("usage") or {}
            s.usage = {k: int(u.get(k) or 0) for k in ("input_tokens", "output_tokens",
                                                        "cache_read_input_tokens", "cache_creation_input_tokens")}
            s.usage["cost_usd"] = round(float(event.get("total_cost_usd") or 0.0), 4)
    return s


def _plain(text: object, limit: int = 60) -> str | None:
    """A short string safe to serve and log: one line, no path, at most `limit` characters."""
    if not isinstance(text, str):
        return None
    text = text.strip()
    return text if text and len(text) <= limit and not any(c in text for c in "/\\\n~$") else None


def _number(v: object) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def _successful(s: Stream, name: str) -> list[tuple[dict, str]]:
    """Every call of tool `name` that returned without error: (its input, its result text)."""
    out = []
    for use_id, (called, given) in s.calls.items():
        if called != name or use_id not in s.results:
            continue
        failed, text = s.results[use_id]
        if not failed:
            out.append((given, text))
    return out


def _points(text: str, frame: str) -> list[dict]:
    try:
        raw = json.loads(text)
    except json.JSONDecodeError:
        raise Invalid(f"a {frame} history was not JSON") from None
    if not isinstance(raw, list):
        raise Invalid(f"a {frame} history was not a list")
    by_day: dict[str, float] = {}
    for p in raw:
        if not isinstance(p, dict) or not _number(p.get("balance")) or not isinstance(p.get("date"), str):
            raise Invalid(f"a {frame} history point had no date or balance")
        day = p["date"][:10]
        try:
            datetime.strptime(day, "%Y-%m-%d")
        except ValueError:
            raise Invalid(f"a {frame} history point had a bad date") from None
        # The last point may be a live reading stamped with a time, on the same day as that
        # day's closing point. The later one wins.
        by_day[day] = p["balance"]
    return [{"date": d, "balance": by_day[d]} for d in sorted(by_day)]


def _account(a: dict, history: dict[str, list[dict]]) -> dict:
    kind = str(a.get("type") or "").lower().replace("_", "-")
    if kind not in TYPES:
        raise Invalid("an account had an unknown type")
    if not isinstance(a.get("name"), str) or not _number(a.get("balance")):
        raise Invalid("an account had no name or balance")
    institution = a.get("institution")
    return {
        "id": a["id"],
        "name": a["name"],
        "mask": a.get("mask") if isinstance(a.get("mask"), str) else "",
        "type": kind,
        "subType": a.get("subType") if isinstance(a.get("subType"), str) else "",
        "institution": institution.get("name") or "" if isinstance(institution, dict) else "",
        "balance": a["balance"],
        "history": history,
    }


def validate(s: Stream) -> list[dict]:
    """The accounts to serve, or `Invalid`. Every account that is neither hidden nor closed
    must be in Claude's reply and have both histories, and nothing else may be."""
    if s.reply is None:
        raise Invalid("claude finished without a reply" if s.subtype is None else f"claude stopped: {s.subtype}"[:60])
    try:
        reply = json.loads(s.reply.strip())
    except json.JSONDecodeError:
        raise Invalid("claude's reply was not strict JSON") from None
    if not isinstance(reply, dict):
        raise Invalid("claude's reply was not a JSON object")
    if reply.get("ok") is not True:
        detail = _plain(reply.get("error"))
        raise Invalid(f"claude reported: {detail}" if detail else "claude reported a failure")
    named = reply.get("accounts")
    if not isinstance(named, list) or not all(isinstance(i, str) for i in named):
        raise Invalid("claude's reply had no account list")

    listings = _successful(s, ACCOUNTS_TOOL)
    if not listings:
        raise Invalid("get-accounts never returned")
    try:
        listing = json.loads(listings[-1][1])
    except json.JSONDecodeError:
        raise Invalid("get-accounts did not return JSON") from None
    accounts = listing.get("accounts") if isinstance(listing, dict) else None
    if not isinstance(accounts, list) or not all(isinstance(a, dict) and isinstance(a.get("id"), str)
                                                 for a in accounts):
        raise Invalid("get-accounts returned no account list")
    shown = [a for a in accounts if not a.get("isUserHidden") and not a.get("isUserClosed")]
    wanted = {a["id"] for a in shown}
    if set(named) != wanted:
        raise Invalid(f"claude named {len(set(named))} accounts, Copilot lists {len(wanted)} open")

    histories: dict[tuple[str, str], list[dict]] = {}
    for given, text in _successful(s, HISTORY_TOOL):
        frame = given.get("timeFrame")
        if given.get("accountId") in wanted and frame in FRAMES:
            histories[(given["accountId"], FRAMES[frame])] = _points(text, frame)
    missing = sum(1 for a in wanted for f in FRAMES.values() if (a, f) not in histories)
    if missing:
        raise Invalid(f"{missing} account histories are missing")
    return [_account(a, {f: histories[(a["id"], f)] for f in FRAMES.values()}) for a in shown]


# --- Writing --------------------------------------------------------------------------------

def stamp(now: datetime | None = None) -> str:
    return (now or datetime.now(timezone.utc)).astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def write_private(path: Path, data: dict) -> None:
    """`data` to `path` through a temporary file opened 0600 in the same 0700 folder, then
    renamed, so a reader sees the old file or the new one and nobody else sees either."""
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.parent.chmod(0o700)
    fd, name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as out:
            json.dump(data, out, indent=1)
            out.write("\n")
        os.replace(name, path)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(name)
        raise


def record(stream_text: str | None, error: str | None, now: datetime | None = None) -> tuple[str | None, int]:
    """Validate a run and write what it earned: both files on success, only the attempt on a
    failure. Returns the error (None on success) and the number of accounts written."""
    at = stamp(now)
    s = read_stream(stream_text) if stream_text is not None else Stream()
    count = 0
    if error is None:
        try:
            accounts = validate(s)
        except Invalid as e:
            error = str(e)
        except Exception as e:  # a shape nobody planned for still fails closed, and says so
            error = f"unreadable Copilot data ({type(e).__name__})"
        else:
            write_private(BALANCES, {"fetchedAt": at, "accounts": accounts})
            count = len(accounts)
    write_private(ATTEMPT, {"lastAttemptAt": at, "lastError": error, "accounts": count, "usage": s.usage})
    return error, count


def main() -> int:
    stream_text, error = None, None
    try:
        model, effort = headless.registry("routines", "money")
        stream_text = run_claude(model, effort)
    except Invalid as e:
        error = str(e)
    except (KeyError, ValueError) as e:
        error = f"models.json: {e}"[:60]
    error, count = record(stream_text, error)
    if error is not None:
        print(f"FAIL  {error}")
        return 1
    print(f"PASS  {count} accounts")
    return 0


if __name__ == "__main__":
    sys.exit(main())
