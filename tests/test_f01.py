"""Black-box contracts for the queue. No credentials, services or checkout state."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
QUEUE = ROOT / "relay/queue.py"


class Compat(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.file = self.root / "queue.json"
        self.state = self.root / "state"
        self.env = dict(os.environ, RELAY_QUEUE=str(self.file), RELAY_STATE_DIR=str(self.state),
                        RELAY_SPECS_DIR=str(self.root / "specs"))

    def queue(self, *args, code=0):
        result = subprocess.run([sys.executable, QUEUE, *args], env=self.env,
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        return result.stdout.strip()

    def write(self, *tasks):
        self.file.write_text(json.dumps({"defaults": {"verify_cmd": "true"},
                                        "tasks": [dict({"prompt": "implement", "title": "t"}, **t)
                                                  for t in tasks]}))

    def test_skipping_a_review_never_opens_the_gate(self):
        self.write(dict(id="G", host=True), dict(id="A", depends_on=["G"]),
                   dict(id="B", depends_on=["A"], pool="qa"))
        original = self.file.read_bytes()
        self.queue("validate")
        self.queue("mark", "G", "skipped")
        self.assertEqual(self.queue("ready"), "")
        self.queue("next", code=3)
        self.queue("mark", "A", "skipped")
        self.assertEqual(self.queue("ready"), "")
        self.queue("next", code=3)
        self.queue("mark", "G", "done")
        self.assertEqual(self.queue("next"), "B")
        self.assertEqual(self.queue("ready"), "B qa")
        self.assertEqual(self.file.read_bytes(), original)

    def test_recovery_and_order(self):
        self.write(dict(id="B", pool="qa"), dict(id="A"), dict(id="C", depends_on=["A"]))
        self.queue("mark", "B", "running", "--attempt")
        self.queue("recover")
        self.assertEqual(self.queue("ready"), "B qa\nA code")
        self.assertEqual(json.loads((self.state / "status.json").read_text())["B"]["attempts"], 1)

    def test_malformed_and_unknown_dependencies_do_not_write_state(self):
        for bad in ({"depends_on": ["X"]}, {"depends_on": ["A"]}, {"depends_on": 5},
                    {"id": "../A"}, {"max_attempts": True}, {"host": "false"}, {"spec": "../q"}):
            self.write({"id": "A", **bad})
            self.queue("validate", code=1)
            self.assertFalse(self.state.exists())

    def test_blank_prompt_requires_a_valid_spec(self):
        for prompt in (" ", "\t\n", "", None, 7, True):
            self.write(dict(id="A", prompt=prompt))
            self.queue("validate", code=1)
        (self.root / "specs").mkdir()
        (self.root / "specs/OK.md").write_text("Synthetic task")
        self.write(dict(id="A", prompt=" ", spec="OK"), dict(id="B", prompt=" work "))
        self.queue("validate")

    def test_deep_reverse_order_does_not_exhaust_call_stack(self):
        self.write(*(dict(id=str(n), depends_on=[str(n-1)] if n else []) for n in range(1600, -1, -1)))
        self.queue("validate")
        self.assertEqual(self.queue("next"), "0")

def ready(tasks):
    fixture = Compat()
    fixture.setUp()
    try:
        fixture.write(*tasks)
        fixture.queue("validate")
        return fixture.queue("ready")
    finally:
        fixture.doCleanups()


class TestF01(unittest.TestCase):

    def test_ready(self):
        self.assertEqual(ready([{'id': 'A', 'host': True}, {'id': 'B', 'depends_on': ['A']}]), '')
        self.assertEqual(ready([{'id': 'X', 'pool': 'qa'}, {'id': 'Y', 'pool': 'core'}]), 'X qa\nY core')
