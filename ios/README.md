# Helm for iPhone and iPad

A native SwiftUI app for helm's dashboard. It is universal: on iPad it runs in all four
orientations and in Split View, Slide Over and Stage Manager windows, with the phone's
layout at every size for now. It shows the same four tabs as the web page
(Projects, Ideas, Background and Devices) and makes the same writes, and it adds a Home
Screen and Lock Screen widget, Helm Pulse, that turns red when a routine or service breaks.
It is a client of the engine in this repo: it only reads and writes the dashboard server's
JSON (`dashboard/README.md`, `dashboard/server/routes.py`, `docs/pulse.md`) and never changes
the server (ADR 0047).

## Sign in

The app signs in with helm's app token (ADR 0045), over the tailnet.

1. On the Mac, in the helm repo, run `python3 dashboard/serve.py --app-token`. It copies two
   lines to the clipboard: the dashboard's tailnet address, then the token. It never prints
   the token. Add `--rotate` to replace a token; the old one stops working at once.
2. Get the two lines to the phone (Universal Clipboard works) and paste them into the sign-in
   screen. The app checks them with `GET /api/health` and keeps them in the keychain.

The phone has to be on the tailnet. If the token is rotated, the app asks for the new setup
text and keeps the address. Settings has Replace token and Sign out.

## Links

The app opens `helm://` links, from the widget or typed anywhere:

| Link | Opens |
|---|---|
| `helm://` | Projects |
| `helm://projects`, `helm://ideas`, `helm://background`, `helm://devices` | That tab |
| `helm://routine/<name>` | That routine's card on Background |
| `helm://service/<name>` | That service's card on Background |
| `helm://copilot` | Forwards to the Copilot Money app (the Money widget's tap) |

Names are percent-encoded. A card name that is not found just opens Background.

## The Pulse widget

Long-press the Home Screen, tap Edit, then Add Widget, find Helm and add Helm Pulse (any size: Small, Medium, Large, Extra Large, or the iPad's wide
Extra Large). Medium has its own two-column face (the state on the left, the failing names and
the time on the right), drawn bigger for the iPad's wide size; Large and Extra Large draw the
small face about 1.75 times, in bigger serif type, with the names one per line. iPad's Small
takes a compact version so the failing state fits.
For the Lock Screen, customize the Lock Screen and add the round Helm Pulse.

It is drawn in the Atlas look of the Pidgets widgets: a Didone serif for the state, tracked
mono caps for labels, a hairline under the header, the Ink palette in dark mode and Paper in
light. State is carried by words, never by colour alone, so tinted and clear Home Screens read
the same.

- **All good** (OK): helm answered just now and nothing is failing.
- **Failing**: how many fail, as a large numeral, with their names. The other red states
  (STALE, UNREACHABLE, TOKEN, ERROR, LOCKED) say so in the header with one serif line. When
  helm did not answer, the footer shows what it saw last if that was under an hour ago.
- **Signed out**: the app is not signed in yet.

It refreshes about every 15 minutes with the app's own token. Tapping it opens Helm, or the
failing routine or service.

## The Money widget

Long-press the Home Screen, tap Edit, then Add Widget, find Helm and add Helm Money (any size:
Small, Medium, Large, Extra Large, or the iPad's wide Extra Large). It needs no setup: it sends the app token from the same keychain item as Pulse to
`/api/money` (`docs/money.md`, ADR 0049). Long-press it and choose Edit Widget to pick up to three
accounts (offered by name and the last four digits) and a period, One week or One month.

- **No accounts chosen**: the net total of every account, assets minus liabilities, as NET.
- **One account**: its balance as Copilot signs it; a credit card or loan is marked OWED.
- **Two or three**: the small widget shows their net; the medium one shows a row for each.
- **Large and Extra Large** draw the small face (one figure, its sparkline resting on the
  footer) or a row per account (name and balance over its own sparkline) about 1.7 times
  (`ScaledFace` in `WidgetUI/WidgetScale.swift`), so labels stay near Pidgets' sizes; the iPad's
  wide Extra Large draws the medium face bigger.
- **iPad's Small and Medium** are smaller than the iPhone's: headers fall back to shorter titles
  instead of truncating, and Medium's rows go to one line (name, OWED, sparkline, balance).

Below the balance in the Didone serif are the change and percent over the period, a sparkline,
and "AS OF h:mm". When something is off the footer says so: STALE (the last good fetch is over
two hours old, or helm's last run failed), TOKEN REJECTED, NO HELM, HELM ERROR or LOCKED. Every
failure keeps the last good answer of this sign-in and shows it with that word instead of
blanking. It refreshes about every 30 minutes, the money routine's pace.

A tap opens Copilot Money. A widget tap always launches its own app, so the widget's link is
`helm://copilot` and Helm forwards it to Copilot's universal link `https://copilot.money/`
(the App Store page when Copilot is not installed), signed in or not. Signed out, with the token
rejected or the keychain unreadable, the tap opens Helm instead, where that is fixed.

- **The widget kind `HelmMoney` never changes once shipped**, like `HelmPulse`.
- An account's `id` is stored in the widget's configuration and never displayed.
- The last good answer lives in the extension's own defaults, keyed to the sign-in ID; signing
  out forgets it. The gallery shows fictional balances (the demo cast) until the app signs in.
- Shots from the real views: add `TEST_RUNNER_MONEY_SHOTS=<folder>` to the test command
  (`MoneyShotTests`, fictional accounts).

## Signing setup

No team, bundle id or App Store record is written in this folder. Two ignored files hold
them:

- `ios/Local.xcconfig` (copy `Local.xcconfig.example`) sets `DEVELOPMENT_TEAM` and
  `HELM_BUNDLE_PREFIX`. `Config/Base.xcconfig` includes it, so the bundle ids are
  `<prefix>.helm` and `<prefix>.helm.widgets`, and both targets share the keychain group
  `<team>.<prefix>.helm.shared`. Simulator builds work without it, under the placeholder
  prefix `org.example`.
- Shipping credentials live outside the repo, shared by every iOS app on the Mac:
  `~/.appstoreconnect/asc.env` (the App Store Connect API key) and
  `~/.appstoreconnect/signing.env` (the signing keychain, its password and the
  certificate's SHA-1). Nothing in helm reads `ios/.env` any more.

The keychain group reaches the code through each target's Info.plist
(`HelmKeychainGroup`, `HelmKeychainService`), filled from the same build settings as the
entitlements.

## Build and test

`project.yml` is the source. `Helm.xcodeproj` is generated by XcodeGen and never committed
(it is ignored), so every build path runs `xcodegen generate` first: the check stage and the
ship do it themselves, and by hand it is the first command. The usual way, from the helm
root, is the iOS part of the one check, which runs the shared check stage
(`~/Projects/skills/scripts/ios/check.sh`) with the settings in `ios/ios.conf`: xcodegen, then
build-for-testing and the tests on the pinned simulator (iPhone 18 Pro Max, iOS 27.2):

```bash
scripts/check.sh --part ios          # --fast skips UI test targets
```

By hand, from `ios/`:

```bash
xcodegen generate
xcodebuild -project Helm.xcodeproj -scheme Helm \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max,OS=27.2' -derivedDataPath build/dd test
```

`build` in place of `test` builds. For the write tests, start a demo server and prefix the
test command with `TEST_RUNNER_HELM_DEMO_URL=http://127.0.0.1:8771`:

```bash
HELM_HOSTNAME= HELM_VAULT_ROOT=<copy of demo-vault> HELM_STATE=<tmp> \
  python3 dashboard/serve.py --port 8771 --no-open --no-build
```

The vault copy must be a git repo (`git init` and one commit) for idea writes, and the
alert test needs `ci:keel#7` seeded in the state folder with `runner/alerts.py` `write`.

Screenshots, against a loopback demo server with a dummy token (the real token is never
loaded): `HELM_DEBUG_URL=http://127.0.0.1:8771 scripts/sim-shot.sh out.png -tab background`.
`OPEN_URL=helm://routine/<name>` opens a link after launch. Widget shots from the real views:
add `TEST_RUNNER_PULSE_SHOTS=<folder>` to the test command (`PulseShotTests`, fictional names), or
`TEST_RUNNER_ALL_SHOTS=<folder>` with `-only-testing:HelmTests/AllSizesShotTests` for Money and
Pulse at every size on iPhone and iPad canvases, dark and light.
Icon: `swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset` writes the
default icon and its Dark (the amber H on a transparent background) and Tinted (the H in
grayscale on a transparent background, which iOS tints) Home Screen variants.

## Shipping

`scripts/testflight.sh` is a thin wrapper over the shared ship
(`~/Projects/skills/scripts/ios/ship.sh`, documented in its `ADOPTION.md`), configured by
`ios/ios.conf`. It ships only from `main` with `ios/` clean and pushed, runs
`scripts/check.sh --part ios` first and stops on a failure, archives with the build number
set to the UTC time to the second (never committed), exports with the App Store profiles
"Helm App Store" and "Helm Widgets App Store", uploads, records the upload in
`~/.helm/shipped/<bundle id>.jsonl`, keeps the archive where Xcode's Organizer finds it,
waits for processing, sets the What to Test notes from the commits since the last upload, and
tags the commit `ios-v<version>+<build>`. The `$(NAME)` tokens in
`Config/ExportOptions.template.plist` are filled at ship time from the build settings
(`Local.xcconfig`) and `signing.env`; the filled copy stays in `build/ios-ship/`.

```bash
scripts/testflight.sh --dry-run    # checks the checkout, credentials, version, profiles; builds nothing
scripts/testflight.sh --no-upload  # check, archive and export only (build/ios-ship/main/export/)
scripts/testflight.sh              # the real upload
```

The marketing version is `MARKETING_VERSION` in `project.yml`, changed with
`~/Projects/skills/scripts/ios/version.sh bump patch|minor|major`. A shipped version can not
ship again lower.

A new target or bundle id needs its profile: add it to the template, then
`~/Projects/skills/scripts/ios/app-store-profile.py --all --export-options
Config/ExportOptions.template.plist --bundle-prefix "$(sed -n 's/^HELM_BUNDLE_PREFIX *= *//p' Local.xcconfig)"`.

Before the first upload, make the App Store Connect app record for `<prefix>.helm` by hand
(the API cannot create one; the ship finds it by bundle id), and make the TestFlight internal
group. Its name stays out of the repo, so `ios.conf` sets no `testflight-group`: let the
group take every build automatically. Add its tester with `POST /v1/betaTesters` (email plus
the group in `betaGroups`): linking an existing tester to a new app's group with
`POST /v1/betaGroups/<id>/relationships/betaTesters` is refused with a 409.

## How it is built

- `project.yml`: the XcodeGen spec. `App/Info.plist` and `Widgets/Info.plist` are kept by
  hand and preprocessed: local-network plain HTTP sits inside `#ifdef HELM_LOCAL_HTTP`, which
  only Debug defines, so a Release build never allows it.
- `Shared/`: everything the widget extension compiles too. `API/` (the client and the one
  error mapping), `Models/` (tolerant decoders), `Links/HelmLink` (parses and builds
  `helm://`), `Credentials/` (setup text, the shared keychain), `Support/` (lenient decoding,
  helm's time and size wording).
- `Shared/Money/`: the Money widget's decoder and figures (`MoneyAnswer`), its words
  (`MoneyFace`) and the fetcher.
- `Shared/Pulse/`: the widget's pure state decision (`PulseDecision`), its words
  (`PulseFace`) and the fetcher, which keeps the last readable answer in the extension's own
  defaults.
- `WidgetUI/`: the widget's SwiftUI views, compiled into the extension and the app (so tests
  render them). The extension also compiles `App/Components/Theme.swift` for the palette.
- `Widgets/`: the WidgetKit extension `HelmWidgets`, embedded in the app, same keychain
  group, no App Group.
- `App/`: SwiftUI only. `AppModel` (phase, tab, link routing, toast), `Stores.swift` (per tab
  data and writes), `Tabs/`, `Components/` (palette, cards, polling `Resource`).
- `Tests/`: unit tests, `Fixtures/` (sanitized server answers), `DemoServerTests` (writes,
  skipped unless a demo server is given).

## Behavior rules

These hold for every change; the short version is in the repo's `CLAUDE.md`.

- **The token is a secret.** It lives only in `SharedKeychain` (the shared group, after first
  unlock, this device only), in ONE item with the base URL (a small JSON object) so a
  replacement is atomic. Never log, print, show it or put it in a URL or an error message;
  `Credentials` prints its length only. The token field has no text content type
  (`.password` offers iCloud Keychain). Requests send `Authorization: Bearer` and never an
  `Origin` header.
- **Only "item not found" is signed out.** Any other keychain error is a retryable error
  screen in the app and red in the widget ("Unlock this phone once" with a lock before the
  first unlock), never the sign-in screen or grey. An item that cannot be decoded is its own
  error: the app offers a new paste or a sign out. Sign out finishes only once the item is
  deleted (or was never there); any other delete error is shown with a retry. A build whose
  Info.plist lacks the keychain group fails as a missing entitlement, never as signed out.
- **Sign-in attempts are numbered**: a sign out or a newer attempt makes an older one stale,
  and a stale attempt never saves. A paste sign-in clears the clipboard if it still holds the
  paste.
- **Redirects are never followed** (`NoRedirects`): a 3xx is an error, so the token only goes
  to the address signed in to.
- **Sign-in needs `ok: true` and `reach`** from `/api/health` (a missing `ok` is false); a lone
  pasted token is resolved by `SetupText.resolve`, which checks the address like line 1.
- **A 401 callback is bound to its session**: `HelmClient.onUnauthorized` is set at init, and
  `AppModel` ignores one from an older session generation.
- **Polling runs only while it can be seen** (its view on screen, its tab shown, the scene
  active) and sleeps until due; `Resource.refresh()` coalesces and never drops an awaited
  answer.
- **Room for the widget.** The Pulse widget target compiles `Shared/` and reads the same
  keychain group (not an App Group: those need portal registration). Keep UI types out of
  `Shared/`, and build widget links with `HelmLink.forPulse` and `HelmLink.url`.
- **API dates are Gregorian.** `HelmTime` reads and writes `yyyy-MM-dd` with a Gregorian
  calendar in en_US_POSIX and the phone's time zone; only display uses the user's calendar.
- **An ended session's client is invalidated** (sign out, token replaced, token rejected), so
  a write still queued behind another is never sent.
- **Decoding is tolerant.** Read by string key with defaults; keep enum values as strings
  with a computed kind; only an item's identity is required, so a bad item drops alone
  (`LossyArray`). New fields get a default, never a `try`.
- **Writes copy the web tabs** (spec in each store): optimistic rows, one serial queue per
  idea, refetch before clearing pending state, the server's `detail` shown verbatim.
- **The widget kind `HelmPulse` never changes once shipped**: a new kind drops every placed
  widget. Families: every Home Screen size (`HelmWidgetSize.homeFamilies`) and `accessoryCircular`. Only a fresh 200 with `ok: true` is
  green; no answer, a timeout, a 401, any other status or an unreadable body is red; grey
  only before sign-in (and the gallery placeholder, never a green sample). An unreachable
  widget shows the last answer only when it is under an hour old. Green also needs a readable
  `checkedAt` and `failing` sent as an empty array; anything else is "Bad answer". Every
  expiry counts from when the answer arrived, on the phone's clock (`checkedAt` is only
  checked for being readable), so a Mac clock off either way cannot stretch, revive or redden
  an answer. Signing out forgets the widget's last answer, and the remembered answer is keyed
  to a random sign-in ID stored in the credential item, so a new sign-in at the same address
  starts fresh. The fetch reads the credential again after the network and keeps nothing if
  it changed. A locked keychain shows only an answer from the sign-in seen last, and a
  sign-in that changes twice during one fetch is stale, never "No answer". The timeline is
  dated (`PulseTimeline`): green or failing turns stale ("No fresh answer", red) 30 minutes
  after it arrived, and a last answer drops an hour after; "No answer" is only a real timeout
  or network failure. During an outage the Lock Screen circle adds a tiny "was OK" or
  "was <name>".
- **Widget taps use `widgetURL`** with `PulseState.tapURL` (`helm://`, or
  `helm://routine|service/<name>` for the first failing name; `HelmLink.forPulse` gives
  `helm://` for `pulse`). Never `Button(intent: OpenURLIntent(...))`: in another widget app
  it did nothing on device and left the whole widget unresponsive. The app reloads widget
  timelines after sign-in, token replacement and sign-out.
- The debug sign-in (`HELM_DEBUG_URL`, `HELM_DEBUG_TOKEN`, launch args `-tab`, `-project`,
  `-signout`) sits inside `#if DEBUG` and must stay there.
- A Debug extension logs `pulse: answered <status>` (never the token) under its own bundle id
  as the subsystem: `xcrun simctl spawn booted log stream --predicate 'subsystem ==
  "<prefix>.helm.widgets"'`.

## Gotchas

- A link scrolls Background through `ScrollPosition.scrollTo(id:)`, which needs every card to
  be a direct child of the `.scrollTargetLayout()` stack. Nesting cards in groups again breaks
  the scroll silently (so did `ScrollViewReader`). The top is reached with
  `scrollTo(edge: .top)`, not an id. A name missing from a list fetched before the link waits
  for one refresh started after it (`BackgroundStore.follow`, once per link), then falls back
  to the other list, then the top. The tab re-runs it on every finished fetch
  (`valueStartedAt`, `errorStartedAt`), not only on changed rows, since an identical answer
  must still decide. A card focus is used up by one attempt, or by an error from a fetch that
  started after the link arrived; a newer link cancels the older one's delayed scroll.
  Simulator check: `simctl openurl` `helm://routine/capture` then at once
  `helm://service/dashboard` lands on dashboard alone.
- `xcrun simctl openurl` sometimes shows an "Open in Helm?" prompt that is outside the app's
  accessibility tree; tap Open at about (293, 513) points on an iPhone 18 Pro Max, and only
  when it is showing.
- A loopback demo server needs `HELM_HOSTNAME=` blanked, or `serve.py` reads helm's `.env`
  and opens a tailnet listener. Never run routine actions or projects refresh against it:
  they touch this Mac's real launchd jobs and repos.
- `scripts/sim-shot.sh --remote` with line 1 of the setup text is the only path that reads
  `~/.helm/app/token` (never echoed).
