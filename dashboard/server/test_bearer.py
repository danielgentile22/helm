"""`bearer.py` under concurrency: ensure and rotate at once, from threads and from processes.

Every token a call returns must be one that was installed, the file must hold the last one
written, and `ensure` must never hand back a token that is not the one on disk.

    python3 -m unittest dashboard/server/test_bearer.py
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent)]

import bearer  # noqa: E402

WORKER = """
import json, os, sys, time
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import bearer
go = Path(sys.argv[2])
while not go.exists():
    time.sleep(0.001)
print(json.dumps([bearer.ensure(Path(p)) for p in sys.argv[3:]]))
"""


class ConcurrencyTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)

    def record_installs(self) -> list[str]:
        """Each token renamed into place, in order. The rename happens under the lock, so the
        order is the order the file saw."""
        written: list[str] = []
        real = os.replace

        def spy(src: "os.PathLike[str] | str", dst: "os.PathLike[str] | str") -> None:
            written.append(Path(src).read_text().strip())
            real(src, dst)

        patcher = mock.patch.object(bearer.os, "replace", spy)
        patcher.start()
        self.addCleanup(patcher.stop)
        return written

    def test_threads_rotating_and_ensuring_at_once(self) -> None:
        path = self.tmp / "app" / "token"
        written = self.record_installs()
        returned: list[tuple[str, str]] = []
        lock = threading.Lock()
        start = threading.Barrier(16)

        def work(i: int) -> None:
            start.wait()
            for n in range(25):
                op = "rotate" if (i + n) % 3 else "ensure"
                token = bearer.rotate(path) if op == "rotate" else bearer.ensure(path)
                with lock:
                    returned.append((op, token))

        threads = [threading.Thread(target=work, args=(i,)) for i in range(16)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()

        self.assertEqual(len(returned), 16 * 25)
        self.assertEqual(len(written), len(set(written)))
        self.assertEqual(bearer.read(path), written[-1])
        for op, token in returned:
            self.assertIn(token, written, op)
        rotated = [t for op, t in returned if op == "rotate"]
        self.assertEqual(len(rotated), len(set(rotated)))
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(sorted(p.name for p in path.parent.iterdir()), ["token", "token.lock"])

    def test_threads_ensuring_from_nothing_agree_on_one_token(self) -> None:
        paths = [self.tmp / f"t{k}" / "token" for k in range(20)]
        written = self.record_installs()
        got: dict[Path, list[str]] = {p: [] for p in paths}
        lock = threading.Lock()
        start = threading.Barrier(12)

        def work() -> None:
            start.wait()
            for p in paths:
                token = bearer.ensure(p)
                with lock:
                    got[p].append(token)

        threads = [threading.Thread(target=work) for _ in range(12)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()

        self.assertEqual(len(written), len(paths))
        for p in paths:
            with self.subTest(path=p.parent.name):
                self.assertEqual(set(got[p]), {bearer.read(p)})

    def test_processes_ensuring_from_nothing_agree_on_one_token(self) -> None:
        paths = [str(self.tmp / f"p{k}" / "token") for k in range(20)]
        go = self.tmp / "go"
        workers = [subprocess.Popen([sys.executable, "-c", WORKER, str(HERE), str(go), *paths],
                                    stdout=subprocess.PIPE, text=True) for _ in range(8)]
        time.sleep(0.3)
        go.touch()
        outs = [json.loads(w.communicate(timeout=60)[0]) for w in workers]
        for w in workers:
            self.assertEqual(w.returncode, 0)
        for k, p in enumerate(paths):
            with self.subTest(path=p):
                self.assertEqual({out[k] for out in outs}, {bearer.read(Path(p))})
                self.assertEqual(sorted(x.name for x in Path(p).parent.iterdir()), ["token", "token.lock"])


if __name__ == "__main__":
    unittest.main()
