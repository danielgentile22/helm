# The money fetch runs on Haiku

helm never uses Haiku (ADR 0011). The money routine (ADR 0046) started on Sonnet at low
effort, the cheapest setup that policy allowed, and measured about $0.078 a run in API terms,
48 runs a day. On the owner's subscription that is plan usage rather than a bill, but it is
still about $3.75 a day of usage for a job with no judgment in it. Decided 2026-12-07.

## Decision

`models.json` gains `policy.model_exceptions`, a map from an entry's name (`routines.money`)
to the reason it may use a forbidden model. `runner/jobs/claude.py` admits a forbidden model
only for an entry named there. The effort ceiling has no exception. The money routine is the
only entry, on Haiku at low effort.

Haiku is safe here because the model only makes the calls: Claude names the accounts it
fetched and code copies every number from the tool results and checks them before writing
(ADR 0046). A model that skipped an account or an account's history fails the run; it cannot
write a wrong balance.

## Considered options

- **Keep Sonnet and run hourly.** Half the usage, and balances twice as stale. Haiku is a
  twentieth of the usage at the same freshness.
- **Lift the Haiku ban.** Rejected: the ban still holds for everything that writes, judges or
  ships. An exception per entry, each with its reason, keeps it the default.

## Consequences

- Measured on 2026-12-07 with 6 accounts, two runs in a row: about $0.004 a run, about $0.20 a
  day, in API terms. Both runs returned every account.
- Triage (`runner/triage.py`) keeps its own check and never runs on Haiku.
