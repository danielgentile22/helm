# helm

The public engine of a personal operating system. It knows nothing about its owner
until it reads a vault (`HELM_VAULT_ROOT`, default `~/Vault`), and it writes its own
state to `~/.helm` (`HELM_STATE`). Nothing personal ever lives in this repo. The words
used here are defined in `GLOSSARY.md`, and the reasons are in `docs/adr/`.

Life sessions start in the vault, not here. Open this repo only to work on the engine.

## Rules

- **This repo is public, and history is forever.** Commit straight to `main`, no
  branches or pull requests (ADR 0032). The personal data guard in `.githooks/` is
  the only check before a leak: every clone runs `git config core.hooksPath .githooks`
  first, it needs the deny list at `~/.helm/guard/deny.txt`, and it fails closed
  without one. Never bypass it with `--no-verify`. If it blocks a line, change the
  line; add a path to `.githooks/paths` only when the path is engine.
- **Agents never bypass hooks with `--no-verify`.** Pre-push runs the guard, then
  `scripts/check.sh --fast`; a failure means fix the cause.
- **Test data is fictional.** Fixtures, examples and docs use the demo vault's cast
  (Jordan, Priya, Sam, Alex Reed, Compiler, Keel, the Lisbon trip), never a real name,
  employer, place or plan.
- **Three homes.** Code here, knowledge in the vault, state in `~/.helm`. Nothing the
  software writes goes in the repo or the vault, except idea notes and routine reports
  the vault owns (ADR 0030).
- **Never Haiku, never effort above `high`.** `models.json` rejects both. The one Haiku
  exception is the money fetch, named in its `policy.model_exceptions` (ADR 0048).
- **Routines are host-portable.** No absolute paths to one machine. Plists are
  generated at install time.
- **The four departments are hardcoded** (Work, Projects, Chess, Life). That is
  intended (ADR 0028).
- Commit messages and docs use no em or en dashes as punctuation and carry no session
  links.

## Layout

| Path | What it is |
|---|---|
| `dashboard/` | The dashboard server, Python standard library, and a placeholder Svelte 5 page. Port 8642 |
| `runner/` | Routines, capture producers, the job search, checks, the launchd generator, and `services.py`, which runs every repo's services |
| `skills/` | `update-vault`, the skill that operates a vault |
| `models.json` | Model and effort per skill and routine, plus the routine schedules |
| `helm-services.toml` | helm's own services (dashboard, caffeinate) in the service spec format every repo can use (ADR 0051) |
| `scripts/check.sh` | The one check: every test suite, by tier and part, for people, hooks and CI |
| `demo-vault/` | A vault of fictional data |
| `ios/` | The native iPhone app and its Helm Pulse widget, a client of the dashboard's JSON (ADR 0047) |

## Run and verify

- Install or reinstall every job: `runner/install-routines.sh` (routines, then every
  service in every repo's spec). Labels are `com.helm.*`; logs are in `~/.helm/logs/`.
  One service: `runner/services.py install|uninstall|restart|status <name>`; `check` and
  `ports` show spec mistakes and the port registry.
- Live probe: `curl 127.0.0.1:8642/api/health`.
- Every check: `scripts/check.sh` (full tier, every part this machine can run, iOS
  included on a Mac), `--fast` (about 35 seconds, the pre-push tier), `--part
  guard|engine|dashboard|ios`. It ends with one PASS or FAIL line and points
  `HELM_STATE`, `HELM_VAULT_ROOT` and `HELM_PROJECTS` at temporary folders itself. CI runs only this:
  Linux for guard, engine and dashboard, the self-hosted Mac for ios (`ios.yml`, push to
  main and manual runs only). Run the full tier before pushing.
- Deploys refuse on a failed check: `npm run build` (and so `serve.py`), the routine
  installer and `ios/scripts/testflight.sh` each run their part first.
- Against the demo vault: `HELM_VAULT_ROOT=demo-vault python3 runner/producers/capture.py --print`.
- iOS (macOS only): `scripts/check.sh --part ios` runs the shared check stage in
  `~/Projects/skills/scripts/ios/` with `ios/ios.conf`: xcodegen, then the tests on the
  pinned simulator. `ios/scripts/testflight.sh --dry-run` proves the credentials and the
  plan, `--no-upload` the archive and export. `ios/Helm.xcodeproj` is generated from
  `project.yml` and never committed, so run `xcodegen generate` before any hand build.

## The iOS app

`ios/README.md` holds the app's full behavior rules and gotchas; read them before
changing `ios/`. The essentials:

- **No identifiers in the repo.** The team and bundle prefix live only in the ignored
  `ios/Local.xcconfig`; the App Store key and signing values in `~/.appstoreconnect/`;
  the TestFlight group's name nowhere in `ios.conf`. Bundle ids are
  `$(HELM_BUNDLE_PREFIX).helm` and `.helm.widgets`; the keychain group reaches Swift
  through the `HelmKeychainGroup` Info.plist key, never a literal.
- **The app never changes helm.** Its contract is the server's JSON
  (`dashboard/README.md`, `docs/pulse.md`); a server change is its own engine commit.
- **The token is a secret**, kept in one shared keychain item with the base URL, never
  logged, shown or put in a URL. Only "item not found" is signed out.
- **The widget kind `HelmPulse` never changes once shipped.**
- **Ship every app change to TestFlight** with `ios/scripts/testflight.sh` once the app
  record exists. It wraps the shared ship (`ADOPTION.md` beside it): it needs `main` with
  `ios/` clean and pushed, runs the iOS check first, and tags `ios-v<version>+<build>`.
- The debug sign-in stays inside `#if DEBUG`. Never add a capability that needs portal
  setup (App Groups, iCloud containers) without saying it needs a manual step.
