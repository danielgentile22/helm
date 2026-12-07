# Helm Pulse

A Home Screen widget on the phone that answers one question: did anything in helm
break? Green when every routine and service is healthy, red with the failing one's name
when not. It lives in the Helm app (`HelmPulse`) and, until it is retired there, in the
Pidgets app. Tapping it opens the Helm app at the failing card (Links). This file is the
contract the widget is built against. The reasons are in ADR 0044 and ADR 0045.

## Request

```
GET https://<mac>.<tailnet>.ts.net:8643/api/pulse
Authorization: Bearer <token>
```

- The host and port are the dashboard's tailnet door (`HELM_HOSTNAME` and
  `HELM_TAILNET_PORT` in `.env`), the same address the dashboard app on the phone uses.
  The phone must be on the tailnet.
- The path is `/api/pulse`, not `/pulse`: everything outside `/api/` and `/auth/` is
  the page's static files.
- No passkey and no cookie. The bearer is the only credential, and this route takes either
  of two tokens: the pulse token below, for the Pidgets widget, or the Helm app's token,
  for the app's own widget extension, so the phone holds one secret (ADR 0045). The pulse
  token opens this one route and nothing else.

## Getting the token

On the Mac, from the helm repo:

```
python3 dashboard/serve.py --pulse-token            # print the URL and the token
python3 dashboard/serve.py --pulse-token --rotate   # replace the token, then print it
```

The first call makes the token: 32 random bytes, base64url, in `~/.helm/pulse/token`
(mode 0600, never in this repo). Paste the URL and the token into Pidgets once. Rotating
retires the old token at once, with no restart, and the widget then needs the new one.

The Helm app's widget uses the app's own token instead, from `serve.py --app-token`
(`dashboard/README.md`), and sends it the same way. Rotating one token leaves the other
alone.

## Response

`200`, `Content-Type: application/json`, `Cache-Control: no-store`:

```json
{
  "ok": false,
  "checkedAt": "2026-12-07T13:00:00Z",
  "failing": [
    {"name": "backup", "since": "2026-12-07T11:00:00Z", "detail": "failed: 2 problems"}
  ],
  "routines": [
    {"name": "capture", "lastRun": "2026-12-07T12:50:00Z", "ok": true, "state": "pass"},
    {"name": "backup", "lastRun": "2026-12-07T10:58:00Z", "ok": false, "state": "fail"}
  ]
}
```

| Field | Type | Meaning |
|---|---|---|
| `ok` | bool | `true` exactly when `failing` is empty |
| `checkedAt` | string | When the server judged it, ISO 8601 UTC with `Z` |
| `failing` | array | Every condition that is wrong right now, services first, then failed routines, then quiet ones. Empty when healthy |
| `failing[].name` | string | A routine or service name, as in `models.json`. `pulse` if the server could not judge one of the checks |
| `failing[].since` | string | When the alert for it opened (ISO 8601 UTC). Falls back to `checkedAt` when no alert file has caught up yet |
| `failing[].detail` | string | Short and plain: `failed`, `failed: 2 problems`, `has gone quiet`, `is down: not running`, `is down: not loaded` |
| `routines` | array | Every routine in `models.json`, in its order |
| `routines[].name` | string | The routine's name |
| `routines[].lastRun` | string or null | Its last run, ISO 8601 UTC; `null` if it has never written a status |
| `routines[].ok` | bool | `false` when it failed or went quiet |
| `routines[].state` | string | `pass`, `fail`, `quiet`, `paused` or `unknown` (never ran). Added to the proposed contract so the widget can tell paused from healthy |

A name can appear twice in `failing` (a routine that failed and then stopped running).
Show the first.

### What counts as failing

Judged live on each request by the same sources the dashboard's alerts use (ADR 0039):

- **A routine errored:** its last status result is not a pass.
- **A routine missed its schedule:** no run in twice its cadence. A routine that has never
  run is not judged.
- **A service is down:** a `com.helm.*` service (the dashboard, the Doorbook doors) is not
  loaded in launchd or not running.

A paused routine is never failing. CI on pull requests and due ideas are alerts too but
are not read here.

### Errors

| Status | When |
|---|---|
| `401` | Missing or wrong bearer token, or no token made yet. Body `{"error": {"code": "unauthorized", "detail": "..."}}` |
| `403` | Wrong host name for the door |
| no answer | The dashboard (or the Mac, or Tailscale) is down. **The widget must show this as failing too**, for example red with "Helm unreachable". The dashboard cannot report its own death |

## What the widget should do

- Refresh on WidgetKit's schedule (every 15 to 30 minutes is plenty). The read is cheap:
  a `launchctl list` and a few small files.
- Green dot when `ok`. Otherwise red, with `failing[0].name`, and a count if there are more.
- Treat a timeout, a network error or a non-200 as red ("unreachable" or "token
  rejected"), never as green or as the last good answer older than an hour.
- Tap: open the Helm app with a `helm://` link built from the answer (Links, below).

## Links

The Helm app on the phone registers the URL scheme `helm`. A widget, a shortcut or
Safari's address bar can open it with these:

| Link | Opens |
|---|---|
| `helm://` | The app at its first tab, Projects. Works whatever is failing, and with nothing failing |
| `helm://routine/<name>` | The Background tab, scrolled to that routine's card |
| `helm://service/<name>` | The Background tab, scrolled to that service's card |

`<name>` is exactly `failing[].name`: the bare name from `models.json` (`backup`, not
`com.helm.backup`), percent-encoded if it ever holds anything but letters, digits and `-`.
The answer does not say whether a name is a routine or a service, so build the link this
way from `failing[0].name`:

- a name in the same answer's `routines[].name` is a routine: `helm://routine/<name>`;
- `pulse` (a check the server could not judge) is no card: `helm://`;
- any other name is a service, such as `dashboard` or a Doorbook door: `helm://service/<name>`.
- Healthy, unreachable or a rejected token: `helm://`.

The app is forgiving. A routine link to a service's name, or the reverse, still opens that
card, and a name it does not know opens the Background tab, which lists every routine and
service. A link that arrives before sign-in is followed after it.

## Privacy

The payload carries routine and service names, states and times only. No log lines, no
vault text, no paths: a failure's detail is built from fixed words, and a routine's own
result text is passed through only when it is 60 characters or fewer with no slash or
newline.
