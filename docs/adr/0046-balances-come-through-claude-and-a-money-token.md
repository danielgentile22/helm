# Balances come through Claude, behind a money token of their own

The Pidgets Money widget shows the owner's Copilot Money balances. Pidgets cannot sign in to
Copilot: its MCP server admits only approved clients, and impersonating one, or lifting
Claude's OAuth token, is not on the table. Claude Code is an approved client and already
signed in on the Mac. Decided 2026-12-07.

## Decision

A routine, `money`, runs every 30 minutes: one `claude -p` run that loads only Copilot's MCP
server (`--strict-mcp-config`), allows only `get-accounts` and `get-account-balance-history`,
disables every built-in tool, and runs in `~/.helm/money` so no project's instructions load.
Sonnet at low effort, the cheapest setup `models.json` allows.

Claude does not retype the numbers. It calls the tools and replies with strict JSON naming
the account ids it fetched. The routine takes the balances from the tool results in the
run's event stream and writes only after the reply, the account list and both histories for
every open account agree. A failed run keeps the last good file and records its error.

`GET /api/money` serves that file under a sixth reach, `money`, whose only credential over
the tailnet is the money token (`~/.helm/money/token`, `serve.py --money-token`, the
`bearer.py` file handling the other two tokens use). The contract is `docs/money.md`.

## Considered options

- **Let Claude write the whole payload.** Rejected: about 200 numbers retyped by a model
  every half hour, with nothing to catch a dropped digit, and ten times the output tokens.
- **Reuse the pulse token.** Rejected: the pulse token reveals routine names; balances are
  the most personal thing helm serves. A leaked pulse token must not open them, and either
  can be rotated without touching the other.
- **Let the Helm app's token open it too.** Not now: nothing in the app shows money. Adding
  it later is one line in `app.authorize`.
- **Fetch on request.** Rejected: every widget refresh would start a Claude run.

## Consequences

- About $0.08 of Sonnet usage a run, roughly $3.80 a day (`docs/money.md`, Cost).
- If Copilot's sign-in for Claude Code expires, the routine fails, the alert fires, and the
  widget shows the last good balances as stale until someone signs in again.
- A stolen money token reveals balances and account names. Rotation is one command and needs
  no restart.
