# A routine can flag a finding

The crash dialogs on the owner's Mac were turned off on 2026-12-07, after a system process
had crashed 71 times in a week and the dialog was the only thing that said so. The crash
watch routine replaces it with a weekly read of the crash reports. When it finds something,
the routine has worked: the problem is in the Mac, not in helm. Until now a routine had two
results, and every non-pass alert started a fix session (ADR 0041), which would send an
unattended Claude session to "fix" an operating system bug. Decided 2026-12-07.

## Decision

A routine's status can say `flagged` beside `pass` and `fail`. `runner/status.py` writes it,
and it means the run was clean and found something only the owner can act on.

- The Background tab shows it as a failure, with the pill reading `flagged`, and the widget
  counts it as not ok.
- The alert is still `routine:<name>`, titled "<name> flagged N problems". Its fingerprint is
  the report's path, which carries the day, so each week's findings push once and a second
  run the same day does not push again.
- `alerts.start_pending` leaves a flagged alert out of the fix-session plan. A crash watch
  whose own check breaks writes `fail`, and that still starts one.
- Like a failure, a flagged run leaves `last_success` at the last clean run.

The schedule grammar gains `weekly <day> HH:MM`, a `StartCalendarInterval` with a `Weekday`,
since the watch looks at a week at a time and a daily run would report the same crashes seven
times.

## Considered options

- **Write `fail`, as the integrity check does.** Rejected: the integrity check's failures are
  helm's to fix, and a fix session is the right answer to them. A crash in a system daemon is
  not, and with fix sessions on, every flagged week would spend one.
- **A new alert kind, `flag:<name>`.** Cleaner in the key, but the alert key pattern, the
  widget's health read and the Background tab each know the `routine:` prefix, and a routine
  would then have two alerts that can disagree. One key and one more result is smaller.
- **Daily at a fixed hour, skipping six days in the script.** Rejected: the next fire on the
  card and the quiet alert would both be wrong.

## Consequences

- Only the crash watch writes `flagged` today. The integrity check keeps `fail`.
- A routine that goes quiet for two weeks alerts as quiet, since a week is its cadence.
