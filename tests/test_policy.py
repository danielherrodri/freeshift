"""Acceptance controls independent of generated unittest classes."""
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "relay"))
import contracts
import metrics
import models
import plan
import privacy
import redact
import routing
import scope


class Policy(unittest.TestCase):
    def test_contract_boundaries(self):
        good = dict(max_attempts=3, timeout_seconds=1200)
        self.assertTrue(contracts.valid_budget(good))
        for bad in (True, 0, None, 1.5, "1"):
            for field in good:
                self.assertFalse(contracts.valid_budget(dict(good, **{field: bad})))
        self.assertEqual(contracts.shared_paths([{"read": ["x"], "write": ["x"]}]), [])
        self.assertEqual(contracts.shared_paths([{"read": ["x"]}, {"write": ["x"]}]), ["x"])
        document = plan.read_json(ROOT / "examples/plan/three.json")
        self.assertEqual(len(plan.compile_plan(document)[0]["tasks"]), 3)
        document["constraints"].append("deny:relay/queue.py")
        with self.assertRaisesRegex(ValueError, "contradicts"):
            plan.compile_plan(document)

    def test_git_metadata_cannot_expand_scope(self):
        def approve(header, path):
            return scope.staged((header + "\0" + path + "\0").encode(), ["a", "guard"], {"guard"})
        self.assertTrue(approve(":100644 100644 a b M", "a"))
        for header, path in [(":100644 100644 a b R100", "a\0guard"),
                             (":000000 100644 0 b A", "b"), (":100644 100755 a b M", "a"),
                             (":100644 120000 a b T", "a"), (":100644 100644 a b M", "guard")]:
            self.assertFalse(approve(header, path))

    def test_sanitized_diagnostics(self):
        marker = "https://example.invalid/?marker=synthetic"
        record = redact.safe_diagnostic(marker, "test_queue", 1)
        self.assertNotIn(marker, json.dumps(record))
        self.assertEqual(record["test"], "test_queue")
        self.assertIsNone(redact.safe_diagnostic("TEST", marker, marker)["test"])

    def test_route_never_sends_to_alias_or_remote(self):
        def fake(path):
            return models.PINNED[path.name][2]
        with patch("offline.weights", side_effect=fake), patch.object(Path, "is_file", return_value=True):
            local = list(models.inventory(ROOT))
        self.assertEqual(len(local), 2)
        model = local[0]
        for bad in (dict(provider="remote"), dict(alias="free"), dict(fallback="network"),
                    dict(endpoint="https://example.invalid"), dict(host=True), dict(license=None),
                    dict(agy=True), dict(sha256="unknown"), dict(cost=None)):
            self.assertFalse(privacy.allow(dict(model, **bad)))
        self.assertIsNone(routing.select(local, [], 10, 100)[0])
        self.assertIsNone(routing.select(local, [], 2800, 9000)[0])
        self.assertEqual(routing.select(local, [], 2800, 20)[0], model)
        scores = [dict(split="calibration", model=m["sha256"], results=[
            dict(case=str(n), status="PASS" if i else "FAIL", seconds=5) for n in range(10)])
            for i, m in enumerate(local)]
        self.assertEqual(routing.select(local, scores, 2800, 20)[0]["id"], local[1]["id"])
        for record in scores:
            record["split"] = "evaluation"
        self.assertEqual(routing.select(local, scores, 2800, 20)[0], model)

    def test_benchmark_splits_and_negative_control(self):
        import runpy
        bench = runpy.run_path(str(ROOT / "bench/run.py"))
        exercises = bench["exercises"]
        warmup = exercises("calibration", 42)
        reserved = exercises("evaluation", 42)
        fresh = exercises("holdout", 42)
        self.assertEqual(len(fresh), 20)
        self.assertEqual(len({c[0] for c in warmup + reserved + fresh}), 50)
        self.assertEqual(len(warmup), 10)
        self.assertEqual(len(reserved), 20)
        self.assertEqual(len({c[0] for c in warmup + reserved}), 30)
        self.assertEqual(warmup, exercises("calibration", 42))
        for result in (True, False):
            data = bench["measure"](None, "calibration", 42, lambda *a: "fixture",
                                    lambda *a: result)
            self.assertEqual(data["accepted"], 10 if result else 0)
        self.assertIsNone(metrics.known_cost([0, None]))

    def test_reader_concurrency_with_writer_exclusion(self):
        def job(i, read, write):
            return dict(id=i, read=read, write=write, depends_on=[])
        batch = [job(1, ["a"], []), job(2, [], ["a"]), job(3, ["a"], [])]
        self.assertEqual([j["id"] for j in scope.independent(batch, [], 2)], [1, 3])

    def test_standalone_journal_import_does_not_rely_on_discovery_order(self):
        import subprocess
        result = subprocess.run([sys.executable, "-E", "-s", "-c",
                                 "from relay import evidence, routing, privacy, offline"],
                                cwd=ROOT, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
