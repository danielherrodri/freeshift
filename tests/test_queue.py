"""Unit tests for relay/queue.py. Run: python3 -m unittest discover tests"""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

QUEUE_PY = Path(__file__).resolve().parent.parent / "relay" / "queue.py"


class QueueTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        (self.dir / "specs").mkdir()
        (self.dir / "specs" / "SPEC-01.md").write_text("# spec one\n")
        self.env = {**os.environ,
                    "RELAY_QUEUE": str(self.dir / "q.json"),
                    "RELAY_SPECS_DIR": str(self.dir / "specs"),
                    "RELAY_STATE_DIR": str(self.dir / "state")}

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, data):
        (self.dir / "q.json").write_text(json.dumps(data))

    def run_q(self, *args):
        return subprocess.run([sys.executable, str(QUEUE_PY), *args],
                              env=self.env, capture_output=True, text=True)

    def test_valid_queue(self):
        self.write({"defaults": {"verify_cmd": "true"}, "tasks": [
            {"id": "T01", "title": "a", "spec": "SPEC-01"},
            {"id": "T02", "title": "b", "prompt": "x", "depends_on": ["T01"]}]})
        r = self.run_q("validate")
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("2 tasks, 1 specs, 0 errors", r.stdout)

    def test_errors_are_reported(self):
        self.write({"tasks": [
            {"id": "T01", "title": "a", "spec": "SPEC-99"},
            {"id": "T01", "title": "dup", "prompt": "x", "verify_cmd": "true"},
            {"id": "T02", "title": "c", "prompt": "x", "verify_cmd": "true", "depends_on": ["T03"]},
            {"id": "T03", "title": "d", "prompt": "x", "verify_cmd": "true", "depends_on": ["T02"]}]})
        r = self.run_q("validate")
        self.assertEqual(r.returncode, 1)
        for needle in ("duplicate id", "SPEC-99", "dependency cycle"):
            self.assertIn(needle, r.stdout)

    def test_next_respects_dependencies_and_host_tasks(self):
        self.write({"defaults": {"verify_cmd": "true"}, "tasks": [
            {"id": "H1", "title": "host", "prompt": "x", "host": True},
            {"id": "T01", "title": "a", "prompt": "x", "depends_on": ["H1"]},
            {"id": "T02", "title": "b", "prompt": "x"}]})
        self.assertEqual(self.run_q("next").stdout.strip(), "T02")
        self.run_q("mark", "T02", "done")
        self.assertEqual(self.run_q("next").returncode, 3)
        self.run_q("mark", "H1", "done")
        self.assertEqual(self.run_q("next").stdout.strip(), "T01")

    def test_ready_lists_every_runnable_task_with_its_pool(self):
        self.write({"defaults": {"verify_cmd": "true"}, "tasks": [
            {"id": "T01", "title": "a", "prompt": "x"},
            {"id": "T02", "title": "b", "prompt": "x", "pool": "docs"},
            {"id": "T03", "title": "c", "prompt": "x", "depends_on": ["T01"]},
            {"id": "H1", "title": "host", "prompt": "x", "host": True}]})
        self.assertEqual(self.run_q("ready").stdout.split("\n")[:2], ["T01 code", "T02 docs"])
        self.run_q("mark", "T01", "running")
        self.assertEqual(self.run_q("ready").stdout.strip(), "T02 docs")
        self.run_q("mark", "T01", "done")
        self.assertEqual(self.run_q("ready").stdout.strip().split("\n"), ["T02 docs", "T03 code"])

    def test_unblock_and_recover(self):
        self.write({"defaults": {"verify_cmd": "true"}, "tasks": [
            {"id": "T01", "title": "a", "prompt": "x"},
            {"id": "T02", "title": "b", "prompt": "x"}]})
        self.run_q("mark", "T01", "blocked", "--note", "nope")
        self.run_q("mark", "T02", "running")
        self.run_q("recover")
        self.run_q("unblock", "--all")
        self.assertIn("pending=2", self.run_q("summary").stdout)

    def test_prompt_includes_spec_and_verify(self):
        self.write({"defaults": {"verify_cmd": "make test"}, "tasks": [
            {"id": "T01", "title": "a", "spec": "SPEC-01", "prompt": "do it"}]})
        out = self.run_q("prompt", "T01").stdout
        self.assertTrue(out.startswith("# Task T01: a"))
        self.assertIn("# spec one", out)
        self.assertIn("make test", out)


if __name__ == "__main__":
    unittest.main()
