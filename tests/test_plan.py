import copy
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "relay"))
import plan
import offline

EXAMPLE = ROOT / "examples/self-plan.json"


class Contracts(unittest.TestCase):
    def setUp(self):
        self.data = plan.read_json(EXAMPLE)
        self.task = self.data["tasks"][0]

    def test_data_only(self):
        for k, v in (("id", "../Z"), ("read", ["/tmp/foo"]), ("write", [".git/config"]),
                     ("write", ["relay.env"]), ("write", ["ops/relay/queue.py"]),
                     ("acceptance", []), ("acceptance", ["UNDEFINED"]), ("verify_cmd", "true"),
                     ("max_attempts", 1), ("depends_on", ["UNKNOWN"]), ("depends_on", ["GATE01"]),
                     ("budget", dict(max_attempts=True, timeout_seconds=1))):
            data = copy.deepcopy(self.data)
            data["tasks"][0][k] = v
            with self.subTest(k=k, v=v), self.assertRaises(ValueError):
                plan.compile_plan(data)
        with self.assertRaises(ValueError):
            plan.unique([("a", 1), ("a", 2)])

    def test_collision(self):
        self.data["tasks"].append(dict(self.task, id="X"))
        self.assertEqual(plan.inspect(self.data)["conflicts"], [["GATE01", "X"]])

    def test_compile_and_validate(self):
        with tempfile.TemporaryDirectory() as d:
            outputs = []
            for name in ("a", "b"):
                target = Path(d) / name
                cmd = [sys.executable, ROOT / "relay/plan.py", "compile", EXAMPLE, "--out", target]
                subprocess.run(cmd, capture_output=True, check=True)
                self.assertNotEqual(subprocess.run(cmd, capture_output=True).returncode, 0)
                queue = target / "TASKS_QUEUE.json"
                outputs.append(queue.read_bytes())
                env = dict(os.environ, RELAY_QUEUE=str(queue), RELAY_SPECS_DIR=str(target / "specs"))
                def run(*args):
                    return subprocess.run([sys.executable, ROOT / "relay/queue.py", *args], env=env,
                                          capture_output=True, text=True)
                self.assertEqual(run("validate").returncode, 0)
                self.assertNotEqual(run("validate", "--legacy").returncode, 0)
                self.assertIn("HOST-GATE", run("prompt", "GATE01").stdout)
                (target / "specs/GATE01.md").write_text("edited")
                self.assertNotEqual(run("validate").returncode, 0)
            self.assertEqual(*outputs)

    def test_markdown_is_unwrapped_only_for_a_single_code_fragment(self):
        code = "status != 'blocked'"
        for response in (code, f"`{code}`", f"```python\n{code}\n```"):
            self.assertEqual(offline.unwrap(response), code)
        for extra in (f"Then `{code}`", f"`{code}`\n`False`"):
            self.assertEqual(offline.unwrap(extra), extra)

    def test_model_output_is_data(self):
        source = "if OLD:\n    pass\n"
        edit = dict(before="OLD", count=1)
        self.assertIn("state_of", offline.replacement(source, edit, "state_of(status,d)=='done'"))
        for answer in ("print(1)", "tasks.clear()", "pass", "tasks.__class__", "True; pass", ""):
            with self.subTest(answer=answer), self.assertRaises(ValueError):
                offline.replacement(source, edit, answer)
        with self.assertRaises(ValueError):
            offline.replacement(source, dict(edit, count=2), "True")

    def test_offline_cli_rejects_spend(self):
        result = subprocess.run([sys.executable, ROOT / "relay/freeshift", "run", "--budget", "1"],
                                capture_output=True, text=True)
        self.assertIn("invalid choice", result.stderr)
