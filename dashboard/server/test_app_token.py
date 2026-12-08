"""The Helm app's token (ADR 0045): the `app` reach, its file, and `serve.py --app-token`.

Every handler is replaced by one that answers 200, so what is judged here is the gate alone:
which credential opens which row on which door. The real session store and the real token
files are used, each moved into a temporary folder.

    python3 -m unittest dashboard/server/test_app_token.py
"""
from __future__ import annotations

import contextlib
import dataclasses
import io
import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent)]

import app  # noqa: E402
import app_token  # noqa: E402
import auth  # noqa: E402
import helm_pulse  # noqa: E402
import routes  # noqa: E402
import serve  # noqa: E402

TAILNET_HOST = "helm.example.ts.net:8643"
DOOR = auth.Origin(host="helm.example.ts.net", port=8643)
IDEA = "2026-12-01-book-the-lisbon-flights"

# One request per `app` row. `test_every_app_row_has_a_sample` keeps this list whole.
APP_ROWS = (
    ("GET", "/api/health"), ("GET", "/api/projects"), ("GET", "/api/projects/keel"),
    ("POST", "/api/projects/refresh"), ("GET", "/api/fleet"), ("GET", "/api/ideas"), ("GET", "/api/background"),
    ("GET", "/api/devices"), ("POST", "/api/ideas"), ("POST", f"/api/ideas/{IDEA}/status"), ("POST", f"/api/ideas/{IDEA}/due"),
    ("POST", f"/api/ideas/{IDEA}/promote"), ("POST", f"/api/ideas/{IDEA}/edit"),
    ("POST", "/api/routines/capture/run"), ("POST", "/api/routines/capture/pause"),
    ("POST", "/api/routines/capture/resume"), ("GET", "/api/alerts"),
    ("POST", "/api/alerts/routine:backup/dismiss"),
)
PUSH_ROWS = (("GET", "/api/push/key"), ("POST", "/api/push/subscribe"), ("POST", "/api/push/unsubscribe"))
# The desk's two feeds: passkey only, since the native app does not draw the desk.
DESK_ROWS = (("GET", "/api/machine/usage"), ("GET", "/api/t3/threads"))


def ok(request: app.Request, m: "re.Match[str]") -> app.Response:
    return app.json_response({"ok": True})


class TokenFiles(unittest.TestCase):
    """Both token files and the session store, in a temporary folder."""

    def setUp(self) -> None:
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp)
        self.tmp = tmp
        for module, attrs in ((app_token, {"TOKEN_DIR": tmp / "app", "TOKEN": tmp / "app" / "token"}),
                              (helm_pulse, {"TOKEN_DIR": tmp / "pulse", "TOKEN": tmp / "pulse" / "token"}),
                              (auth, {"AUTH_DIR": tmp / "auth", "SESSIONS": tmp / "auth" / "sessions.json"})):
            for name, value in attrs.items():
                patcher = mock.patch.object(module, name, value)
                patcher.start()
                self.addCleanup(patcher.stop)


class GateTest(TokenFiles):
    def setUp(self) -> None:
        super().setUp()
        self.table = tuple(dataclasses.replace(r, handler=ok) for r in routes.table(DOOR))
        self.tailnet = auth.tailnet_for(DOOR)

    def knock(self, method: str, path: str, *, bearer: str | None = None, cookie: str | None = None,
              door: app.Via = "tailnet", **extra: str) -> app.Response:
        headers = {"host": TAILNET_HOST if door == "tailnet" else "127.0.0.1:8642", **extra}
        if bearer is not None:
            headers["authorization"] = f"Bearer {bearer}"
        if cookie is not None:
            headers["cookie"] = f"{auth.COOKIE}={cookie}"
        body = b"{}" if method == "POST" else b""
        request = app.Request(method, path, headers, body, "127.0.0.1", 8642, door=door)
        try:
            return app.dispatch(request, self.table, self.tailnet)
        except app.ApiError as e:
            return e.response()

    def test_every_app_row_has_a_sample(self) -> None:
        rows = [r for r in routes.ROUTES if r.reach == "app"]
        self.assertEqual(len(rows), 16)
        for row in rows:
            with self.subTest(row=row.pattern.pattern):
                self.assertTrue([p for m, p in APP_ROWS if m == row.method and row.pattern.match(p)])
        for method, path in APP_ROWS:
            request = app.Request(method, path, {}, b"", "127.0.0.1", 8642)
            self.assertEqual(app.reach_of(request, routes.ROUTES), "app", path)

    def test_the_app_token_opens_every_app_row(self) -> None:
        token = app_token.rotate()
        for method, path in APP_ROWS:
            with self.subTest(path=path, method=method):
                self.assertEqual(self.knock(method, path, bearer=token).status, 200)

    def test_a_passkey_session_still_opens_every_app_row(self) -> None:
        app_token.rotate()
        session = auth.mint_session()
        for method, path in APP_ROWS:
            with self.subTest(path=path, method=method):
                self.assertEqual(self.knock(method, path, cookie=session,
                                            origin="https://" + TAILNET_HOST).status, 200)
                self.assertEqual(self.knock(method, path, cookie="stale").status, 401)

    def test_a_missing_or_wrong_bearer_is_401_in_the_one_error_shape(self) -> None:
        token = app_token.rotate()
        for method, path in APP_ROWS:
            for headers in ({}, {"bearer": token + "x"}, {"bearer": ""}, {"bearer": token[:-1]}):
                with self.subTest(path=path, headers=headers):
                    out = self.knock(method, path, **headers)
                    self.assertEqual(out.status, 401)
                    error = json.loads(out.body)["error"]
                    self.assertEqual(error["code"], "unauthorized")
                    self.assertIsInstance(error["detail"], str)
        self.assertEqual(self.knock("GET", "/api/projects", authorization=f"Basic {token}").status, 401)
        self.assertEqual(self.knock("GET", "/api/projects", authorization=token).status, 401)

    def test_no_token_file_refuses_every_bearer(self) -> None:
        self.assertFalse(app_token.TOKEN.exists())
        for bearer in ("", "anything"):
            self.assertEqual(self.knock("GET", "/api/projects", bearer=bearer).status, 401)

    def test_the_app_token_is_refused_on_the_push_rows(self) -> None:
        token = app_token.rotate()
        for method, path in PUSH_ROWS:
            with self.subTest(path=path):
                self.assertEqual(self.knock(method, path, bearer=token).status, 401)
        self.assertEqual(self.knock("POST", "/api/push/test", bearer=token).status, 403)

    def test_the_app_token_is_refused_on_the_desk_feeds_and_a_session_still_opens_them(self) -> None:
        token = app_token.rotate()
        session = auth.mint_session()
        for method, path in DESK_ROWS:
            with self.subTest(path=path):
                request = app.Request(method, path, {}, b"", "127.0.0.1", 8642)
                self.assertEqual(app.reach_of(request, routes.ROUTES), "tailnet")
                out = self.knock(method, path, bearer=token)
                self.assertEqual(out.status, 401)
                self.assertEqual(json.loads(out.body)["error"]["code"], "unauthorized")
                self.assertEqual(self.knock(method, path, bearer=token, cookie="stale").status, 401)
                self.assertEqual(self.knock(method, path, cookie=session).status, 200)
                self.assertEqual(self.knock(method, path, door="loopback").status, 200)

    def test_the_token_rows_401_names_both_tokens(self) -> None:
        app_token.rotate()
        out = self.knock("GET", "/api/pulse", bearer="wrong")
        self.assertEqual(out.status, 401)
        error = json.loads(out.body)["error"]
        self.assertEqual(error["code"], "unauthorized")
        self.assertIn("pulse token", error["detail"])
        self.assertIn("app token", error["detail"])

    def test_pulse_takes_the_app_token_or_the_pulse_token_and_no_session(self) -> None:
        token = app_token.rotate()
        pulse = helm_pulse.rotate()
        self.assertEqual(self.knock("GET", "/api/pulse", bearer=token).status, 200)
        self.assertEqual(self.knock("GET", "/api/pulse", bearer=pulse).status, 200)
        self.assertEqual(self.knock("GET", "/api/pulse").status, 401)
        self.assertEqual(self.knock("GET", "/api/pulse", bearer=token + "x").status, 401)
        self.assertEqual(self.knock("GET", "/api/pulse", cookie=auth.mint_session()).status, 401)

    def test_the_pulse_token_opens_no_app_row_and_no_push_row(self) -> None:
        app_token.rotate()
        pulse = helm_pulse.rotate()
        for method, path in APP_ROWS + PUSH_ROWS + DESK_ROWS:
            with self.subTest(path=path):
                self.assertEqual(self.knock(method, path, bearer=pulse).status, 401)

    def test_rotation_retires_the_old_token_with_no_restart(self) -> None:
        old = app_token.rotate()
        new = app_token.rotate()
        self.assertNotEqual(old, new)
        for path in ("/api/projects", "/api/pulse"):
            self.assertEqual(self.knock("GET", path, bearer=old).status, 401)
            self.assertEqual(self.knock("GET", path, bearer=new).status, 200)

    def test_the_token_file_is_0600_in_a_0700_folder(self) -> None:
        token = app_token.ensure()
        self.assertEqual(app_token.TOKEN.stat().st_mode & 0o777, 0o600)
        self.assertEqual(app_token.TOKEN_DIR.stat().st_mode & 0o777, 0o700)
        self.assertEqual(app_token.TOKEN.read_text(), token + "\n")
        self.assertEqual(app_token.ensure(), token)
        self.assertEqual(len(token), 43)
        self.assertRegex(token, r"^[A-Za-z0-9_-]{43}$")
        app_token.TOKEN_DIR.chmod(0o755)
        app_token.rotate()
        self.assertEqual(app_token.TOKEN_DIR.stat().st_mode & 0o777, 0o700)
        self.assertEqual(app_token.TOKEN.stat().st_mode & 0o777, 0o600)
        self.assertEqual(sorted(p.name for p in app_token.TOKEN_DIR.iterdir()), ["token", "token.lock"])

    def test_a_bearer_write_with_no_origin_passes_and_a_cross_site_one_does_not(self) -> None:
        """A native client sends no Origin and no Sec-Fetch-Site. A cookie write is defended
        exactly as before, and a bearer is no way around the defence either."""
        token = app_token.rotate()
        session = auth.mint_session()
        path = f"/api/ideas/{IDEA}/status"
        self.assertEqual(self.knock("POST", path, bearer=token).status, 200)
        self.assertEqual(self.knock("POST", path, cookie=session, origin="https://" + TAILNET_HOST).status, 200)
        for extra in ({"origin": "https://evil.example"}, {"origin": "null"}, {"sec-fetch-site": "cross-site"}):
            with self.subTest(extra=extra):
                self.assertEqual(self.knock("POST", path, cookie=session, **extra).status, 403)
                self.assertEqual(self.knock("POST", path, bearer=token, **extra).status, 403)

    def test_loopback_asks_nothing(self) -> None:
        for method, path in APP_ROWS + (("GET", "/api/pulse"),):
            with self.subTest(path=path):
                self.assertEqual(self.knock(method, path, door="loopback").status, 200)


class StrictnessTest(unittest.TestCase):
    """`app` takes fewer credentials than `token` would let into it, and more than `tailnet`."""

    def reach(self, *reaches: app.Reach) -> app.Reach:
        table = tuple(app.Route("GET", re.compile(r"^/api/x$"), r, ok) for r in reaches)
        return app.reach_of(app.Request("GET", "/api/x", {}, b"", "127.0.0.1", 8642), table)

    def test_order(self) -> None:
        self.assertEqual(self.reach("token", "app"), "app")
        self.assertEqual(self.reach("app", "token"), "app")
        self.assertEqual(self.reach("app", "tailnet"), "tailnet")
        self.assertEqual(self.reach("open", "app"), "app")
        self.assertEqual(self.reach("app", "loopback"), "loopback")
        self.assertEqual([r for r, _ in sorted(app.STRICTNESS.items(), key=lambda kv: kv[1])],
                         ["open", "token", "money", "app", "tailnet", "loopback"])


class CommandTest(TokenFiles):
    """`serve.py --app-token`: the setup text goes to pbcopy and the token to no output."""

    def setUp(self) -> None:
        super().setUp()
        self.env = {"HELM_HOSTNAME": "helm.example.ts.net"}
        patcher = mock.patch.object(serve.common, "load_env", lambda: dict(self.env))
        patcher.start()
        self.addCleanup(patcher.stop)
        self.copied: list[bytes] = []
        self.pbcopy: object = 0

    def fake_run(self, argv: list[str], **kw: object) -> subprocess.CompletedProcess:
        self.assertEqual(argv, ["pbcopy"])
        if isinstance(self.pbcopy, BaseException):
            raise self.pbcopy
        self.copied.append(kw["input"])  # type: ignore[arg-type]
        return subprocess.CompletedProcess(argv, self.pbcopy)

    def run_cli(self, *args: str) -> tuple[int, str]:
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(serve.subprocess, "run", self.fake_run), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                code = serve.main(["--app-token", *args])
            except SystemExit as e:
                code = e.code if isinstance(e.code, int) else 1
        return code, out.getvalue() + err.getvalue()

    def test_first_ask_makes_it_and_copies_two_lines(self) -> None:
        code, printed = self.run_cli()
        token = app_token.token()
        self.assertEqual(code, 0)
        self.assertIsNotNone(token)
        self.assertNotIn(token, printed)
        self.assertEqual(self.copied, [f"https://helm.example.ts.net:8643\n{token}".encode()])
        self.assertIn("https://helm.example.ts.net:8643", printed)
        self.assertIn("43 characters", printed)
        self.assertIn("clipboard", printed)

    def test_asking_again_keeps_it_and_rotate_replaces_it(self) -> None:
        self.run_cli()
        first = app_token.token()
        self.run_cli()
        self.assertEqual(app_token.token(), first)
        code, printed = self.run_cli("--rotate")
        second = app_token.token()
        self.assertEqual(code, 0)
        self.assertNotEqual(first, second)
        for token in (first, second):
            self.assertNotIn(token, printed)
        self.assertEqual(self.copied[-1].decode().splitlines(), ["https://helm.example.ts.net:8643", second])

    def test_a_failed_pbcopy_exits_nonzero_and_still_prints_no_token(self) -> None:
        for failure in (1, FileNotFoundError("pbcopy")):
            with self.subTest(failure=failure):
                self.pbcopy = failure
                code, printed = self.run_cli()
                self.assertNotEqual(code, 0)
                self.assertNotIn(app_token.token(), printed)
                self.assertIn(str(app_token.TOKEN), printed)

    def test_no_tailnet_door_makes_no_token(self) -> None:
        self.env = {}
        code, printed = self.run_cli()
        self.assertNotEqual(code, 0)
        self.assertFalse(app_token.TOKEN.exists())
        self.assertEqual(self.copied, [])

    def test_pulse_token_is_untouched(self) -> None:
        """--pulse-token prints its token as it always has, and is a different file."""
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(serve.main(["--pulse-token"]), 0)
        pulse = helm_pulse.token()
        self.assertIn(f"token: {pulse}", out.getvalue())
        self.assertIn("https://helm.example.ts.net:8643/api/pulse", out.getvalue())
        self.assertIsNone(app_token.token())


if __name__ == "__main__":
    unittest.main()
