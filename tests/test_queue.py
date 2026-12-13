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

    def test_unblock_cleans_counters_and_err_files(self):
        self.write({"defaults": {"verify_cmd": "true"}, "tasks": [
            {"id": "T01", "title": "a", "prompt": "x"},
            {"id": "T02", "title": "b", "prompt": "x"},
            {"id": "T03", "title": "c", "prompt": "x"}]})
        # Simulate real model failures and blocked states.
        for tid in ("T01", "T02", "T03"):
            self.run_q("mark", tid, "running", "--attempt", "--model", "m/one", "--fail-model", "m/one")
            self.run_q("mark", tid, "running", "--attempt", "--model", "m/two", "--fail-model", "m/two")
            self.run_q("mark", tid, "blocked", "--note", f"failed; see state/{tid}.err")

        # Inject legacy counter keys and create .err files + a partial patch.
        state_dir = self.dir / "state"
        status_path = state_dir / "status.json"
        st = json.loads(status_path.read_text(encoding="utf-8"))
        st["T01"]["failures"] = {"m/one": 2}
        st["T01"]["failed_models"] = ["m/one"]
        status_path.write_text(json.dumps(st, indent=2) + "\n", encoding="utf-8")

        (state_dir / "T01.err").write_text("err 1\n", encoding="utf-8")
        (state_dir / "T01-merge.err").write_text("err 1 merge\n", encoding="utf-8")
        (state_dir / "T02.err").write_text("err 2\n", encoding="utf-8")
        (state_dir / "T03.err").write_text("err 3\n", encoding="utf-8")
        (state_dir / "partial").mkdir(parents=True, exist_ok=True)
        partial_patch = state_dir / "partial" / "T01-1-m_one.patch"
        partial_patch.write_text("diff --git a/x b/x\n", encoding="utf-8")

        # Unknown id and invalid combinations are rejected without modifying state.
        self.assertNotEqual(self.run_q("unblock", "NOPE").returncode, 0)
        self.assertNotEqual(self.run_q("unblock", "T01", "--all").returncode, 0)

        # Unblock multiple specific IDs: T01 and T02 cleaned; T03 untouched; partial preserved.
        r = self.run_q("unblock", "T01", "T02")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("unblocked T01", r.stdout)
        self.assertIn("unblocked T02", r.stdout)

        st_after = json.loads(status_path.read_text(encoding="utf-8"))
        for tid in ("T01", "T02"):
            self.assertEqual(st_after[tid]["status"], "pending")
            self.assertEqual(st_after[tid]["attempts"], 0)
            for key in ("model_failures", "failures", "failed_models", "last_model"):
                self.assertNotIn(key, st_after[tid])
        self.assertFalse((state_dir / "T01.err").exists())
        self.assertFalse((state_dir / "T01-merge.err").exists())
        self.assertFalse((state_dir / "T02.err").exists())
        self.assertTrue(partial_patch.exists(), "state/partial patches must be preserved")

        # T03 must still be blocked with its failure counters and .err intact.
        self.assertEqual(st_after["T03"]["status"], "blocked")
        self.assertEqual(st_after["T03"]["model_failures"], {"m/one": 1, "m/two": 1})
        self.assertTrue((state_dir / "T03.err").exists())

        # Now unblock --all clears T03 too.
        r2 = self.run_q("unblock", "--all")
        self.assertEqual(r2.returncode, 0, r2.stderr)
        st_final = json.loads(status_path.read_text(encoding="utf-8"))
        self.assertEqual(st_final["T03"]["status"], "pending")
        self.assertEqual(st_final["T03"]["attempts"], 0)
        self.assertNotIn("model_failures", st_final["T03"])
        self.assertNotIn("last_model", st_final["T03"])
        self.assertFalse((state_dir / "T03.err").exists())

    def test_prompt_includes_spec_and_verify(self):
        self.write({"defaults": {"verify_cmd": "make test"}, "tasks": [
            {"id": "T01", "title": "a", "spec": "SPEC-01", "prompt": "do it"}]})
        out = self.run_q("prompt", "T01").stdout
        self.assertTrue(out.startswith("# Task T01: a"))
        self.assertIn("# spec one", out)
        self.assertIn("make test", out)

    def test_reset_clears_status_and_cooldown(self):
        self.write({"defaults": {"verify_cmd": "true"}, "tasks": [
            {"id": "T01", "title": "a", "prompt": "x"}]})
        self.run_q("mark", "T01", "blocked", "--note", "nope")
        state_dir = self.dir / "state"
        cooldown = state_dir / "cooldown.json"
        cooldown.write_text('{"m/bad": {"fast_fails": 0, "until": 9999999999}}\n', encoding="utf-8")
        r = self.run_q("reset")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("model cooldown cleared", r.stdout)
        self.assertFalse(cooldown.exists())
        self.assertFalse((state_dir / "status.json").exists())
        self.assertTrue(any(p.name.startswith("status.") and p.suffix == ".json" for p in state_dir.iterdir()))


if __name__ == "__main__":
    unittest.main()
