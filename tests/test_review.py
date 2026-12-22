"""F19 local CLI, including interrupted and untrusted evidence."""
import copy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "relay"))
from review import review, render


class ReviewTests(unittest.TestCase):
    def setUp(self):
        self.data = dict(status="review", attempts=[dict(task="A", number=1, check="PASS", seconds=3)],
                         base="a"*40, completed=["A"], files=["relay/demo.py"], api_spend_usd=0)

    def test_status_and_decision(self):
        for state, decision in (("waiting", "human"), ("review", "inspect"), ("blocked", "repair"),
                                ("running", "wait"), ("retry", "retry"), ("paused", "wait")):
            data = dict(self.data, status=state, pending=[] if state == "review" else ["B"])
            self.assertEqual(review(data)["decision"], decision)
        for changes in (dict(attempts=[]), dict(pending=["B"]), dict(attempts=[dict(check="REGRESSION")])):
            self.assertEqual(review(dict(self.data, **changes))["status"], "paused")

    def test_failure_first_with_original_order_preserved(self):
        self.data["attempts"].extend([dict(task="B", check="REGRESSION"),
                                     dict(task="C", check="TIMEOUT"), dict(task="B", check="PASS")])
        before = copy.deepcopy(self.data)
        result = review(self.data)
        self.assertEqual([r["task"] for r in result["attempts"]], ["B", "C", "A", "B"])
        self.assertEqual(result["regressions"], 1)
        self.assertEqual(before, self.data)

    def test_redaction_and_cost(self):
        marker = "UNTRUSTED_RAW_TEXT"
        self.data["attempts"][0].update(stderr=marker, model_sha256=marker, generated=[marker])
        self.data.update(stdout=marker, files=["../" + marker, "/tmp/" + marker, "tests/test_ok.py"])
        result = review(self.data)
        self.assertNotIn(marker, render(result) + json.dumps(result))
        self.assertEqual(result["files"], ["tests/test_ok.py"])
        self.assertEqual(result["api_spend_usd"], 0)
        for unknown in (None, -1, True, "unknown", float("inf")):
            self.assertIsNone(review(dict(self.data, api_spend_usd=unknown))["api_spend_usd"])

    def test_cli_formats_and_invalid_report(self):
        with tempfile.TemporaryDirectory() as d:
            file = Path(d) / "report.json"
            file.write_text(json.dumps(self.data))
            cmd = [sys.executable, str(ROOT / "relay/review.py"), "--lab", d]
            self.assertIn("# FreeShift", subprocess.check_output(cmd, text=True))
            data = json.loads(subprocess.check_output(cmd + ["--format", "json"]))
            self.assertEqual(data, review(self.data))
            file.write_text("not JSON")
            result = subprocess.run(cmd, capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn(b"Traceback", result.stderr)
