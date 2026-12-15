# runner

helm's scheduler: routines, services, the capture producers and the checks.

Routines are jobs helm runs on a timer under launchd. Some are prompts it sends
to itself headlessly through `claude -p`; `capture` is pure code and calls no
model at all. A service is the other kind of job: a process launchd keeps alive
rather than fires on a schedule. The vault holds knowledge, this directory holds
code, and everything that changes because something ran lives in `~/.helm/`
(`HELM_STATE`), outside both.

```
runner/
├── install-routines.sh   the routines' launchctl calls and plists, then services.py install
├── launchd.py            models.json's routines turned into jobs, and any job's plist text
├── services.py           service specs: the catalog, the port registry, install, health
├── service_run.py        starts a service with its env file loaded, then becomes it
├── schedule.py           the schedule grammar in models.json, parsed in one place
├── routines/             one script per routine
├── producers/            capture.py and the sources it runs, plus idea_edit.py
├── jobs/                 the job search: LinkedIn fetch, screen, rank, tailor, report
├── hooks/                session_note.py, the three Claude Code session hooks
├── fixtures/crashes/     fictional crash reports for the crash watch's tests
├── fixtures/ci/          a fictional GitHub account for the CI health check's tests
└── checks/               deterministic checks the routines call

~/.helm/
├── status/               what the dashboard reads: agenda, projects, per-routine
│                         results, sources/ caches, sessions/ notes
├── logs/                 launchd stdout and stderr
├── metrics/              metrics.csv, one row per reading
├── dashboard-auth/       the dashboard's passkeys and sessions
├── services/             service specs registered by hand, and the restart history
├── backup/               where the backup routine writes, when it last did, and the
│                         exclude list of paths under ~/Projects it never enters
└── triage/               fix sessions: the enabled switch and one ledger folder per day
```

## The rules every routine follows

- **Safe to run late.** launchd fires a missed job on wake, not at the scheduled
  hour. A routine that assumes it is 07:00 will be wrong.
- **Safe to run twice.** Same inputs, same end state. Today's report is
  overwritten, never appended.
- **Silent on success.** A routine that writes something every day is a routine
  you stop reading. HELM's `atlas-distill` stopped producing output on
  2026-08-02 and nobody noticed for three weeks.
- **Host-portable.** No paths hardcoded to one machine. The plist is generated at
  install time, so moving helm to another machine is one command, not an edit.
- **Model, effort and schedule come from `models.json`**, never from the script.
  The card on the dashboard and the job on disk cannot disagree. A routine that
  needs no model records `null` for both and says why.

## Installed jobs

| Routine | When | Model | Does |
|---|---|---|---|
| `integrity-check` | daily 07:00 | sonnet, low | Verifies every router pointer, every wikilink, every repo against its project note, and the dashboard checks and tests. Writes a report only when something is broken |
| `capture` | every 30 min | none | Refreshes `status/agenda.json` and `status/projects.json` from the deterministic producers. No Claude call |
| `money` | every 30 min | haiku, low | Runs `money_fetch.py`: one headless Claude run allowed only Copilot Money's `get-accounts` and `get-account-balance-history`, whose tool results are checked in code and written to `~/.helm/money/balances.json` for `GET /api/money`. A failed run keeps the last good file and records its error. `docs/money.md`, ADR 0046 |
| `crash-watch` | weekly sun 08:00 | sonnet, low | Runs `checks/check_crashes.py` over this Mac's crash reports for the past seven days. Writes a report only when something is wrong: a kernel panic, watchdog reset or unexpected shutdown, a process with five or more crashes, a crash loop, or a process that newly started crashing. Its status says `flagged`, not `fail` (ADR 0050) |
| `ci-health` | every 6h | none | Runs `checks/check_ci.py` over every repo the `gh` account owns: failing latest runs, a lock on the whole account, scheduled workflows that stopped succeeding, jobs no runner took, offline self-hosted runners, old Dependabot pull requests. Its status says `flagged` with one line per problem, which the card lists |
| `service-health` | every 5m | none | Runs `services.py probe --status` over every service in the service catalog: loaded, running, answering its health address, tailscale serve mapped, restarts in the last hour. A down service alerts as `service:<name>`; the routine fails only on a broken spec. See Services |
| `doctor` | weekly sun 08:30 | none | Runs the skills repo's environment doctor with no terminal and parses its probe lines. A failing probe makes the status `flagged`, alerting only when a probe fails that was not failing the run before. Writes `Inbox/runs/doctor/<day>.md` when any probe fails or needs a manual step |
| `branch-hygiene` | weekly sun 09:30 | none | Runs `checks/branch_hygiene.py` over every repo under `~/Projects`: deletes local branches merged into the default branch and removes clean worktrees whose branch is merged. Unmerged work is never touched, only listed in `Inbox/runs/branch-hygiene/<day>.md`. Always a `pass` unless a repo cannot be read. ADR 0052 |
| `doorbook-listings` | daily 06:30 | none | Runs the doorbook project's `scripts/listings/check.py`: checks the online listing of each house the phone marked for sale and records for sale, under contract, sold or off market. The addresses stay in `~/.helm/doorbook`. ADR 0040 |
| `doorbook-market` | daily 06:00 | none | Runs the doorbook project's `scripts/market/sweep.py`: reads every listing in the area, for sale, under contract and sold, with agent and brokerage, into `~/.helm/doorbook/market.json`. A site that blocks the request is skipped, not failed. No Claude call. ADR 0040 |
| `doorbook-debrief` | daily 21:00 | sonnet, medium | Runs the doorbook project's `scripts/debrief/debrief.py`: one headless Claude call with no tools over the latest finished work day's log, writing the debrief the phone's Review tab shows to `~/.helm/doorbook/debrief.json`. A day off writes nothing, and a day already debriefed is skipped without a call. ADR 0040 |
| `doorbook-health` | daily 21:00 and on End shift | sonnet, medium, only on a flagged day | Runs the doorbook project's `scripts/review/health.py`: plain-code checks that the phone's day reached the Mac (knocks, trail, day plan) with no crash, kill or failed send. A healthy day writes nothing; a broken one flags with a fingerprint (one push per set of problems, no fix session) and gets one short note from a read-only Claude in `~/.helm/doorbook/reports/alerts/`. ADR 0040 |
| `doorbook-cycle-review` | daily 21:00 and on End shift | fable, high, once a cycle | Runs the doorbook project's `scripts/review/cycle_review.py`: on a commission cycle's last evening (the 21st), one read-only headless Claude session (an allowlist of count-only scripts, the docs, the saved reports; no Edit or Write) writes the cycle report to `~/.helm/doorbook/reports/cycles/`, and the routine pushes that it is ready. Every other run skips without a call. ADR 0040 |
| `doorbook-year-review` | daily 21:30 | fable, high, once a year | The same script with `--year`: after the December cycle's report, the year report in `~/.helm/doorbook/reports/years/`, and one push. Every other run skips without a call. ADR 0040 |

A routine is a script on a timer, listed in `models.json`. A service is a process launchd
keeps alive, starts on a schedule or starts per connection, declared in a service spec
by whichever repo owns it (ADR 0051). helm's own are in `helm-services.toml`:

| Service | Runs | Does |
|---|---|---|
| `dashboard` | at login, restarted if it exits | `dashboard/serve.py --no-open` on loopback 8642 and the tailnet door's 8644, fronted by `tailscale serve` on 8643, so the dashboard is answering without anyone starting it |
| `caffeinate` | at login, restarted if it exits | `caffeinate -ims`, so the Mac never sleeps under the services, the routines at fixed hours and the self-hosted runners |

Every routine is one launchd job labelled `com.helm.<name>`. `daily HH:MM` becomes a
`StartCalendarInterval`, `weekly <day> HH:MM` (`mon` to `sun`) one with a `Weekday`,
`every Nm` becomes a `StartInterval` with `RunAtLoad`, so a laptop that wakes gets a fresh
snapshot instead of waiting out the interval.

`launchd.py` is what decides all of that, as pure functions of the registry and the
two paths handed to them, tested by reading the generated text back with `plistlib`
the way launchd reads it. `install-routines.sh` runs `launchd.py --list` for the plan
and `launchd.py --plist <label>` for each file, and owns the routines' `launchctl` calls
and files in `~/Library/LaunchAgents`. Both halves of the installer loop over the same
listing, so what it can install is exactly what `--uninstall` removes. A routine paused
from the dashboard (its plist in `~/.helm/disabled/`) stays paused through a reinstall: the
installer refreshes the parked plist and loads nothing. Then it hands over to
`services.py install`, and `--uninstall` to `services.py uninstall`.

Install or reinstall after adding a routine or a service, or changing a schedule:

```sh
runner/install-routines.sh              # every routine and every service, then orphans removed
runner/install-routines.sh --uninstall  # unload and remove all of them
runner/launchd.py --list                # the routines' plan, without touching launchd
launchctl kickstart -k gui/$(id -u)/com.helm.capture     # run one now
runner/services.py restart dashboard                      # restart a service
```

A routine's command is its script, `runner/routines/<name>.sh`, joined to whatever root the
installer is run from. Nothing names one machine, so moving helm to another is a re-run
rather than an edit.

## Services

Any repo can have helm run its long-running processes. It commits a `helm-services.toml`
at its root; a spec that must not be committed (a public repo with a private port, say)
goes in `~/.helm/services/<anything>.toml` instead. `services.py` finds every spec each
time it looks (helm's own, each folder under `~/Projects` except `archive/` and
dot-folders, then the registered ones), so nothing keeps a list of them.

```toml
[service.keel]                      # the name: lowercase, digits, hyphens; label com.helm.keel
does = "Serves Keel's phone app."   # one line for the dashboard (optional, like why and writes)
program = "python3"                 # a bare word is found on PATH; ./serve.py is a file
args = ["server.py", "--quiet"]     # passed as they are; a leading ~ becomes home
working_dir = "app"                 # relative to the repo; the repo itself when left out
env_file = ".env"                   # read at every start by service_run.py, never put in the plist
env = { KEEL_MODE = "fast" }        # plain values, put in the plist (not PATH or HOME)
port = 8700                         # or ports = [8700, 8702]; every port it listens on
health = "/health"                  # GET on the first port; or a full http:// URL, or "tcp:8700"
tailscale = { https = 8701 }        # tailscale serve --https=8701 to 127.0.0.1:<first port>
                                    # (to = 8702 picks another of its ports)
throttle_s = 15                     # the least time between restarts (default 15)
process_type = "Interactive"        # launchd's ProcessType, when the default throttles it
replaces = ["com.example.keel"]     # hand-made agents this takes over: removed at install
```

Three kinds, by what starts the process:

| Kind | Spec | launchd |
|---|---|---|
| kept alive | neither key below (the default) | `RunAtLoad`, `KeepAlive`, `ThrottleInterval` |
| timed | `schedule = "weekly sun 08:00"`, the grammar of `models.json` | `StartCalendarInterval` or `StartInterval` |
| per connection | `socket = { port = 16000 }` (`host` defaults to `127.0.0.1`) | `Sockets` and `inetdCompatibility` with `Wait` false: launchd accepts and starts the program for each connection, the socket on its stdin and stdout, so no log file is attached |

A registered spec has no repo to stand in, so it must give `working_dir` starting with `~` or
`/`, and may name its `repo` (a folder under `~/Projects`) so the dashboard files it there.

The catalog refuses, in words, a spec that does not parse or has an unknown key, a name two
specs declare or a routine already has, and a port two services claim (any listening port,
socket or tailscale https port): every service involved is left out and the rest still
install. `services.py ports` is the one list of ports in use.

Logs go to `~/.helm/logs/com.helm.<name>.out` and `.err`, where the Background tab reads
them. `install` with no names also removes every `com.helm.*` agent that neither a routine
nor a service declares (a paused routine is not one), so what is loaded is what is declared.

```sh
runner/services.py list                  # name, repo, kind, ports, spec file
runner/services.py ports                 # the port registry
runner/services.py check                 # every spec mistake; exit 1 if any
runner/services.py plist keel            # the plist it would write
runner/services.py install [keel ...]    # write, load, map tailscale serve, remove what it replaces
runner/services.py uninstall [keel ...]  # unload, remove the plist, unmap tailscale serve
runner/services.py restart keel          # launchctl kickstart -k
runner/services.py status [keel ...]     # probe now; --json for the records; writes nothing
```

### Service health

The `service-health` routine runs `services.py probe --status` every five minutes and
writes `status/service-health.json`: per service its state, pid, last exit, restarts in the
last hour (a new pid each time launchd restarts it, remembered in
`~/.helm/services/history.json`), health probe and whether its tailscale serve mapping is in
place (shape in `docs/data-shapes.md`). States:

| State | Means |
|---|---|
| `up` | running, and answering when it has a health address |
| `idle` | a timed or per-connection service between starts, which is normal |
| `starting` | running for under three minutes and not answering yet, so a restart is not an outage |
| `unhealthy` | running, but its health address does not answer |
| `down` | a kept-alive service launchd holds that is not running |
| `failed` | a timed service whose last run exited non-zero |
| `not loaded` | declared, but launchd does not hold it |

A service that is down is its own alert, `service:<name>` (below), not this routine's
failure, so the routine says `pass` with one problem line per service for its card; three or
more restarts in an hour is a problem too. A broken catalog makes it `fail`. The Background
tab shows each service's state, health address, ports and spec, and the fleet panel one
health column per repo.

## The integrity check

Six deterministic checks, then Claude only if one fails.

- `checks/check_pointers.py` - every backticked path in every router resolves
- `checks/check_links.py` - every wikilink in the vault resolves. Code spans are
  skipped, since Obsidian does not render a link inside backticks, and `Inbox/`
  is a valid target but never a source, so a dead link in an old report cannot
  fail the check forever
- `checks/check_registry.py` - every repo under `~/Projects` has a project note,
  and every note's `repo:` points at a folder that exists. Folders listed in the
  vault's `Atlas/Projects/_registry-ignore.md` are not projects, as for `update-vault`
- `checks/check_freshness.py` - every capture source in `agenda.json` and
  `projects.json` is succeeding and produced its rows within twice its cadence,
  read from those two files rather than from a status file summarising them
- `checks/check_service.py` - every service spec parses and claims no name or port
  another has, and every service is loaded, running and answering its health address, with
  its tailscale serve mapping in place: the same probe as the `service-health` routine.
  Each line says what is wrong in words
- the dashboard's own checks, which nothing else runs on a schedule:
  `npm --prefix dashboard run check` (the loop guard, the model tests and the
  caching policy under `node --test`, the worker's own type check, then
  `svelte-check`) and `python3 -m unittest discover`
  over `dashboard/server`, `runner` and `runner/producers`. A tree with no
  `dashboard/node_modules` reports one FAIL line naming the install command, rather
  than pages of npm output

On failure it writes `Inbox/runs/integrity/YYYY-MM-DD.md` in the vault with the raw
output, then asks Claude (Sonnet, low effort, per `models.json`) for one bullet
per problem: what broke, likely cause, and the fix. When the FAIL lines hash the same
as the last explained run's, it reuses that explanation from
`status/integrity-check-explained.md` instead of asking again, so a failure that
lingers for a week costs one call. On success it deletes today's report and writes
nothing but `status/integrity-check.json`. Either way it commits the report folder,
and only that folder, in the vault; it never pushes.

This is the routine that makes everything else trustworthy. Routers are only
worth reading if their pointers are real.

## The crash watch

macOS writes a report for every crash to `~/Library/Logs/DiagnosticReports/`, and kernel
panics and watchdog resets can land in `/Library/Logs/DiagnosticReports/`, read when it is
readable without sudo. With the crash dialog off, nothing else surfaces them.
`checks/check_crashes.py` reads both once a week and sorts each report by kind:

- **Always flagged:** a kernel panic, a watchdog reset, an unexpected shutdown.
- **Counted:** a crash. A process is flagged at 5 or more in the seven days, at 3 or more
  within an hour (a loop), or at 2 or more when it had none in the four weeks before, judged
  only once the history reaches back that far.
- **Not counted:** a slow exit (launchd asked a daemon to quit and killed it when it took too
  long, `XPC_EXIT_REASON_SIGTERM_TIMEOUT`; on the Mac this was tuned on, three reports in
  five), a guard fault the process survived (`ExcUserFault_`), and low-memory reports unless 3
  fall within a day.

The thresholds are constants at the top of the check. Its ledger at
`~/.helm/crash-watch/seen.json` keeps six weeks of crashes by incident id, so the new-crasher
rule outlives macOS pruning the folder.

On a flagged week `routines/crash-watch.sh` writes `Inbox/runs/crash-watch/YYYY-MM-DD.md`
with the check's lines, then asks Claude (Sonnet, low effort, no tools) to read the newest
report of each distinct crash (exception, application notes, the crashed thread's top
frames, and where an uncaught exception was thrown) and say what is crashing, how often, the
likely cause and what to try. The status says `flagged` with the report's path: the card
turns red and the alert pushes once per report, but no fix session starts, since nothing in
helm is broken (ADR 0050). A clean week deletes today's report. Either way it commits the
report folder, and only it, in the vault. A check that breaks writes `fail`.

```sh
python3 runner/checks/check_crashes.py               # this week's verdict, nothing written
python3 runner/checks/check_crashes.py --days 30     # a longer look
launchctl kickstart -k gui/$(id -u)/com.helm.crash-watch
```

## CI health

GitHub Actions can stop with nobody hearing: from about 2026-11-21 a billing lock on the
account failed every job before it started, and for 16 days nothing noticed while two daily
deploys stopped. `checks/check_ci.py` reads the account through `gh` every six hours. The
repos come from `gh repo list` at run time, never from a list in code, and archived repos
and forks are skipped. For each repo with workflows, on its default branch:

- **Latest run failing.** The newest run of each active workflow failed, timed out or could
  not start. So does the newest run filed under no listed workflow, which is where GitHub
  puts a run it could not even build.
- **The account.** A failed job whose annotation names billing or a locked account is the
  account's problem. Once one is seen, every repo whose runs never created a job is the same
  lock, and without one, three repos like that at once still are. They collapse into one
  `account:` line naming the repos, and those repos' unstarted and stale lines are dropped.
  A job that ran and failed stays the repo's own line.
- **Scheduled workflows.** The cron in the workflow file gives the longest wait between
  fires; no success in twice that plus an hour is a line, and so is a workflow GitHub
  turned off after 60 days without activity.
- **Queued jobs.** A job waiting over an hour means no runner took it, typically a
  self-hosted runner that is asleep or offline.
- **Self-hosted runners** registered to the repo and offline.
- **Dependabot** pull requests open over 14 days, from one search over the account.

Every problem is one line, and the status keeps them under `problems` for the routine's card.
A finding is not this routine's failure, so the status says `flagged` (ADR 0050): the card
turns red and the alert pushes, but no fix session starts. The status also carries a
`fingerprint` over the problems' identities rather than their wording, so the alert pushes
again when the set of problems changes, not when an age in a line ticks over. A part of the
account it cannot read is an `ERROR` line and a `fail`.

The routine runs at load, so at boot it can start before the machine is ready. A run in the
first five minutes after boot waits out the rest, because this Mac's own self-hosted runners
take a minute or two to reconnect and would read as offline until the next run. And when
`gh` says it could not connect at all, the first read retries every 10 seconds for up to two
minutes, then fails as before. A refused sign-in or any HTTP answer fails at once.

```sh
python3 runner/checks/check_ci.py           # the verdict now, nothing written
launchctl kickstart -k gui/$(id -u)/com.helm.ci-health
```

## Doctor

The skills repo keeps an environment doctor (`scripts/doctor/doctor.sh`): one probe per
setup rule, each ending PASS, FAIL or MANUAL, which catches drift only when someone runs it.
`checks/check_doctor.py` runs `doctor.sh --batch` weekly from `$HELM_SKILLS_ROOT` (default
`~/Projects/skills`), the mode the doctor keeps stable for routines: it never prompts, its exit
codes are fixed, and it ends with `doctor: N pass, N fail, N manual, N cleaned (<time>)`. It
also gets stdin from `/dev/null` and a session of its own, so no probe can wait on a terminal.
The check parses the text: `== <section>` lines, one line per probe, `CLEAN` lines from the
doctor's cleanup pass, and the closing counts, which must agree with the lines (no probes at
all is an error too). Probes are named `<section>/<probe>`.

A failing probe is drift in the machine, not this routine's failure, so the status says
`flagged` (ADR 0050) with one problem line per failing probe. `~/.helm/doctor/last.json` keeps
the last run's failing probes, and the status's `fingerprint` moves only when a probe fails
that was not failing then: a failure that persists alerts once, and one that comes back
after a clean run alerts again (the alert prefers a status's `fingerprint` to its weekly
`report` path). Any FAIL or MANUAL line writes `Inbox/runs/doctor/<day>.md` with the full output; a clean run deletes
it. Either way the routine commits that folder, and only it, in the vault. A doctor that is
missing, hangs past 15 minutes, or prints something unreadable is a `fail`.

```sh
python3 runner/checks/check_doctor.py          # the verdict now, nothing written
launchctl kickstart -k gui/$(id -u)/com.helm.doctor
```

## Branch hygiene

Worktree branches are meant to be deleted once merged, and nobody does it.
`checks/branch_hygiene.py` does, weekly, in every repo under `$HELM_PROJECTS` (default
`~/Projects`) one level deep, skipping `archive/` and dot-folders, plus the members of a
workspace's `repos/` folder. The rules are ADR 0052:

- **Deleted:** a local branch whose tip is in the default branch (origin/HEAD, then `main`,
  then `master`; local or origin's), or whose every commit `git cherry` finds upstream (a
  rebase or one-commit squash). `git branch -d`, and `-D` only for a branch judged merged
  that `-d` does not see as merged.
- **Removed:** a worktree that is not the main one, whose branch is merged (or whose
  detached HEAD is in the default branch), with an empty `git status --porcelain`, not
  locked, and with no checkout or commit in 24 hours. `git worktree remove` without
  `--force`, then its branch. `git worktree prune` runs first.
- **Never touched:** the default branch, the long-lived names (`main`, `master`, `develop`,
  `dev`, `staging`, `production`, `prod`), a branch checked out in a worktree that stays, and
  anything unmerged. Nothing is fetched or pushed.

Unmerged branches (age, last commit, commits ahead, worktree) and merged worktrees kept
dirty or locked go in `Inbox/runs/branch-hygiene/<day>.md` for the owner to decide, and
today's report is deleted when nothing is left. The routine commits that folder, and only
it, in the vault. `status/branch-hygiene.json` carries every scanned repo (shape in
`docs/data-shapes.md`) and says `pass` whenever every repo was read, since unmerged work is
not a failure; a repo that cannot be read is a `fail` with one line per repo.

```sh
python3 runner/checks/branch_hygiene.py --dry-run   # what would go, nothing changed or written
python3 runner/checks/branch_hygiene.py             # clean for real, no status or report
launchctl kickstart -k gui/$(id -u)/com.helm.branch-hygiene
```

## Job search

Not scheduled. Its entry sits under `manual` in `models.json`, not `routines`, so
`install-routines.sh` never installs it and the alerts and the Background tab never
list it. It keeps its models there and runs by hand with `runner/routines/job-search.sh`.

`jobs/run.py` runs seven stages, each leaving its result as JSON under
`status/job-search/<day>/` beside a `dropped-<stage>.json` naming every drop and its
reason, so one can be rerun alone with `--only` and a bad morning can be read back:

| Stage | Does | Model |
|---|---|---|
| `search` | Every query in the vault's `Atlas/Work/files/job-search/criteria.json` against LinkedIn's public listings, with the experience, posted-within, remote, `job_types` and `job_functions` filters on the request, per bucket (near home, remote) until the bucket's `targets` of cards the pool has never met is reached. Titles and employers screened by `title_deny` and `company_deny`; cards already in the pool recorded as such | none |
| `detail` | Each posting page fetched once (cached under `cache/`), descriptions screened by `description_deny`, the years floor, and the remote check (a posting outside `home_location` must match `remote_says` and none of `remote_denies`) | none |
| `eligibility` | One call per batch of `batch_size` postings, a fixed JSON form per posting: citizenship against the owner's `work_status`, clearance (Public Trust counts), reposted on behalf of another employer, each with the sentence it rests on. Code drops from the form | `passes.eligibility` |
| `skills` | One call per batch of `batch_size` postings with the owner's skills inventory (`skills_note`): the years floor from the required section only, the primary stack, each required skill marked has, adjacent or missing. Drops on `max_years`, `never_stack` and `max_missing` | `passes.skills` |
| `rank` | Today's survivors plus the pool's live entries from earlier days, expired past `pool_days`, cut to `shortlist` by a cheap score; one read-only Claude call reads each in full with both verdicts, may overturn any, and picks at most `count`, best first, with a tier and a sentence each | the routine's entry |
| `tailor` | One headless `resume-tailor` run per pick into `~/Desktop/Job Apps/Jobs <day>/<rank> <Company> - <Title>/`, two at a time; a folder that already holds both PDFs is skipped, so a rerun resumes | the skill's entry |
| `report` | The funnel (`funnel.json`), the research note `Atlas/Work/research/<day>-jobs-top-<count>.md` opening with it, the dropped note `<day>-jobs-dropped.md` listing every drop with link, stage and reason plus the pool carryovers, a mirror of the folders under `Atlas/Work/files/applications/<day>/`, a vault commit, a due-today Work idea in `Atlas/Ideas/`, and `~/Desktop/Job Apps/Jobs <day>.pdf` with the funnel line and the cost per stage | none |

The pool, `status/job-search/pool.json`, holds one record per posting the search has
met: `judged` (passed, never shown), `dropped` (stage and reason), `picked` (the day) or
`expired`. A judged posting is ranked again each morning until it is picked or ages out,
so the list is the best of everything live. Verdicts are cached under `verdicts/<id>.json`
beside a key over what shaped that pass's question (the work status, or the skills
inventory), so a posting is judged once per version of that question and the thresholds
can be tuned without re-judging. A batch call that fails, or leaves a posting unanswered,
is asked once more for what is still missing, then those postings are dropped closed. Every model call asks for JSON output and its token counts and
list-rate cost are summed per stage in `costs.json`.

The criteria file is the only thing that knows who is searching: the queries, the deny
regexes, the owner's work status, profile and thresholds, and the path of the skills
inventory the skills pass reads. `demo-vault/` carries a fictional one. A batch call that
fails twice drops its postings closed with the failure as the reason; a stage where every
call fails, or any other failure, still writes the note and the PDF, saying what failed,
and `status/job-search.json` reads `fail`. It is not silent on
success: the report is the point.

```sh
python3 runner/jobs/run.py                      # what the routine script runs
python3 runner/jobs/run.py --limit 2            # tailor the first two picks only
python3 runner/jobs/run.py --only rank          # rerun one stage from the previous stage's file
python3 runner/jobs/run.py --desktop /tmp/d     # the morning folder somewhere other than ~/Desktop/Job Apps
python3 runner/jobs/run.py --replay --day D     # a past day again from the cache, pool untouched, files and funnel in <day>/replay/
```

The Mac has to be awake at 04:00 for the folder to be ready by morning; launchd runs a
missed job at wake instead, and ten tailorings take about an hour. `sudo pmset repeat
wakeorpoweron MTWRFSU 03:55:00` schedules the wake.

## Alerts

`alerts.py` runs when every routine exits, after its status file is written and its output
printed, so it also runs on capture's half-hour beat (ADR 0039). It evaluates five
conditions and keeps one file per alert at `~/.helm/alerts/<key>.json`, its name the key
percent-encoded (shape in `docs/data-shapes.md`):

| Key | Tab | Opens when | Closes when |
|---|---|---|---|
| `routine:<name>` | background | its status result is not a pass | a later run passes |
| `quiet:<name>` | background | no run in twice its cadence from `models.json` | it runs |
| `service:<name>` | background | not loaded, not running (a timed one: its last run failed), not answering its health address in the last probe, or restarted three or more times in an hour | it answers |
| `ci:<repo>#<n>` | projects | the latest CI on one of the owner's own open pull requests failed, from capture's GitHub rows | it passes, or the pull request leaves the open list |
| `idea:<hash>` | ideas | an open idea's due date is today or past | it is done, dropped or promoted, or the date moves |

A paused routine never alerts. Evaluating twice writes nothing the second time. A dismissed
alert stays hidden while its fingerprint matches, so backup's "volume absent" alerts once
and only a different failure reopens it. An unplugged drive is not a failure until the
last good copy is 14 days old: until then backup reports `away`, a pass. CI that is still
running, and every CI alert while the GitHub source is failing, is left as it was. A source
that raises leaves its own alerts alone and the others still run. Closed alerts older than a week are deleted.

Each newly opened alert is pushed once through `push.py`, which calls
`dashboard/scripts/push.mjs` with a timeout; the due ideas of one evaluation share one
notification ("3 ideas are due"). A push that fails is logged and tried again next time, and
never fails the routine. An idea's key is a hash of its id and its title is fixed, so no
idea text reaches a file, a log line or a push.

```sh
python3 runner/alerts.py    # one evaluation, silent unless something fails
```

### Fix sessions

After the pushes, every visible `routine:`, `quiet:` or `service:` alert with no session
starts a Claude session that diagnoses and fixes the job unattended (ADR 0041). CI and idea
alerts never do. `triage.py` builds the brief from `models.json`, the job's status file,
the last 80 lines of its two logs, launchd, and the commits in its owning project since its
last success. The session fixes, tests, commits under that repo's CLAUDE.md, reruns the
job, and stops before deleting data, rewriting vault history or touching a credential.

It starts as a T3 thread (`~/.t3/bin/t3`, or `HELM_T3_BIN`) and falls back to a detached
`claude -p` (`HELM_CLAUDE_BIN`) when T3 does not answer. Model and effort are
`on_alert.triage` in `models.json`. The alert's `session` holds the thread link or the
headless run's log, and the dashboard shows it under the alert.

It is off until you turn it on:

```sh
touch ~/.helm/triage/enabled                       # turn fix sessions on
rm ~/.helm/triage/enabled                          # and off
python3 runner/triage.py --brief routine:capture   # print the brief a session would get
```

`~/.helm/triage/<day>/` holds each session's brief, its claim and a headless run's log.
A quiet or service alert waits five minutes before it starts one, so a restart is not an
outage. It allows one session per alert key a day and three a day in all; a start that fails
leaves no claim and is tried on the next evaluation.

## Capture

`producers/capture.py` runs seven sources, each its own failure domain, and writes
two merged files the dashboard reads:

- `status/agenda.json` - open ideas under `ideas`, soonest due first, and the next
  fire of every routine under `routines`
- `status/projects.json` - every project under `projects`: the project notes joined
  to their repos' branches and last commit, their tracker's open issues, their open
  pull requests with CI, and their count of open ideas (contract in
  `producers/sources/projects.py`, served as `dashboard/README.md` describes); and
  every repo and workspace under `~/Projects` under `in_flight`

`projects` reads only local files and git. `github` calls the network (`gh`), so GitHub
being down keeps the last pull requests and leaves the git facts fresh.

Two more sources feed the dashboard's fleet panel (`GET /api/fleet`) from their caches and
are merged into neither file, so they never restamp or blank a tab:

- `deploys` (`producers/sources/deploys.py`) - for every git repo under `~/Projects`,
  workspace members included: a Fly app named by a `fly.toml` at the root or one folder
  down (`fly releases --image` and `fly image show`, 20 seconds each), and the shared iOS
  ship's TestFlight ledgers, from a `ledger =` line in the repo's `ios/ios.conf` or from
  `~/.helm/shipped/` by which repo holds the shipped commit. Each says how many default
  branch commits are not live: by commit when the image carries a git sha label or tag,
  else by commit time after the release, marked approximate. A target that fails is that
  target's `error`, never the whole source's.
- `issues` (`producers/sources/issues.py`) - open issue counts, one `gh repo list <owner>`
  per owner the repos' `origin` remotes name. A failed call fails the source and keeps the
  last counts.

The repos rows also carry each repo's `head` and `default_head` (sha, subject and time),
whether it has a GitHub Actions workflow, and, for a workspace, a repo row per member
under `members`; the contract is the docstring of `producers/sources/repos.py`.
`check_freshness.py` reads the two merged files only, so these two sources' staleness
shows on the fleet panel rather than in the integrity check.

Each source also keeps its own cache at `status/sources/<name>.json`, and both
merged files copy that source's envelope verbatim under `sources.<name>`:

| Field | Means |
|---|---|
| `produced` | last success, and the time the rows were actually true |
| `attempted` | last try. It differs from `produced` exactly when the source is failing |
| `ok` | false when this run failed. The rows beside it are then the last good ones |
| `reason` | `auth`, `network`, `deps`, `timeout`, `parse` or `crash`, with detail |
| `count`, `cadence_s` | rows held, and how often the source is supposed to run |

Each merged file's own `produced` is the newest of its sources', so re-merging after one
source reran does not restamp rows nothing recollected.

So a failing source never blanks the dashboard and never lies about its age. Every
time-dependent number (late, age, days since touched) is left to the reader, which
is the only thing holding `now`.

```sh
python3 runner/producers/capture.py                       # what launchd runs
python3 runner/producers/capture.py --only ideas          # rerun one source, re-merge both files from the caches
python3 runner/producers/capture.py --only ideas --print  # one source, nothing written
python3 runner/producers/capture.py --print               # every source, nothing written
```

Secrets are named in `.env` at the helm root, never committed. `.env.example`
lists every name and its default.

### Ideas

An idea is one note at `Atlas/Ideas/<created>-<slug>.md`; the shape is in
`docs/data-shapes.md`. Writing one goes through `producers/idea_edit.py`, never by hand:

```sh
python3 runner/producers/idea_edit.py add "<title>" [--project <title>] [--department <D>] [--due YYYY-MM-DD]
python3 runner/producers/idea_edit.py status <path-or-slug> open|done|dropped
python3 runner/producers/idea_edit.py due <path-or-slug> YYYY-MM-DD|none
python3 runner/producers/idea_edit.py promote <path-or-slug> [--repo owner/name]
python3 runner/producers/idea_edit.py list [--status open] [--json]
```

Each write commits the one note in the vault with a subject that names the action
(`Add an idea`, `Mark an idea done`) and never the idea's text (ADR 0038), then reruns
capture's ideas source. `parse_idea` in the same module is the only reader of an idea
note. `HELM_VAULT_ROOT` (an absolute path) points the producers at a copy of the vault.

## Session notes

`hooks/session_note.py` is registered on three Claude Code hooks in
`~/.claude/settings.json`. It is deterministic, calls no model, reads no transcript,
and finishes in about a tenth of a second.

| Hook | Does |
|---|---|
| `Stop` | Overwrites `status/sessions/<cwd key>/<session id>.md` with the latest assistant message, trimmed to 1500 characters, plus cwd, time, session id and branch. Keeps the newest 5 per folder |
| `SessionEnd` | Records `reason:` on that note |
| `SessionStart` | Prints the newest note for this folder, so a fresh session opens knowing where the last one stopped |

The cwd key is the folder's path under `$HOME` with `/` replaced by `__`, so
`~/Projects/helm2` becomes `Projects__helm2`. Nothing is ever written into the
session's own working directory, which is why a note helm writes cannot make a repo
read as dirty. `producers/sources/repos.py` joins the newest note onto each repo row
as `last_session`.

Sessions inside the vault (`HELM_VAULT_ROOT`, any depth) get no note and no recap. The
vault holds every topic, so its last session is unrelated to the next one and often
private.
