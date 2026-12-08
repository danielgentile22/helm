# Data shapes

The records the tabs are built on (ADRs 0037 and 0039). Projects, ideas and devices are
vault notes the owner can read and edit by hand. The routine record is assembled per
request, and alerts live in State. Examples use the demo vault's cast.

## Project

The existing project note, with two optional fields added. Found anywhere in Atlas by
`type: project`.

```yaml
---
type: project
title: Keel
status: active            # active | dormant | shipped | archived
repo: ~/Projects/keel      # a repo, or a workspace folder holding several
tracker: github           # github (default when the repo has a GitHub remote) | scratch | none
pull_requests: all        # all (default) | mine: only the owner's own branches and pull requests
pinned: true              # optional, sorts first
---
```

- `tracker: scratch` reads `<repo>/.scratch/*/issues/*.md`. Each file's `Status:` line is
  one of the five triage labels; `resolved` and `wontfix` count as closed.
- With `tracker: scratch` the repos under the workspace are still read for branches,
  pull requests, last commit and CI, filtered by `pull_requests`.
- Capture writes what the tab shows to `~/.helm/status/projects.json`, one entry per
  project: open issues by status, open pull requests, unmerged branches, last commit, CI
  result. The tab never calls GitHub.

## Idea

One note per idea at `Atlas/Ideas/<created>-<slug>.md`.

```yaml
---
type: idea
created: 2026-11-01
status: open              # open | done | dropped | promoted
project: Keel             # a project title, optional
department: Projects      # Work | Projects | Chess | Life; derived from project when set
due: 2026-11-15           # optional
issue: https://github.com/example/keel/issues/12   # set on promotion
---
Let Priya export the Lisbon itinerary as a calendar file

Anything else, in any shape.
```

- The first body line is the title. The capture box writes only that line plus
  frontmatter.
- An idea with neither project nor department gets `department: Life` until edited, so
  nothing is unfiled.
- Promotion to a scratch tracker writes `<repo>/.scratch/ideas/issues/<NN>-<slug>.md`
  with `# <title>`, `Status: needs-triage`, a `Repo:` line when one is named, and the
  rest of the idea's body, and sets `issue:` to that path. Promotion to GitHub files the
  title and the rest of the body, plus a line saying it came from helm, and sets
  `issue:` to the issue URL. `issue:` is written before `status: promoted`, so an open
  idea with an `issue:` is a promotion whose commit failed, and promoting it again
  records that issue instead of filing another.
- Editing rewrites the title line, the notes after it (`notes` in the row), or the
  project. The file name keeps its first slug, so the id never changes. A promoted idea
  is not edited; it lives on in its issue.
- Every write is a vault commit whose subject names the action only: `Add an idea`,
  `Edit an idea`, `Promote an idea`, `Drop an idea`.

## Device

The existing device page, with frontmatter added. One note per device, found anywhere in
Atlas by `type: device`. The page's prose (Identity, Role, State, History) stays as it is.

```yaml
---
type: device
title: Studio desk Mac
kind: desktop             # desktop | laptop | phone | tablet | watch | display | dock | storage | network | audio | camera | home
status: in service        # ordered | in service | spare | retired | sold
role: always-on host for helm and T3 Code
t3: host                  # host | client | none
tailnet: studio-desk      # tailnet host name, optional; joins live presence
specs:                    # free map, shown as a table
  chip: M5 Max
  memory: 64 GB
  storage: 2 TB
purchased: 2026-09-23
warranty_until: 2029-09-23
---
```

- Online status and last seen come from `tailscale status --json` at request time, joined
  on `tailnet`. A device with no `tailnet` shows no presence, not "offline".
- Live usage comes only for the machine the dashboard runs on, the tailnet's `Self`: memory
  used (counted the way Activity Monitor counts it) and memory pressure, disk used on the
  Data volume, the one-minute load against the core count, and boot time. Read fresh per
  request; each part is null when its probe fails. Every other device has `usage: null`.
- `usage.history` is the last hour of CPU, GPU and memory: the server samples every 10
  seconds in memory, up to 360 points, oldest first. It starts empty when the server
  restarts. A point's `cpu` is the share busy since the point before (0 to 1), `gpu` is the
  GPU's "Device Utilization %" from `ioreg` (0 to 1, no root needed), `memory` is bytes in
  use, and any is null when its probe failed. The Devices tab asks every 10 seconds to match.
- The desk (`/desk`) has a finer feed of its own, `GET /api/machine/usage`: a point every
  2 seconds for the last 5 minutes, with `memory` as a share of the total rather than
  bytes. Its sampler runs only while the desk asks. The shape is in `dashboard/README.md`.
- Devices that today share a note (a phone and a watch in one page) get a page each.

## Routine record

Not stored. Assembled per request from four sources, so the Background tab never
disagrees with the machine.

| Field | From |
|---|---|
| `name`, `schedule`, `model`, `effort`, `why`, `project`, `does`, `writes` | `models.json` |
| `command` | what launchd runs, repo-relative: `runner/routines/<name>.sh`, or a service's program and args as its spec gives them |
| `kind` | `routine` when `models.json` lists it, `service` for any other `com.helm.*` job |
| `listed`, `runs`, `schedule`, `source`, `ports`, `tailscale` | services only, from the service spec (`runner/services.py`): whether a spec declares it, `keep-alive`, `timed` or `socket`, the timed schedule, the spec file (home-relative), the ports it listens on, and its `{https, to}` tailscale serve mapping. A loaded job no spec declares has `listed` false and the rest null or empty |
| `health` | services only: the `service-health` routine's last probe, `{state, ok, url, error, restarts_1h, tailscale_mapped, checked}`, or null before its first run (states below) |
| `loaded`, `running`, `pid`, `last_exit` | `launchctl list` |
| `paused` | its plist is in `~/.helm/disabled/` |
| `problems` | the status file's `problems`, one line per problem the last run found (CI health writes them), at most 30 lines of 400 characters; `[]` when it wrote none |
| `last_run`, `result`, `failures`, `last_success` | `~/.helm/status/<name>.json`, normalised at the boundary (backup writes `ran` and epoch seconds; the rest write `last_run`). A status of `flagged` (ADR 0050) is a `fail` here, and the card shows the raw word `flagged` |
| `next_run` | `runner/schedule.py` `next_fire`, unless paused |
| `log_tail` | the last lines of `~/.helm/logs/com.helm.<name>.err` and `.out` |

Run now is `launchctl kickstart`; pause and resume move the plist and boot it out or in.
Services can be restarted from loopback only.

## Service health status

`~/.helm/status/service-health.json`, written every five minutes by the `service-health`
routine (`runner/services.py probe --status`), and read by the alerts, the Background tab
and the fleet panel.

```json
{"routine": "service-health", "last_run": "2026-09-20T12:00:00Z", "result": "pass", "failures": 0,
 "problems": ["keel: running but http://127.0.0.1:8700/health does not answer (ConnectionRefusedError)"],
 "services": {"keel": {
   "repo": "keel", "label": "com.helm.keel", "kind": "keep-alive", "state": "unhealthy",
   "pid": 4242, "last_exit": -15, "restarts_1h": 1, "ports": [8700],
   "health": {"url": "http://127.0.0.1:8700/health", "ok": false, "status": null, "ms": null,
              "error": "ConnectionRefusedError"},
   "tailscale": {"https": 8701, "to": 8700, "present": true},
   "checked": "2026-09-20T12:00:00Z"}},
 "last_success": "2026-09-20T12:00:00Z"}
```

- `result` is `fail` only when a spec is broken or collides (`failures` counts those, and
  their lines come first in `problems`); a service that is down is its own `service:` alert.
- `kind` is `keep-alive`, `timed` or `socket`. `state` is `up`, `idle` (a timed or
  per-connection service between starts), `starting` (running under three minutes and not
  answering yet), `unhealthy`, `down`, `failed` (a timed service's last run exited
  non-zero) or `not loaded`. `up`, `idle` and `starting` are healthy.
- `repo` is the folder under `~/Projects` the spec came from, or a registered spec's `repo`.
- `health` is null when the spec names no health address, and for a kept-alive service that
  is not running. `kind` of the probe is in the URL: `http://` is a GET answering 2xx or 3xx,
  `tcp://` a connect.
- `tailscale.present` is null when `tailscale serve status` could not be read.
- `restarts_1h` counts new pids seen in the last hour; the pids are kept in
  `~/.helm/services/history.json`.

## Fleet record

Not stored. Assembled per request by `dashboard/server/fleet.py` and served at
`GET /api/fleet`, one record per git repo under `~/Projects` (the full example is in
`dashboard/README.md`, Fleet).

| Field | From |
|---|---|
| `name`, `path`, `remote`, `dirty` | capture's repos source; a workspace member is `<workspace>/<member>` |
| `commit` | the repos row's `head` when it is on the default branch, else `default_head` |
| `ci` | `~/.helm/status/ci-health.json`'s `problems`, joined on the remote's repo name |
| `deploys` | capture's deploys source (Fly releases, TestFlight ledgers) |
| `issues` | capture's issues source, joined on `owner/name` |
| `branches` | `~/.helm/status/branch-hygiene.json`'s `repos.<name>`, null before it reports |
| `services` | `~/.helm/status/service-health.json`'s services whose `repo` is the row's name |
| `tone` | the worst of the above: `bad`, `warn` or `ok` |

## Branch hygiene status

`~/.helm/status/branch-hygiene.json`, written by `runner/checks/branch_hygiene.py` through
`runner/status.py` on every run that is not a dry run (ADR 0052). Paths are in `~` form.

```json
{
  "routine": "branch-hygiene",
  "last_run": "2026-12-06T14:30:02Z",
  "result": "pass",
  "failures": 0,
  "problems": [],
  "report": "Inbox/runs/branch-hygiene/2026-12-06.md",
  "repos": {
    "compiler": {
      "path": "~/Projects/compiler",
      "default_branch": "main",
      "deleted": ["fix-parser"],
      "removed_worktrees": ["~/.t3/worktrees/compiler/t3-1a2b"],
      "unmerged": [{"branch": "lisbon-trip", "age_days": 12, "subject": "Draft the itinerary",
                    "ahead": 3, "worktree": null}],
      "kept_worktrees": [{"path": "~/.t3/worktrees/compiler/t3-3c4d", "branch": "keel-port",
                          "reason": "dirty"}]
    }
  },
  "last_success": "2026-12-06T14:30:02Z"
}
```

- `result` is `pass` whenever every repo was read, however much is unmerged, and `fail`
  when one could not be, with one `problems` line per repo (or per action git refused).
- `report` is vault-relative, and null when nothing was left to decide.
- `repos` holds every repo scanned, keyed by its folder name, or `<folder>/<member>` for a
  workspace member, with empty lists when there was nothing to do. A repo with no default
  branch has `default_branch: null` and is left alone.
- `unmerged[].age_days` is whole days since the branch tip's commit; `ahead` counts commits
  not on the default branch (origin's when there is one); `worktree` is where it is checked
  out, the repo's own checkout included, or null.
- `kept_worktrees[].reason` is `unmerged` (its branch or detached HEAD holds work not in the
  default branch), `dirty` (merged, but `git status --porcelain` is not empty), `locked`
  (git's worktree lock) or `recent` (merged and clean, but checked out or committed to in
  the last 24 hours, so possibly still in use). `branch` is null for a detached worktree.
- A run that crashed before writing writes the status without `problems` and `repos`.

## Alert

One file per alert at `~/.helm/alerts/<key>.json` (ADR 0039). The key names what the
alert is about, so evaluating the same condition twice rewrites the same file.

```json
{
  "key": "routine:backup",
  "tab": "background",
  "title": "backup failed: volume absent",
  "opened": "2026-11-04T09:00:04Z",
  "fingerprint": "volume absent",
  "pushed": "2026-11-04T09:00:05Z",
  "dismissed": null,
  "closed": null,
  "session": "https://t3.example/thread/1"
}
```

- `tab` is one of `projects`, `ideas`, `background`, `devices`.
- `fingerprint` is what the condition looked like when it opened. A dismissed alert
  stays hidden while the fingerprint matches and reopens, and pushes again, when it
  changes. A flagged routine's is `flagged ` and its report's path, else the `fingerprint`
  its status file wrote (CI health hashes the identities of its problems), else the count.
- An alert counts toward the badges while `closed` and `dismissed` are both null. The
  app icon shows the total; each tab shows its own count.
- Closed alerts older than a week are deleted on the next evaluation.
- Push subscriptions are in `~/.helm/push/dashboard.json`, one per enrolled browser.
- `session` is the fix session a failing job's alert started (ADR 0041): a T3 thread's
  link (or its id when T3 gave no link), or the `~`-shortened log of a headless run. Null
  for every other alert, and in alert files written before it existed.

## Triage ledger

What fix sessions started, one folder per local day at `~/.helm/triage/<YYYY-MM-DD>/`
(ADR 0041). Per session, under the alert key percent-encoded: `<key>.md` is the brief
exactly as sent, `<key>.json` the claim below, and `<key>.log` the output of a headless
run.

```json
{
  "key": "routine:backup",
  "fingerprint": "volume absent",
  "started": "2026-11-04T09:00:06Z",
  "via": "t3",
  "session": "https://t3.example/thread/1"
}
```

- The claim is written before the session starts, with `via` and `session` null, and
  filled in after. A start that fails deletes it, so the next evaluation tries again.
- The ledger is the only count: one session per key per day, three a day in all. An
  alert whose key already has a session today gets that session copied onto it.
- Nothing starts unless `~/.helm/triage/enabled` exists.
