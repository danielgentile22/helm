# The Helm app reads money with its own token

ADR 0046 kept `GET /api/money` to the money token alone, for the Pidgets Money widget, and
left the Helm app's token out because nothing in the app showed money. Setting that widget
up meant pasting a second address and token into a second app, when the Helm app already
holds both from sign-in. Decided 2026-12-07.

## Decision

The `money` reach takes the money token or the app token, the way the `token` reach takes
the pulse token or the app token (ADR 0045). The Money widget moves into the Helm app's
widget extension, beside Helm Pulse, and reads the shared keychain item the app wrote at
sign-in, so it needs no setup. The pulse token and a passkey session still get `401`. The
money token stays, for any widget outside the app.

## Considered options

- **Pidgets reads the Helm app's keychain item.** Rejected: it needs keychain sharing set up
  across two apps, and it would hand Pidgets the app token, which opens every row the app
  uses, not just money.
- **Keep the paste.** Rejected by the owner: one sign-in on the phone should be enough.

## Consequences

- The app token now reveals balances too. It already opened every tab's reads and writes, so
  a stolen app token was already the bigger key; rotating it with `serve.py --app-token
  --rotate` now also cuts off the Money widget until the app signs in again.
- Pidgets drops its Money template once the Helm app's widget ships, as it did for Pulse.
