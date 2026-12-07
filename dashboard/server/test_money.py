"""Money (docs/money.md): the payload read from the routine's files, and the `money` reach.

    python3 -m unittest dashboard/server/test_money.py
"""
from __future__ import annotations

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import app  # noqa: E402
import app_token  # noqa: E402
import auth  # noqa: E402
import helm_pulse  # noqa: E402
import money  # noqa: E402
import routes  # noqa: E402

TAILNET_HOST = "helm.example.ts.net:8643"
DOOR = auth.Origin(host="helm.example.ts.net", port=8643)
ACCOUNT = {"id": "acct-jordan", "name": "Jordan Checking", "mask": "0042", "type": "depository",
           "subType": "checking", "institution": "Keel Credit Union", "balance": 1234.5,
           "history": {"1W": [{"date": "2026-12-07", "balance": 1234.5}], "1M": []}}


class AnswerTest(unittest.TestCase):
    def setUp(self) -> None:
        self.folder = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.folder)

    def write(self, name: str, data: dict) -> None:
        (self.folder / name).write_text(json.dumps(data))

    def test_before_any_run_it_is_503_with_no_accounts(self) -> None:
        status, body = money.answer(self.folder)
        self.assertEqual(status, 503)
        self.assertEqual(body, {"fetchedAt": None, "lastError": "no fetch yet", "lastAttemptAt": None,
                                "accounts": []})

    def test_a_failed_first_run_is_503_with_its_error(self) -> None:
        self.write("attempt.json", {"lastAttemptAt": "2026-12-07T13:00:00Z", "lastError": "claude exited 1"})
        status, body = money.answer(self.folder)
        self.assertEqual((status, body["lastError"], body["accounts"]), (503, "claude exited 1", []))

    def test_a_good_fetch_is_served_with_the_latest_attempt(self) -> None:
        self.write("balances.json", {"fetchedAt": "2026-12-07T12:30:00Z", "accounts": [ACCOUNT]})
        self.write("attempt.json", {"lastAttemptAt": "2026-12-07T13:00:00Z", "lastError": "claude exited 1",
                                    "usage": {"output_tokens": 40}})
        status, body = money.answer(self.folder)
        self.assertEqual(status, 200)
        self.assertEqual(body, {"fetchedAt": "2026-12-07T12:30:00Z", "lastError": "claude exited 1",
                                "lastAttemptAt": "2026-12-07T13:00:00Z", "accounts": [ACCOUNT]})

    def test_masking_around_a_name_is_trimmed(self) -> None:
        card = {**ACCOUNT, "id": "acct-card", "name": "****** Keel Card", "type": "credit"}
        dotted = {**ACCOUNT, "id": "acct-dots", "name": "\u2022\u2022 Compiler Savings \u2022 "}
        bare = {**ACCOUNT, "id": "acct-bare", "name": "****"}
        self.write("balances.json", {"fetchedAt": "2026-12-07T12:30:00Z", "accounts": [card, dotted, bare]})
        _, body = money.answer(self.folder)
        self.assertEqual([a["name"] for a in body["accounts"]], ["Keel Card", "Compiler Savings", "****"])
        self.assertEqual([a["id"] for a in body["accounts"]], ["acct-card", "acct-dots", "acct-bare"])

    def test_names_json_renames_an_account_by_id(self) -> None:
        card = {**ACCOUNT, "id": "acct-card", "name": "** Keel Card"}
        self.write("balances.json", {"fetchedAt": "2026-12-07T12:30:00Z", "accounts": [ACCOUNT, card]})
        self.write("names.json", {"acct-jordan": "Checking", "acct-card": "  ", "acct-none": "Ghost"})
        _, body = money.answer(self.folder)
        self.assertEqual([a["name"] for a in body["accounts"]], ["Checking", "Keel Card"])
        self.assertEqual(body["accounts"][0]["id"], "acct-jordan")

    def test_an_unreadable_names_file_changes_nothing(self) -> None:
        self.write("balances.json", {"fetchedAt": "2026-12-07T12:30:00Z", "accounts": [ACCOUNT]})
        (self.folder / "names.json").write_text("not json")
        _, body = money.answer(self.folder)
        self.assertEqual(body["accounts"], [ACCOUNT])


class GateTest(unittest.TestCase):
    """The `money` reach: the money token or the app token over the tailnet, nothing else."""

    def setUp(self) -> None:
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp)
        self.saved = (money.TOKEN, money.answer, helm_pulse.TOKEN, app_token.TOKEN)
        money.TOKEN = tmp / "money" / "token"
        helm_pulse.TOKEN = tmp / "pulse" / "token"
        app_token.TOKEN = tmp / "app" / "token"
        money.answer = lambda: (200, {"accounts": []})
        self.tailnet = app.Tailnet(host=TAILNET_HOST, session_ok=lambda r: r.header("cookie") == "session",
                                   token_ok=helm_pulse.token_ok, app_token_ok=app_token.token_ok,
                                   money_token_ok=money.token_ok)
        self.table = routes.table(DOOR)

    def tearDown(self) -> None:
        money.TOKEN, money.answer, helm_pulse.TOKEN, app_token.TOKEN = self.saved

    def knock(self, path: str = "/api/money", bearer: str | None = None, door: app.Via = "tailnet",
              cookie: str | None = None) -> int:
        headers = {"host": TAILNET_HOST if door == "tailnet" else "127.0.0.1:8642"}
        if bearer is not None:
            headers["authorization"] = f"Bearer {bearer}"
        if cookie is not None:
            headers["cookie"] = cookie
        req = app.Request("GET", path, headers, b"", "127.0.0.1", 8642, door=door)
        try:
            return app.dispatch(req, self.table, self.tailnet).status
        except app.ApiError as e:
            return e.status

    def test_no_token_file_refuses_every_bearer(self) -> None:
        self.assertEqual(self.knock(bearer="anything"), 401)
        self.assertEqual(self.knock(), 401)

    def test_the_money_token_passes_and_a_wrong_one_does_not(self) -> None:
        token = money.rotate()
        self.assertEqual(self.knock(bearer=token), 200)
        self.assertEqual(self.knock(bearer=token + "x"), 401)
        self.assertEqual(money.TOKEN.stat().st_mode & 0o777, 0o600)

    def test_the_app_token_opens_it_too(self) -> None:
        self.assertEqual(self.knock(bearer=app_token.rotate()), 200)  # with no money token made yet
        old = app_token.rotate()
        app_token.rotate()
        self.assertEqual(self.knock(bearer=old), 401)

    def test_no_other_credential_opens_it(self) -> None:
        money.rotate()
        app_token.rotate()
        self.assertEqual(self.knock(bearer=helm_pulse.rotate()), 401)
        self.assertEqual(self.knock(cookie="session"), 401)

    def test_the_money_token_opens_nothing_else(self) -> None:
        token = money.rotate()
        self.assertEqual(self.knock("/api/pulse", bearer=token), 401)
        self.assertEqual(self.knock("/api/background", bearer=token), 401)

    def test_rotation_retires_the_old_token(self) -> None:
        old = money.rotate()
        new = money.rotate()
        self.assertEqual(self.knock(bearer=old), 401)
        self.assertEqual(self.knock(bearer=new), 200)

    def test_loopback_needs_no_token(self) -> None:
        self.assertEqual(self.knock(door="loopback"), 200)


class RouteTest(unittest.TestCase):
    def test_the_route_passes_the_status_through(self) -> None:
        saved = money.answer
        money.answer = lambda: (503, {"fetchedAt": None, "lastError": "no fetch yet", "lastAttemptAt": None,
                                      "accounts": []})
        try:
            out = routes.money_route(app.Request("GET", "/api/money", {}, b"", "127.0.0.1", 8642), None)
        finally:
            money.answer = saved
        self.assertEqual(out.status, 503)
        self.assertEqual(json.loads(out.body)["accounts"], [])
        self.assertEqual(out.headers["Cache-Control"], "no-store")


if __name__ == "__main__":
    unittest.main()
