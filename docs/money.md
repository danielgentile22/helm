# Money

The owner's account balances from Copilot Money, for the Money widget in the Helm app (and
any other widget given the money token). A phone app cannot sign in to Copilot itself:
Copilot's MCP server admits only approved clients. Claude
Code is one, so the Mac fetches the balances through headless Claude every 30 minutes and
the dashboard serves the last good fetch over the tailnet. This file is the contract the
widget is built against. The reasons are in ADR 0046 and ADR 0049.

## Request

```
GET https://<mac>.<tailnet>.ts.net:8643/api/money
Authorization: Bearer <token>
```

- The host and port are the dashboard's tailnet door (`HELM_HOSTNAME` and
  `HELM_TAILNET_PORT` in `.env`), the same address `/api/pulse` uses. The phone must be on
  the tailnet.
- No passkey and no cookie. The bearer is the only credential, and this route takes either
  of two tokens: the Helm app's token, for the app's own widget extension, which already
  holds it from sign-in, or the money token below, for a widget outside the app. Not the
  pulse token and not a passkey session. The money token opens this one route and nothing
  else.
- A request never starts a fetch. It reads what the money routine last wrote, so it is fast
  and costs nothing.

## Getting the token

The Helm app's widget needs nothing: it sends the app token it holds in the shared keychain
item with the base URL (`ios/README.md`), the same way its Pulse widget reads `/api/pulse`.

For a widget outside the app, on the Mac, from the helm repo:

```
python3 dashboard/serve.py --money-token            # print the URL and the token
python3 dashboard/serve.py --money-token --rotate   # replace the token, then print it
```

The first call makes the token: 32 random bytes, base64url, in `~/.helm/money/token` (mode
0600, never in this repo). Paste the URL and the token into that widget once. Rotating retires
the old token at once, with no restart, and the widget then needs the new one. Rotating it
leaves the pulse token and the app token alone.

## Response

`200` once the routine has fetched successfully at least once, `503` before that. Both
carry the same shape, `Content-Type: application/json` and `Cache-Control: no-store`:

```json
{
  "fetchedAt": "2026-12-07T13:00:12Z",
  "lastError": null,
  "lastAttemptAt": "2026-12-07T13:00:12Z",
  "accounts": [
    {
      "id": "acct-jordan",
      "name": "Jordan Checking",
      "mask": "0042",
      "type": "depository",
      "subType": "checking",
      "institution": "Keel Credit Union",
      "balance": 1234.5,
      "history": {
        "1W": [{"date": "2026-12-01", "balance": 1180}, {"date": "2026-12-07", "balance": 1234.5}],
        "1M": [{"date": "2026-11-08", "balance": 990.25}, {"date": "2026-12-07", "balance": 1234.5}]
      }
    }
  ]
}
```

| Field | Type | Meaning |
|---|---|---|
| `fetchedAt` | string or null | When the last good fetch finished, ISO 8601 UTC with `Z`. `null` before the first one |
| `lastError` | string or null | Why the latest run failed, short and plain, or `null` when it succeeded. Before the first good fetch it is never null: `no fetch yet` when nothing has run, otherwise the latest run's error |
| `lastAttemptAt` | string or null | When the latest run finished, good or not. `null` when nothing has run |
| `accounts` | array | Every Copilot account that is neither hidden nor closed, in Copilot's order. Empty on a `503` |
| `accounts[].id` | string | Copilot's account id. An opaque key for diffing and storage: never display it |
| `accounts[].name` | string | The account's display name: the owner's own name for it from `names.json` (below), otherwise Copilot's name with masking asterisks, bullets and spaces trimmed from both ends |
| `accounts[].mask` | string | The last four digits, or `""` when Copilot has none |
| `accounts[].type` | string | `depository`, `credit`, `investment`, `loan`, `other` or `real-estate` |
| `accounts[].subType` | string | Copilot's finer type, such as `checking` or `credit card`. `""` when none |
| `accounts[].institution` | string | The bank's name, or `""` when none |
| `accounts[].balance` | number | The current balance, signed as Copilot defines it (below) |
| `accounts[].history["1W"]` | array | Copilot's one-week history, one point per day, oldest first |
| `accounts[].history["1M"]` | array | Copilot's one-month history, one point per day, oldest first |
| `...history[][].date` | string | `YYYY-MM-DD`, unique within the array |
| `...history[][].balance` | number | That day's balance, signed the same way |

**Signs.** For asset accounts (`depository`, `investment`, `real-estate`, `other`) a positive
balance is money the owner has and a negative one is overdrawn. For liabilities (`credit`,
`loan`) a positive balance is money owed and a negative one is a credit. Net worth is assets
minus liabilities.

**The last point of a history.** Copilot sometimes adds a live reading taken at fetch time.
The routine keeps one point per day, the later one, so today's point can be a live balance
while earlier days are closing balances. A history is usually 8 points for `1W` and 30 or 31
for `1M`, but the widget must accept any length, including 0.

**Staleness.** A failed run keeps the last good `accounts` and `fetchedAt` and sets
`lastError`, so the widget keeps showing balances. Show them as stale when `fetchedAt` is
more than about two hours old or `lastError` is set.

**Display names.** Copilot puts masking asterisks before some card names, so the route trims
asterisks, bullets and spaces from both ends of every name (a name made only of those is left
as it is). To show an account under a name of the owner's choosing, put an optional file at
`~/.helm/money/names.json`, an object from Copilot account id to display name:

```json
{"acct-jordan": "Checking"}
```

The route reads it on every request, so a change shows at the widget's next refresh with no
restart and no fetch. A missing or unreadable file, an unknown id, or a blank or non-string
name changes nothing. Only `name` changes, never `id`. The file is personal and lives in state,
never in this repo. To find an id, list `id` and `name` from `~/.helm/money/balances.json`
without printing balances.

### Errors

| Status | When |
|---|---|
| `401` | Missing or wrong bearer token, or no token made yet. Body `{"error": {"code": "unauthorized", "detail": "..."}}` |
| `403` | Wrong host name for the door |
| `503` | No good fetch yet. Same shape as `200`, `accounts` empty, `lastError` says why |
| no answer | The dashboard, the Mac or Tailscale is down. Keep the last answer the widget holds and mark it stale |

## How the fetch works

The `money` routine (`runner/routines/money.sh`, `runner/money_fetch.py`) runs every 30
minutes under launchd and shows in the Background tab, Pulse and the alerts like every other
routine, so a broken fetch shows as failing. It runs `claude -p` on Haiku at low effort, the
one exception to helm's Haiku ban (`models.json`, ADR 0048), loads only Copilot's MCP server, and allows only `get-accounts` and
`get-account-balance-history`. Claude calls the history tool with `ONE_WEEK` and `ONE_MONTH`
for each account and replies with one line of strict JSON naming the account ids it fetched.

The numbers never pass through the model's own writing. The routine reads the tool results
from the run's event stream and checks them: the reply must be strict JSON with `"ok": true`,
it must name exactly the open accounts `get-accounts` listed, every one of them must have
both histories, and every point must have a date and a number. Only then does it replace
`~/.helm/money/balances.json`. Any failure leaves that file alone and writes the error to
`~/.helm/money/attempt.json`. Both are mode 0600 in a 0700 folder, outside the repo and the
vault.

### Cost

Measured on 2026-12-07 with 6 accounts: about 39,000 input tokens per run, 65 percent read
from the prompt cache, and about 2,200 output tokens, which is roughly $0.004 a run at Haiku
5.5's API prices, about $0.20 a day and $6 a month at 48 runs a day. The same run on Sonnet
was about $0.078. On a Claude subscription that is plan usage, not a bill. Each extra account adds two small tool results.
`attempt.json` records every run's token counts, so the estimate can be checked.

## Privacy

Balances are served to the money token only. Nothing the routine prints or records in
`~/.helm/status/money.json` or the logs names an account or an amount: an error is built
from fixed words and counts, and Claude's own error text is passed through only when it is
60 characters or fewer with no slash or newline. The run's event stream is never kept.
