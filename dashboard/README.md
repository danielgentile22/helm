# dashboard

The four tabs (ADR 0037) and the server behind them: a Python server, its passkey door, and
a Svelte page that reads the routes below and makes the writes ADR 0038 allows. `/desk` is
a fifth view with no tab bar, for a phone kept on beside the Mac (below).

```sh
python3 dashboard/serve.py
```

It builds `dist/` if the sources are newer than the last build, serves the build and
the API on `http://127.0.0.1:8642/`, and opens a browser. `--no-open`, `--no-build`,
`--port` and `--host` are there when you want them, and `HELM_DASHBOARD_PORT` sets the
default port. On a machine where the service is installed, the same command finds helm
already answering, opens the browser and exits.

The server is Python standard library only (ADR 0021). Node is a build time tool and
nothing more.

## Routes

| Method | Path | Returns |
|---|---|---|
| GET | `/api/health` | `{"ok", "now", "reach", "dist_built", "service"}`. The integrity check and `serve.py` both probe it |
| GET | `/api/projects` | every project, from `~/.helm/status/projects.json` (below) |
| GET | `/api/projects/<slug>` | one project with its issue list and open ideas |
| POST | `/api/projects/refresh` | no body. Rereads every project source now, in the background; 202 with `{"refreshing": true}` |
| GET | `/api/ideas?status=` | idea notes, read from the vault per request |
| GET | `/api/background` | every routine and service, assembled per request |
| GET | `/api/fleet` | one row per git repo under `~/Projects`: last commit, CI, what is deployed, issues, branches, dirt and services, assembled per request from files (below) |
| GET | `/api/devices` | device notes with live tailnet presence |
| GET | `/api/machine/usage?since=` | the desk's fast feed: this Mac's CPU, GPU and memory every 2 seconds over the last 5 minutes, or only the points after `since` (below) |
| GET | `/api/t3/threads` | T3 Code's running, waiting and recently finished threads, read through a read-only session (below, ADR 0042) |
| POST | `/api/ideas` | `{title, project?, department?, due?}` adds an idea and commits it in the vault. 201 with `{"idea", "changed"}` |
| POST | `/api/ideas/<id>/status` | `{status: open\|done\|dropped}`. 200 with `{"idea", "changed"}`, 404 for an unknown id |
| POST | `/api/ideas/<id>/due` | `{due: "YYYY-MM-DD"\|null}`. 200 with `{"idea", "changed"}`, 404 for an unknown id |
| POST | `/api/ideas/<id>/edit` | Any of `{title, notes, project}`; a field left out stays, null clears notes or project. 200 with `{"idea", "changed"}`, 409 for a promoted idea. The id never changes |
| POST | `/api/ideas/<id>/promote` | `{repo?, confirm?}` files the idea as an issue in its project's tracker. 200 with `{"idea", "issue", "changed"}`; 409 `{"needs_confirm": true, "repo"}` for a GitHub repo someone else owns until `confirm: true` |
| POST | `/api/routines/<name>/run`, `/pause`, `/resume` | a routine in `models.json` only. 200 with `{"routine", "changed"}`, 409 when the state refuses it |
| GET | `/api/alerts` | `{"alerts", "counts", "total"}`: every open, undismissed alert (shape in `docs/data-shapes.md`), newest first, with a count per tab |
| POST | `/api/alerts/<key>/dismiss` | hides one alert until its fingerprint changes. 200 with `{"alert", "changed"}`, 404 for an unknown key. A key with `#` in it is sent encoded |
| GET | `/api/push/key` | `{"key"}`, the VAPID public key the browser subscribes with |
| POST | `/api/push/subscribe` | the browser's `PushSubscription.toJSON()`. 200 with `{"changed"}`; the same endpoint twice keeps one row |
| POST | `/api/push/unsubscribe` | `{endpoint}`. 200 with `{"changed"}` |
| GET | `/api/pulse` | whether every routine and service is healthy, for a widget. **token**: the pulse token or the app token (`docs/pulse.md`) |
| GET | `/api/money` | the owner's Copilot Money balances from the money routine's last good fetch, for a Money widget. **money**: the money token or the app token (`docs/money.md`) |
| POST | `/api/push/test` | **loopback only**. Sends "Test notification from helm" to every subscription and answers `{"sent", "removed", "failed"}` |
| GET | `/*` | `dist/`, with `index.html` for any path without a dot. **open**, so a phone with no session can load the page |
| POST | `/auth/register/options`, `/auth/register/verify` | the passkey enrollment ceremony, gated by the one shot token from `serve.py --enroll` |
| POST | `/auth/login/options`, `/auth/login/verify` | the sign in ceremony; a good assertion sets the `otto_session` cookie |
| POST | `/auth/logout` | drops the session |
| GET | `/auth/me` | `{"via", "authenticated", "enrolled"}` |

`/sw.js` is the service worker: it shows an alert's push, sets the app icon's badge to the
push's count, and opens the app at the alert's tab when the notification is tapped. It caches
nothing.

Errors are one shape everywhere: `{"error": {"code", "detail"}}`. The routes of the
retired interface are in git history. Every `/api` row is free on loopback. Over the
tailnet each has one of four reaches (ADR 0016, ADR 0038, ADR 0044, ADR 0045, ADR 0046):

| Reach | Over the tailnet it takes | Rows |
|---|---|---|
| `app` | a passkey session, or `Authorization: Bearer` with the app token | every row above that the four tabs use: `/api/health`, the projects, ideas, routines and alerts rows, `/api/background`, `/api/fleet` and `/api/devices` |
| `tailnet` | a passkey session only | the desk's feeds, `/api/machine/usage` and `/api/t3/threads`, which the native app does not use, and `/api/push/key`, `/api/push/subscribe`, `/api/push/unsubscribe`, which exist for the web page's service worker |
| `token` | `Authorization: Bearer` with the pulse token or the app token, no session | `/api/pulse` |
| `money` | `Authorization: Bearer` with the money token or the app token, no session | `/api/money` |

`/api/push/test` is loopback only, and the page and `/auth/*` are open.

### The writes

- **Ideas** go through `runner/producers/idea_edit.py` in process, under the vault write
  lock. Each write that changes a note is one vault commit with a fixed subject (`Add an
  idea`, `Mark an idea done`, `Drop an idea`, `Reopen an idea`, `Change an idea's due
  date`), never the idea's text; a commit that fails puts the note back as it was. A
  title is 1 to 200 characters on one line, a project is a project note's title, a due
  date is ISO. Setting what is already set writes nothing and answers `changed: false`.
  A promoted idea is 409.
- **Promotion** goes through `idea_edit.promote` under the same lock. The idea must be open
  and belong to a project whose tracker is `github` or `scratch`; `none`, or an idea that is
  not open, is 409. A GitHub project with several GitHub repos needs `repo`. The issue is
  filed first (`gh issue create`, or a numbered file in `<workspace>/.scratch/ideas/issues/`),
  then `issue:` and `status: promoted` are written and committed as `Promote an idea`.
  When the repo's owner is not the `gh` user (asked once per process), the answer is 409
  with `needs_confirm` and nothing is filed until the page sends `confirm: true` (ADR 0038).
  A promoted idea answers its issue again with `changed: false`. A tracker that fails is
  502 and writes nothing. When the issue is filed but the vault commit fails, the answer
  is 500 with `issue` beside the error, the note keeps `issue:`, and promoting again
  commits that issue without filing another.
- **Routines** go through `server/control.py`. Run is `launchctl kickstart`, refused with
  409 while the routine is paused, running or not loaded. Pause boots the job out, then
  moves its plist from `~/Library/LaunchAgents/` to `~/.helm/disabled/`; resume moves it
  back and bootstraps it. Both read both places every time, so a repeat or a retry after
  an interruption finishes the job, and pause refuses a routine that is running right
  now. `install-routines.sh` leaves a paused routine paused. Services have no write rows.
- Log lines never carry an idea's id (it is made from the title) or any request body.

### Notifications

An alert (ADR 0039) pushes once to every enrolled browser, puts its count on its tab and on
the header, and sets the number on the app icon. `runner/alerts.py` decides what is open;
`scripts/push.mjs` sends, with the VAPID keys it made once in `~/.helm/push/vapid.json`.
Subscriptions are in `~/.helm/push/dashboard.json`. A push carries only `{title, tab,
count}`, so no idea text or log line ever passes through Apple. Set `HELM_PUSH_SUBJECT` in
`.env` to a `mailto:` you own; the placeholder works for testing.

To turn them on for the iPhone:

1. Open the tailnet address in Safari and sign in with the passkey.
2. Tap Share, then Add to Home Screen. iOS delivers Web Push to home screen apps only.
3. Open helm from the home screen icon, sign in again if asked, tap the bell in the
   header, then Turn on notifications, and allow them when iOS asks.
4. On the Mac, `curl -X POST 127.0.0.1:8642/api/push/test` should answer `"sent": 1` and the phone shows "Test
   notification from helm".

The bell asks for permission only on a tap, which iOS requires. In Safari outside the home
screen app it explains step 2 instead.

## The tabs' JSON

The contract the interface is built against. Times are ISO 8601 with an offset, and the
reader subtracts (ADR 0020). Fields beyond the ones named here may be added; none named
here will change meaning.

### Projects

`GET /api/projects` reads the file capture writes every 30 minutes and calls nothing, so a
page load never reaches GitHub (ADR 0037). `refreshing` is true while the server is
rereading the project sources, after a promotion or `POST /api/projects/refresh`, and the
page asks again every two seconds until it is false. A promotion rereads only the tracker
it wrote to: `projects` for a scratch tracker, `github` for a GitHub one.

```json
{
  "produced": "2026-11-04T08:00:00-05:00",
  "error": "github: network: gh pr list -R example/keel: ...",
  "refreshing": false,
  "projects": [{
    "slug": "keel",
    "title": "Keel",
    "note": "Atlas/Projects/Keel.md",
    "status": "active",
    "pinned": true,
    "tracker": "github",
    "pull_requests_scope": "all",
    "repos": [{"name": "keel", "path": "~/Projects/keel", "github": "example/keel"}],
    "issues": {"open": 2, "by_status": {"ready-for-agent": 1, "open": 1}},
    "pull_requests": [{"repo": "keel", "number": 7, "title": "Export leads as CSV",
                       "url": "https://github.com/example/keel/pull/7", "draft": false,
                       "ci": "pass", "author": "jordan", "branch": "lead-export"}],
    "branches": [{"repo": "keel", "name": "lead-export", "ahead": 2, "at": "2026-11-03T10:00:00+00:00"}],
    "last_commit": {"at": "2026-11-03T10:00:00+00:00", "repo": "keel", "subject": "Export leads"},
    "ideas_open": 1,
    "problems": []
  }]
}
```

- `error` is null when every capture source behind the file is succeeding. Otherwise it
  names each failing one and why, and the rows are that source's last good ones. Before
  capture has ever run, `projects` is empty and `error` says so.
- Order: pinned first, then the newest commit or branch, then the title.
- `note` is null for a folder under `~/Projects` that no project note names, so drift
  shows. Its `status` is null too. Notes with `status: archived` are left out, and so is
  the folder they name.
- `tracker` is `github`, `scratch` or `none`. `issues` is null for `none`, and for a
  GitHub tracker that GitHub has not answered for yet: unknown, never zero. With
  `scratch`, `by_status` counts the `Status:` lines of the open files (a file with none
  counts as `open`); with `github`, the first triage label, else `open`. GitHub's list
  is capped at 50.
- `ci` is `pass`, `fail`, `pending` or `none`: any failed check is a fail, then any
  unfinished one is pending.
- With `pull_requests_scope: "mine"`, `pull_requests` holds only the GitHub user's own,
  and `branches` only those whose last commit carries the repo's `git config
  user.email`.
- `branches` are local branches not merged into the default branch. `last_commit` is the
  newest on any local branch of any of the project's repos.
- `problems` names note fields this could not use, and what it read instead.

`GET /api/projects/<slug>` is one entry with `produced` and `error` beside it, plus:

```json
{
  "issues_list": [{"id": "importer/01", "title": "Stream large PGN files", "status": "ready-for-agent",
                   "url": null, "path": "~/Projects/compiler/.scratch/importer/issues/01-stream.md",
                   "repo": "importer", "updated": "2026-11-02T10:00:00-05:00"}],
  "ideas": ["the open ideas for this project, each an idea record as below"]
}
```

A scratch issue's `id` is `<effort>/<number>`, its `repo` the file's `Repo:` line; a
GitHub issue's is `<repo>#<number>` with a `url`. `ideas` and `ideas_open` are read from
the vault at request time. An unknown slug is 404.

### Ideas

`GET /api/ideas?status=open|done|dropped|promoted|all`, `open` when absent, anything else
400. Read from the vault per request through `idea_edit.parse_idea`.

```json
{
  "ideas": [{"id": "2026-11-01-book-the-lisbon-flights", "path": "Atlas/Ideas/2026-11-01-book-the-lisbon-flights.md",
             "title": "Book the Lisbon flights", "created": "2026-11-01", "status": "open",
             "department": "Life", "project": null, "due": "2026-11-15", "issue": null}],
  "errors": ["Atlas/Ideas/2026-11-02-x.md: unknown status 'someday', want one of open, done, dropped, promoted"]
}
```

Soonest due first, undated after, newest first within each. A note that does not parse is
named in `errors` and the rest are still listed.

### Background

`GET /api/background` assembles the routine record of `docs/data-shapes.md` per request
from `models.json`, `launchctl list`, `~/.helm/disabled/`, `~/.helm/status/<name>.json` and
`~/.helm/logs/`.

```json
{
  "routines": [{
    "name": "backup", "kind": "routine", "schedule": "daily 09:00 and on mount",
    "model": null, "effort": null, "why": "...",
    "label": "com.helm.backup", "loaded": true, "running": false, "last_exit": 0,
    "paused": false,
    "last_run": "2026-11-03T14:00:05+00:00",
    "result": "fail", "result_text": "volume absent", "failures": null,
    "last_success": "2026-10-25T16:30:51+00:00",
    "next_run": "2026-11-04T09:00:00-05:00",
    "log_tail": ["..."], "log_updated": "2026-11-03T14:00:05+00:00"
  }],
  "services": [{
    "name": "dashboard", "kind": "service", "why": "...", "listed": true,
    "label": "com.helm.dashboard", "loaded": true, "running": true, "last_exit": -15,
    "log_tail": ["..."], "log_updated": "2026-11-04T07:50:00+00:00"
  }]
}
```

- `result` is `paused` when the plist is in `~/.helm/disabled/`, else `pass` for a status
  file that says `pass`, `ok`, `fresh` or `away`, `unknown` with no status file, and `fail` for
  anything else. `result_text` is what the file said.
- `last_run` reads `last_run`, or backup's `ran`. `last_success` reads the file's own
  (backup's epoch seconds become ISO), else `last_run` when that run passed.
- `next_run` is null while paused. `log_tail` is the last 40 lines of whichever of
  `com.helm.<name>.err` and `.out` was written last.
- Services are the `services` in `models.json` (`listed: true`) and any other loaded
  `com.helm.*` job (`listed: false`).

### Fleet

`/fleet` is a view under the Projects tab, linked from the line under the project list: one
row per git repo under `~/Projects`, worst first. `GET /api/fleet` reads six files per
request and calls nothing, so a slow Fly or GitHub never holds up a page load: capture's
`repos`, `deploys` and `issues` caches in `~/.helm/status/sources/`, and the `ci-health`,
`branch-hygiene` and `service-health` routines' status files. `server/fleet.py` assembles
it as a function of those six, each null when its file is absent.

```json
{
  "sources": {"repos": {"produced": "2026-11-04T08:00:00-05:00", "attempted": "...", "ok": true,
                        "reason": null, "count": 21, "cadence_s": 1800},
              "deploys": {"...": "the same envelope"}, "issues": null},
  "inputs": {"ci-health": {"last_run": "2026-11-04T06:00:00Z", "result": "flagged"},
             "branch-hygiene": null, "service-health": {"last_run": "...", "result": "pass"}},
  "repos": [{
    "name": "compiler/importer", "path": "~/Projects/compiler/repos/importer",
    "remote": "example/compiler-importer", "tone": "bad",
    "commit": {"sha": "<40 hex>", "short": "a1b2c3d", "subject": "Stream large PGN files",
               "at": "2026-11-03T10:00:00+00:00", "default_branch": "main", "branch": "main",
               "head_elsewhere": false},
    "ci": {"state": "failing", "lines": ["compiler-importer: CI failed on main 2 hours ago"]},
    "deploys": [{"kind": "fly", "target": "compiler-api", "name": null, "version": "31",
                 "at": "2026-11-02T12:00:00Z", "revision": null, "behind": 4, "approximate": true,
                 "error": null}],
    "issues": 3,
    "branches": {"unmerged": [{"branch": "stream-pgn", "age_days": 4, "ahead": 2,
                               "subject": "Stream", "worktree": null}],
                 "worktrees": [{"path": "~/.t3/worktrees/compiler/t3-3c4d", "branch": "keel-port",
                                "reason": "dirty"}]},
    "dirty": 0,
    "services": [{"name": "compiler-api", "kind": "keep-alive", "state": "down", "healthy": false,
                  "restarts_1h": 4, "health": {"ok": false, "status": null, "ms": null,
                                               "error": "connection refused"}}]
  }],
  "other_services": [{"name": "dashboard", "...": "a service whose repo is null or names no row"}]
}
```

- Rows come from the repos source, never a list in code: each repo folder, and each
  workspace member as `<workspace>/<member>`. A folder with no git is left out.
- `tone` is `bad` for failing CI or a service that is not `up` or `idle`, `warn` for an
  account-blocked CI, a dirty tree, a deploy behind main or in error, an unmerged branch or
  a worktree kept for its work (`unmerged` or `dirty`), else `ok`. Order is `bad`, `warn`,
  `ok`, then the name.
- `commit` is the newest commit on the default branch: the checkout's own when it is on
  that branch (it may be ahead of origin), else the branch's tip. `head_elsewhere` says
  the checkout is on another branch or detached, and `branch` names it.
- `ci.state` joins `ci-health`'s `problems` on the repo half of the `owner/name` remote,
  ignoring case. `failing` when a line starts with that name; `account-blocked` when the
  `account:` line names it and nothing else does; `ok` when the repo has a workflow file and
  no line; `unknown` without a status file, after a run that could not read the account,
  for a remote that is not GitHub, or with no workflow. `lines` holds the matching lines.
- `deploys` is the deploys source's list for the row, empty when it has no target.
  `behind` counts default branch commits that are not live; `approximate` means it was
  counted by commit time after the release because the image carried no git sha.
- `issues` is GitHub's open issue count, null when unknown or the repo has issues off.
- `branches` is null until `branch-hygiene` has reported the repo, so unknown is never
  shown as none. `dirty` is the repos source's porcelain count.
- `services` are the `service-health` services whose `repo` is the row's name, without
  their health URL.

### Devices

`GET /api/devices` reads every `type: device` note in Atlas and joins it to
`tailscale status --json` on the note's `tailnet` host name. The tailnet answer is asked
with a 3 second limit and kept for 30 seconds.

```json
{
  "devices": [{
    "slug": "studio-desk-mac", "title": "Studio desk Mac", "kind": "desktop",
    "status": "in service", "role": "always-on host for helm and T3 Code", "t3": "host",
    "tailnet": "studio-desk", "specs": {"chip": "M5 Max", "memory": "64 GB"},
    "purchased": "2026-09-23", "warranty_until": "2029-09-23",
    "path": "Atlas/Life/Devices/Studio desk Mac.md",
    "presence": {"online": true, "last_seen": null},
    "problems": []
  }],
  "tailnet_error": null
}
```

- `presence` is null when the note has no `tailnet`, and for every device when the
  tailnet could not be asked, with `tailnet_error` saying why. A name the tailnet does
  not know is `{"online": false, "last_seen": null}`.
- A value outside its set is kept as written and named in `problems`; a malformed date,
  or a `specs` that is not a map, reads as null. One bad note never fails the route.
- Sorted in service first, then ordered, spare, retired, sold, then by title.

### Desk

`/desk` is the page a spare phone shows all day beside the Mac: this Mac's CPU, GPU and
memory over the last five minutes, T3 Code's threads, and the open alert count in a
corner. It has no tab bar and its own manifest (`/desk.webmanifest`, start URL `/desk`).
iOS keeps the manifest a page loaded with, so a helm icon opens `/`: the Devices tab has an
Open desk view button, and a home screen app that last showed the desk reopens it on launch.
Holding a finger on the desk for a second goes back to helm and clears that. It reads two
routes.

`GET /api/machine/usage` starts a sampler on its first request that reads every 2
seconds and stops itself after 90 seconds with no request, so a closed desk costs nothing.
Points are kept in memory, 150 at most, oldest first. The page sends the newest `at` it
holds as `since` and gets only what is newer.

```json
{
  "interval_s": 2.0, "window_s": 300.0, "memory_total": 68719476736,
  "points": [{"at": "2026-11-16T14:30:02.120Z", "cpu": 0.41, "gpu": 0.08, "memory": 0.62}]
}
```

- `cpu` and `gpu` are shares busy from 0 to 1, `memory` the share of memory in use the
  way Activity Monitor counts it. Any is null when its probe failed, drawn as a gap.

`GET /api/t3/threads` asks T3 through a read-only MCP session (ADR 0042, ADR 0043), cached
for 4 seconds. It never fails: a T3 that cannot be read is a `state` with empty lists.

```json
{
  "state": "ok", "detail": null, "checked": "2026-11-16T14:30:04Z",
  "running": [{"id": "thr-1", "title": "Tune the Keel parser", "project": "Keel", "status": "running",
               "started": "2026-11-16T14:12:40.000Z", "updated": "2026-11-16T14:30:01.000Z",
               "created": "2026-11-16T14:12:39.000Z", "background": false}],
  "waiting": [{"id": "thr-2", "title": "Book the Lisbon flights", "project": "Life", "status": "waiting",
               "started": "2026-11-16T14:20:00.000Z", "updated": "2026-11-16T14:28:10.000Z",
               "created": "2026-11-16T14:19:58.000Z", "background": false}],
  "finished": [{"id": "thr-3", "title": "Compiler release notes", "project": "Compiler", "status": "completed",
                "outcome": "done", "finished": "2026-11-16T13:58:00.000Z", "updated": "2026-11-16T13:58:00.000Z",
                "created": "2026-11-16T13:40:00.000Z", "started": null, "background": false}]
}
```

- `state` is `ok`, `not_running` (no runtime file, or its process is gone), `unreachable`
  (the server did not answer) or `error`, with `detail` saying why in words that name no
  thread.
- `running` holds T3's `preparing`, `queued`, `starting` and `running` threads, longest
  running first; `waiting` holds `waiting` ones (an approval or an answer the owner owes).
  `started` is when the current run started, null when T3 would not say.
- `running` also holds a thread whose run completed in the last 12 hours but that T3 still
  shows as Working, because the run ended waiting on background work (a task passed to
  `t3_background_wait`, or a background subagent). It has `background: true`, `status`
  `completed`, and `started` set to when the wait began. The desk finds it in the run's
  last 12 timeline items, read once per run and only for a top-level thread (ADR 0043).
- `finished` is the last 8 that ended, newest first. `outcome` is `done` (completed),
  `failed`, or `stopped` (interrupted or cancelled). `finished` is T3's `updatedAt`.
- Top-level threads only; a delegated child is counted in its parent's work, not listed.
  Titles are personal: they are in this answer and never in a log line.

## The two doors

Every socket binds to loopback. On the Mac, `http://127.0.0.1:8642/` is the dashboard
and nothing is asked. With a tailnet name configured the same process opens a second
loopback listener on `HELM_TAILNET_LOCAL_PORT`, and that listener is the tailnet door:
`tailscale serve` proxies to it, and every `/api` request through it needs a session a
passkey assertion minted (ADR 0016, ADR 0025), or a bearer token on the rows that take one
(above). The door is a fact of the socket, never of a header a client chose.

```sh
# .env
HELM_HOSTNAME=<this-mac>.<tailnet>.ts.net
HELM_TAILNET_PORT=8643          # the HTTPS port on the tailnet
HELM_TAILNET_LOCAL_PORT=8644    # the loopback port behind it; nothing else dials this

tailscale serve --bg --https=8643 http://127.0.0.1:8644
launchctl kickstart -k gui/$(id -u)/com.helm.dashboard
```

The page signs in with the passkey when a read or a write answers 401. To add a device, run
`serve.py --enroll` and open the link it prints on that device: `/enroll?token=…` makes the
passkey there (Face ID, Touch ID or the passcode) and lands signed in. The link works once, for
ten minutes. A passkey that already synced to the device through iCloud Keychain needs no
enrolling: sign in with it. Passkeys and sessions live under `~/.helm/dashboard-auth/`.

### The Helm app's token

The native Helm app cannot use the passkey door, so it sends a device token on every
request instead (ADR 0045):

```sh
python3 dashboard/serve.py --app-token            # make it on first ask, copy the setup text
python3 dashboard/serve.py --app-token --rotate   # replace it; the old one is refused at once
```

The token is 32 random bytes, base64url (43 characters), in `~/.helm/app/token` (file
0600, directory 0700). The command never prints it. It copies two lines to the clipboard
with `pbcopy`, the tailnet origin (`https://<this-mac>.<tailnet>.ts.net:8643`, no trailing
slash) and then the token, and prints the origin, the token's length and that the text is
on the clipboard. Paste it into the app once. If `pbcopy` fails it exits nonzero, but the token
is saved: fix clipboard access and run it again without `--rotate`. The server reads the file per request, so a
rotation needs no restart.

The app sends `Authorization: Bearer <token>` on every `app` row, on `/api/pulse` and on
`/api/money` (ADR 0049). A
missing or wrong token is `401` with `{"error": {"code": "unauthorized", "detail"}}`. The
token opens neither desk feed (`/api/machine/usage`, `/api/t3/threads`) and no push row
(401), and no loopback row (403). The app sends no `Origin`, which the cross-site check
lets through; a write that does carry a foreign `Origin` is refused whatever credential it
holds. `/auth/me` reports the passkey session only, so the app
checks its token by reading `/api/health`.

`authorize` is the first statement of dispatch. It checks the peer (127.0.0.1 or `::1`)
and the Host header (a loopback name, or the tailnet name on the tailnet listener), so a
page on another site cannot rebind a hostname to 127.0.0.1 and read the API as its own
origin. A write whose `Origin` is not this server's, or that arrives marked
`Sec-Fetch-Site: cross-site`, is refused in the same gate.

## The service

`com.helm.dashboard` is a launchd agent that runs `dashboard/serve.py --no-open` at
login and restarts it whenever it exits. It is installed and removed with the routines:

```sh
runner/install-routines.sh                              # routines and the service
runner/install-routines.sh --uninstall                  # remove all of them
launchctl kickstart -k gui/$(id -u)/com.helm.dashboard  # restart it now
tail -f ~/.helm/logs/com.helm.dashboard.err              # why it is unhappy
```

`serve.py` probes `/api/health` before binding, so two copies never fight over the port.
The daily integrity check runs `runner/checks/check_service.py`, which reports an agent
that is loaded with nothing answering.

## Development

```sh
python3 dashboard/serve.py --no-open     # the API and the last build, on 8642
npm run dev                              # vite on 5173, proxying /api to 8642
npm run check                            # svelte-check
```

`dist/` is built on demand and never committed. `serve.py` rebuilds it when anything
under `src/`, `index.html`, `public/`, `package.json` or `vite.config.ts` is newer than
`dist/.built`. `npm run build` runs `scripts/check.sh --fast --part dashboard` first and
builds nothing when a check fails, so `serve.py` keeps serving the last good `dist/`.

## Files

| Path | What it is |
|---|---|
| `serve.py` | the launcher: probe the port, build if stale, then serve |
| `server/app.py` | request and response types, `authorize`, `dispatch`, the HTTP handler |
| `server/routes.py` | the route table and its handlers |
| `server/background.py`, `server/devices.py`, `server/fleet.py` | the Background, Devices and fleet records, as functions of what they are handed |
| `server/machine.py` | everything asked of or told to the machine: `launchctl list`, `tailscale status`, the `launchctl` writes and where `LaunchAgents` is. Tests replace all of it |
| `server/pulse.py`, `server/t3.py` | the desk's two feeds: usage every 2 seconds while someone is looking, and T3's threads through a read-only session |
| `server/control.py` | run now, pause and resume a routine, convergent from any state between the two |
| `server/auth.py`, `server/passkey.py` | the passkey rows, and WebAuthn verification (ES256 on P-256) in the standard library |
| `server/bearer.py`, `server/app_token.py`, `server/helm_pulse.py`, `server/money.py` | a bearer token in a file under `~/.helm`, the Helm app's token, Helm Pulse with its token, and the Money widget's balances with theirs |
| `server/test_*.py` | `python3 -m unittest discover -s dashboard/server -p 'test_*.py'` |
| `src/App.svelte`, `src/app.css` | the shell: header, the tab rail or tab bar, the colour tokens |
| `src/lib/` | `api.ts` (the contract above as types, one `fetchJson`), `route.svelte.ts` (the URL is the state), `poll.svelte.ts` (each open tab refetches every 60 seconds and on focus), `auth.ts` (the sign in ceremony), `ideas.svelte.ts` (an idea list's writes, drawn before the server answers, with undo), `time.ts` |
| `src/desk/` | the `/desk` view: the three meters, the thread board, the burn-in drift, the wake lock |
| `src/tabs/` | one component per tab, plus the project, routine, device and idea cards |
| `src/ui/` | the small parts: dot, pill, badge, icons, load states, the capture box, the toast |
| `public/` | the app mark, its PNG sizes (`npm run icons`), and the manifest Chrome installs |
