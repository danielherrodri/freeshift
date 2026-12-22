"""Supervisor regressions. No Docker, model, network or local credentials required."""
from argparse import Namespace
import copy
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "relay"))
import develop as dev


def feature_plan():
    first = dict(id="A", title="Build", depends_on=[], budget=dict(max_attempts=2, timeout_seconds=90),
                 parts=[dict(name="double", path="relay/math_demo.py", operation="add", prompt="double x",
                             cases=[dict(args=[1], expected=2), dict(args=[0], expected=0)]),
                        dict(name="Check", path="tests/test_math_demo.py", operation="add",
                             module="math_demo", prompt="test doubling")])
    second = copy.deepcopy(first)
    second.update(id="B", depends_on=["A"])
    second["parts"][0]["operation"] = "replace"
    second["parts"][1]["name"] = "More"
    return dict(version=2, objective="Example", base_sha="a"*40, sources=["tests/test_base.py"],
                tasks=[first, second, dict(host=True, id="REVIEW", depends_on=["A", "B"])])


BASE = {"tests/test_base.py": "import unittest\n"}
ANSWERS = ["def double(x): return x+x",
           "class Check(unittest.TestCase):\n def test_one(self): self.assertEqual(math_demo.double(1),2)",
           "def double(x): return 2*x",
           "class More(unittest.TestCase):\n def test_zero(self): self.assertEqual(math_demo.double(0),0)"]


class Develop(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.plan = feature_plan()
        self.lab = self.root / "lab"
        self.path = self.root / "plan.json"
        self.path.write_bytes(dev.encode(self.plan))
        self.model = self.root / "model.gguf"
        self.model.write_bytes(b"GGUFfixture")
        self.args = Namespace(lab=self.lab, model=self.model, sha256=dev.weights(self.model),
                              approve=dev.digest(self.path.read_bytes()), step=False)
        baseline = patch.object(dev, "baseline", return_value=BASE)
        baseline.start()
        self.addCleanup(baseline.stop)
        dev.prepare(self.path, self.lab)

    def report(self):
        return dev.read_json(self.lab / "report.json")

    def test_scope_and_graph_refused(self):
        for changes in (dict(path="../bad.py"), dict(path="relay/develop.py"),
                        dict(path="relay/.env"), dict(operation="remove"), dict(cases=[]),
                        dict(hints={"CASE": "<|malformed"}), dict(verify_cmd="true")):
            data = feature_plan()
            data["tasks"][0]["parts"][0].update(changes)
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                dev.validate(data)
        for change in (dict(host=False), dict(depends_on=["A"])):
            data = feature_plan()
            data["tasks"][-1].update(change)
            with self.assertRaises(ValueError):
                dev.validate(data)

    def test_unexpected_top_level_code_and_wrong_target_are_rejected(self):
        part = self.plan["tasks"][0]["parts"][0]
        for code in ("print(1)", "def other(): return 2", "def double(x): return open(x)",
                     "def double(x): return x\nprint(1)", "def double(x):\n import os"):
            with self.assertRaises(ValueError):
                dev.source_block("", part, code)
        with self.assertRaises(ValueError):
            dev.source_block("", dict(part, operation="replace"), ANSWERS[0])

    def test_batch_replaces_definition_and_waits(self):
        with patch.object(dev, "complete", side_effect=ANSWERS) as model, \
                patch.object(dev, "verify", return_value=("PASS", None, 2)):
            self.assertEqual(dev.run(self.args), 0)
            self.assertEqual(dev.run(self.args), 0)
            self.assertEqual(model.call_count, 4)
        report = self.report()
        self.assertEqual(report["completed"], ["A", "B"])
        self.assertEqual(report["pending"], ["REVIEW"])
        self.assertEqual(report["status"], "waiting")
        self.assertEqual(len(report["files"]), 2)
        text = (self.lab / "snapshot-2/relay/math_demo.py").read_text()
        self.assertEqual(text.count("def double"), 1)
        self.assertIn("2 * x", text)
        self.assertEqual(dev.digest((self.lab / "candidate.patch").read_bytes()), report["patch_sha256"])

    def test_failed_multifile_work_does_not_replace_last_good_snapshot(self):
        with patch.object(dev, "complete", side_effect=ANSWERS + [ANSWERS[2]]) as model, \
                patch.object(dev, "verify", side_effect=[("PASS", None, 2), ("MUTATION", "double", 1),
                                                       ("CASE_2", "double", 2)]):
            self.assertEqual(dev.run(self.args), 1)
            self.assertEqual(model.call_count, 5)
        self.assertEqual(self.report()["status"], "blocked")
        self.assertEqual(self.report()["attempts"][-1]["reused"], ["More"])
        self.assertEqual((self.lab / "candidate.patch").read_bytes(), (self.lab / "A.patch").read_bytes())
        self.assertFalse((self.lab / "snapshot-2").exists())

    def test_resume_rejects_edit_or_symlink_before_inference(self):
        self.args.step = True
        with patch.object(dev, "complete", side_effect=ANSWERS[:2]), \
                patch.object(dev, "verify", return_value=("PASS", None, 2)):
            dev.run(self.args)
        file = self.lab / "snapshot-1/relay/math_demo.py"
        file.write_text("edited")
        with patch.object(dev, "complete", side_effect=self.fail):
            with self.assertRaises(ValueError):
                dev.run(self.args)
            (file.parent / "link.py").symlink_to(self.path)
            with self.assertRaisesRegex(ValueError, "linked evidence"):
                dev.run(self.args)

    def test_wrong_model_or_plan_stops(self):
        for field in ("sha256", "approve"):
            with patch.object(self.args, field, "bad"), self.assertRaises(ValueError):
                dev.run(self.args)
        self.assertFalse(self.report()["attempts"])

    def test_worker_never_receives_answers_and_mutation_fails(self):
        def fake(image, entry, args, mounts, deadline):
            self.assertEqual(dev.read_json(next(k for k, v in mounts.items() if v == "/cases.json")), [[1], [0]])
            return subprocess.CompletedProcess([], 0, dev.encode([[2, 0], [[2], [0]]]), b"")
        with patch.object(dev, "container", side_effect=fake):
            self.assertEqual(dev.verify(BASE, self.plan["tasks"][:1], 999)[0], "MUTATION")

    def test_zero_test_success_is_rejected(self):
        def fake(image, entry, args, mounts, deadline):
            return subprocess.CompletedProcess([], 0, dev.encode([[2, 0], [[1], [0]]]), b"Ran 0 tests")
        with patch.object(dev, "container", side_effect=fake):
            self.assertEqual(dev.verify(BASE, self.plan["tasks"][:1], 999)[0], "TEST")

    def test_crash_before_and_after_ref_publication(self):
        for position in ("before", "after"):
            with self.subTest(position=position):
                self.args.step = True
                self.args.lab = self.lab = self.root / position
                dev.prepare(self.path, self.lab)
                original = dev.evidence.git

                def crash(lab, *args, **kwargs):
                    if args[0] == "update-ref":
                        if position == "after":
                            original(lab, *args, **kwargs)
                        raise OSError("interrupted")
                    return original(lab, *args, **kwargs)

                with patch.object(dev.evidence, "git", side_effect=crash), \
                        patch.object(dev, "complete", side_effect=ANSWERS), \
                        patch.object(dev, "verify", return_value=("PASS", None, 2)):
                    with self.assertRaises(OSError):
                        dev.run(self.args)
                self.assertEqual(self.report()["completed"], [])
                self.assertTrue((self.lab / "transaction.json").exists())
                with patch.object(dev, "complete", side_effect=ANSWERS[2:]) as model, \
                        patch.object(dev, "verify", return_value=("PASS", None, 4)):
                    self.assertEqual(dev.run(self.args), 0)
                    self.assertEqual(dev.run(self.args), 0)
                    self.assertEqual(model.call_count, 2)
                self.assertEqual(original(self.lab, "rev-list", "--count", "refs/heads/candidate"), "2")
                self.assertEqual(self.report()["completed"], ["A", "B"])
                original(self.lab, "update-ref", "refs/heads/candidate", self.report()["attempts"][0]["commit"])
                with self.assertRaises(ValueError):
                    dev.run(self.args)

    def test_io_failure_before_journal_retries_without_accepting(self):
        self.args.step = True
        with patch.object(dev.evidence, "prepare_commit", side_effect=OSError("full")), \
                patch.object(dev, "complete", side_effect=ANSWERS), \
                patch.object(dev, "verify", return_value=("PASS", None, 2)):
            with self.assertRaises(OSError):
                dev.run(self.args)
        self.assertFalse(self.report()["completed"])
        with patch.object(dev, "complete", side_effect=ANSWERS), \
                patch.object(dev, "verify", return_value=("PASS", None, 2)):
            self.assertEqual(dev.run(self.args), 0)
        self.assertEqual(self.report()["completed"], ["A"])
        self.assertEqual(len(self.report()["attempts"]), 2)

    def test_two_disjoint_workers_reserve_only_one_attempt(self):
        from threading import Barrier
        barrier = Barrier(2)
        def generate(model, prompt, deadline):
            barrier.wait(timeout=3)
            return ANSWERS[1 if "unittest" in prompt else 0]
        self.args.workers, self.args.attempts = 2, 1
        with patch.object(dev, "complete", side_effect=generate), \
                patch.object(dev, "verify", return_value=("PASS", None, 2)):
            self.assertEqual(dev.run(self.args), 2)
        self.assertEqual(len(self.report()["attempts"]), 1)
        self.assertEqual(self.report()["pending"], ["B", "REVIEW"])

    def test_no_new_attempt_after_deadline(self):
        self.args.seconds = 0
        with patch.object(dev, "complete", side_effect=self.fail):
            self.assertEqual(dev.run(self.args), 2)
        self.assertFalse(self.report()["attempts"])

    def test_trivial_test_does_not_override_oracle(self):
        def wrong(image, entry, args, mounts, deadline):
            return subprocess.CompletedProcess([], 0, dev.encode([[0, 0], [[1], [0]]]), b"Ran 1 test")
        with patch.object(dev, "container", side_effect=wrong):
            self.assertEqual(dev.verify(BASE, self.plan["tasks"][:1], 999)[0], "CASE_1")

    def test_guidance_is_opt_in_and_respects_explicit_hints(self):
        part = self.plan["tasks"][0]["parts"][1]
        classic = dev.prompt(part, "", "TEST")
        self.assertNotIn("specified module", classic)
        self.assertIn("specified module", dev.prompt(part, "", "TEST", True))
        part["hints"] = {"TEST": "Reviewed advice."}
        guided = dev.prompt(part, "", "TEST", True)
        self.assertIn("Reviewed advice.", guided)
        self.assertNotIn("specified module", guided)
