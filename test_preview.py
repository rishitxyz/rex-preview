import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parent
CLI = ROOT / "rex-preview"
preview = runpy.run_path(str(CLI))


class LauncherTests(unittest.TestCase):
    def test_html_path(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'design "two" & more.HTM'
            path.write_text("<p>✓</p>")
            self.assertEqual(preview["validate"](path), str(path))

    def test_reject_non_html_and_missing(self):
        for path in (ROOT, CLI, ROOT / "absent.html"):
            with self.assertRaises(ValueError):
                preview["validate"](path)

    def test_closed_block_falls_back_to_focus(self):
        with patch("subprocess.run") as run, patch.dict(os.environ, REX_BLOCK="old"), patch("sys.stderr"):
            run.side_effect = [
                subprocess.CompletedProcess([], 1, stderr='Error: block target "old" not found'),
                subprocess.CompletedProcess([], 0, stdout='{"session_id":"s","block":{"block_id":"new"}}')]
            self.assertEqual(preview["target"](), ("s", {"block_id": "new"}))

    def test_connection_error_is_not_a_closed_block(self):
        with patch("subprocess.run") as run:
            run.return_value = subprocess.CompletedProcess([], 1, stderr="server unavailable")
            with self.assertRaisesRegex(RuntimeError, "server unavailable"):
                preview["target"]()

    def test_moved_preview_is_not_reused(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            preview["write"](directory / "pane", {"block": "b"})
            preview["write"](directory / "b.json", {"block": "b", "pid": os.getpid()})
            with patch.dict(preview["active"].__globals__, inspect=lambda _: {"block": {"window_id": "elsewhere"}}):
                self.assertEqual(preview["active"](directory), {})

    def test_dead_preview_skips_rex_inspect(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            preview["write"](directory / "pane", {"block": "b"})
            preview["write"](directory / "b.json", {"block": "b", "pid": 99999999})
            with patch.dict(preview["active"].__globals__, inspect=lambda _: self.fail("should not inspect dead pid")):
                self.assertEqual(preview["active"](directory), {})


@unittest.skipUnless(os.getenv("LIVE_REX") == "1", "needs a visible Rex tab")
class LivePreview(unittest.TestCase):
    def test_reuse_save_reload_and_close(self):
        _, anchor = preview["target"]()
        env = dict(os.environ, REX_BLOCK=anchor["block_id"])

        def run(*args):
            return subprocess.check_output([CLI, *args], text=True, env=env).strip()

        def status():
            return json.loads(run("status"))

        directory = preview["CACHE"] / anchor["window_id"]
        if preview["active"](directory):
            self.skipTest("tab already has a preview")
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "copy file.html"
            path.write_text("<p>First</p>")
            block = run("open", ROOT / "examples/login.html")
            try:
                self.assertEqual(run("open", path), block)
                before = status()
                self.assertEqual(before["path"], str(path))
                replacement = path.with_suffix(".new")
                replacement.write_text("<p>Second</p>")
                replacement.replace(path)
                deadline = time.monotonic() + 5
                after = status()
                while time.monotonic() < deadline:
                    if (after["loads"] > before["loads"] and after["visible"]
                            and after["snapshotLoad"] == after["loads"]):
                        break
                    time.sleep(0.2)
                    after = status()
                self.assertGreater(after["loads"], before["loads"])
                self.assertTrue(after["visible"])
                self.assertEqual(after["snapshotLoad"], after["loads"])
                subprocess.run(["swift", ROOT / "Tests/Focus.swift", str(after["pid"]),
                                block, anchor["block_id"]], check=True, env=env, timeout=20)
                self.assertEqual(run("reload"), block)
                self.assertGreater(status()["loads"], after["loads"])
                self.assertIn(block, [item["block"] for item in json.loads(run("list"))])
            finally:
                run("close")
            self.assertIsNone(preview["inspect"](block))
