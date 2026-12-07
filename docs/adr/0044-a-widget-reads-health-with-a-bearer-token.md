# A widget reads health with a bearer token

The owner mostly wants to know whether anything broke, without opening an app. A Home
Screen widget can answer that, but a widget cannot run WebAuthn, so it cannot pass the
passkey door every tailnet row sits behind (ADR 0025). Decided 2026-12-07.

## Decision

A fourth reach, `token`, between `open` and `tailnet`. Over the tailnet a `token` row asks
for `Authorization: Bearer <token>` instead of a session cookie; over loopback it asks
nothing, like every other row. The check lives in `app.authorize` with the others, so no
handler gates itself.

Exactly one row carries it: `GET /api/pulse`, a read of routine and service health
(contract in `docs/pulse.md`). The token is 32 random bytes in `~/.helm/pulse/token`,
made and rotated by `serve.py --pulse-token`. No file means every bearer is refused.

The health is judged live by the alert sources (ADR 0039) rather than read from the alert
files, so it is current between routine runs and agrees with the Background tab.

## Considered options

- **A long-lived session cookie minted once by the passkey.** Rejected: a widget has no
  cookie jar shared with Safari, and a cookie that opens every row is a far bigger key.
- **Make the route `open`.** Rejected: routine names and failure times are small, but they
  are still the owner's, and the tailnet is not the only thing that can reach a door.
- **Read the alert files.** Rejected: they change only when a routine ends, so a service
  that died between runs would stay green.

## Consequences

- A stolen token reveals routine names and whether they pass, and nothing else: it opens
  no other row. Rotation is one command and needs no restart.
- The dashboard cannot report itself down. The widget treats no answer as failing.
- The payload carries names, states and times only (`docs/pulse.md`, Privacy).
