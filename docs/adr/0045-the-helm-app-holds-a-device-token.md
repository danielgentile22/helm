# The Helm app holds a device token

A native SwiftUI Helm app is being built for the phone. It cannot use the passkey door
(ADR 0025): a native app signs in with a passkey only through Associated Domains, which
needs an `apple-app-site-association` file served from a public HTTPS domain, and the
dashboard answers only on a tailnet name that Apple's servers cannot fetch. So the app
needs a credential of its own, on the pattern ADR 0044 set for the Pulse widget. Decided
2026-12-07.

## Decision

A fifth reach, `app`, between `token` and `tailnet`. Over the tailnet an `app` row takes a
passkey session cookie or `Authorization: Bearer <app token>`; over loopback it asks
nothing, like every other row. The check lives in `app.authorize` with the others, so no
handler gates itself. A missing or wrong credential is `401` in the one error shape.

The token is 32 random bytes, base64url, in `~/.helm/app/token` (file 0600, directory
0700), never in this repo. `serve.py --app-token` makes it on first ask, and `--rotate`
replaces it. The command never prints the token: it copies two lines to the Mac clipboard
with `pbcopy`, the dashboard's tailnet origin and then the token, and prints the origin,
the token's length and that the text is on the clipboard. The file is read per request,
so a rotation retires the old token at once with no restart. No file means every bearer is
refused. The file handling is one small module, `bearer.py`, shared with the pulse token,
whose behavior is unchanged.

Every row the four tabs use moves to `app`, and no other row:

- reads: `GET /api/health`, `/api/projects`, `/api/projects/<slug>`, `/api/ideas`,
  `/api/background`, `/api/devices`, `/api/alerts`
- writes: `POST /api/projects/refresh`, `/api/ideas`, `/api/ideas/<id>/status`,
  `/api/ideas/<id>/due`, `/api/ideas/<id>/promote`, `/api/ideas/<id>/edit`,
  `/api/routines/<name>/run`, `/pause` and `/resume`, `/api/alerts/<key>/dismiss`

`GET /api/pulse` takes the app token as well as the pulse token. The app's own widget
extension reads Pulse with the app's credential, so the phone holds one secret. The pulse
token stays for the Pidgets widget until that is retired, and it still opens nothing but
`/api/pulse`. The Pulse response is unchanged.

The web push rows (`GET /api/push/key`, `POST /api/push/subscribe` and `/unsubscribe`)
stay `tailnet`, passkey only. They exist so the web page's service worker can register for
Web Push; a native app is notified another way and has no use for them, and a stolen app
token should not be able to subscribe a stranger's endpoint to the owner's alerts.
`POST /api/push/test` stays loopback. `/auth/*` is unchanged.

The desk's two feeds (`GET /api/machine/usage` and `GET /api/t3/threads`, ADR 0042) stay
`tailnet` too. They feed the desk, a web page on a spare phone, not the four tabs, and the
native app does not draw it. The threads feed carries the titles of personal T3 threads, so
a stolen app token should not read it.

A write from a native app carries no `Origin` and no `Sec-Fetch-Site`, so the cross-site
check (ADR 0025) lets it through and the bearer alone judges it. That check is not
loosened for a bearer: a write with a foreign `Origin` is refused whatever it carries, and
a browser cannot attach an `Authorization` header cross-site without a CORS preflight this
server never grants.

`reach_of` still picks the strictest reach among the rows a path matches. Each step up
takes fewer credentials than the one below, except that `token` and `app` each take one
the other refuses. `app` sits above `token`, so a path that ever carried both would refuse
the pulse token rather than let it into an `app` row.

## Considered options

- **A long-lived passkey session cookie.** Rejected: the app cannot run the ceremony that
  mints one (the same Associated Domains problem), and carrying a cookie lifted out of
  Safari would mean a credential that opens the push rows too, with no command to rotate
  it on its own.
- **Associated Domains with a public domain.** Rejected: it needs a domain and a public
  HTTPS host serving the association file, and a relying party id the tailnet page does
  not share, so the web page and the app would hold separate passkeys anyway. It puts a
  public name in front of a machine that is meant to be reachable only on the tailnet.
- **Reuse the pulse token.** Rejected: that token is pasted into a third party widget app
  and opens one read of health. Widening it to every write would turn the smallest key
  into the largest, and Pidgets would hold it.
- **A token per route.** Rejected: the app uses every row of the four tabs, so a token per
  route is many secrets on one phone that are always rotated together. It adds setup and
  buys nothing.

## Consequences

- A stolen app token, on the tailnet, can do what the four tabs do: read projects, ideas,
  routines, devices and alerts, add and change ideas, promote an idea to an issue, run,
  pause and resume routines, and dismiss alerts. It cannot read the desk's feeds, cannot
  subscribe to push, cannot reach a loopback row, and cannot mint a passkey. Rotation is
  one command and needs no restart.
- Over the tailnet a passkey session still opens every `app` row, so the web page is
  unchanged.
- `/auth/me` answers about the passkey session only. The app learns whether its token is
  good from the first `app` row it reads.
- The pulse token can be retired once Pidgets is replaced, by deleting `~/.helm/pulse/token`.
