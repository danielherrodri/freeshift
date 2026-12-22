"""Exercise the offline supervisor without a model, daemon or external network."""
import argparse
import hashlib
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "relay"))
import offline
import plan

cli = runpy.run_path(str(ROOT / "relay/freeshift"))
run = cli["run"]
answer = "state_of(status,d)=='done' or (state_of(status,d)=='skipped' and not tasks[d]['host'])"


class Offline(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        lab = Path(tmp.name)
        candidate = lab / "candidate"
        candidate.mkdir()
        self.file = candidate / "relay/queue.py"
        self.file.parent.mkdir()
        self.source = "a = " + plan.read_json(ROOT / "examples/self-plan.json")["tasks"][0]["edit"]["before"] + "\n"
        self.source = self.source * 2 + 'b = t.get("prompt") or t.get("spec")\n'
        self.file.write_text(self.source)
        def git(*args):
            return subprocess.check_output(["git", *args], cwd=candidate, text=True).strip()
        git("init", "-qb", "relay/self")
        git("add", "relay/queue.py")
        git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture")
        data = plan.read_json(ROOT / "examples/self-plan.json")
        data["base_sha"] = git("rev-parse", "HEAD")
        approval = plan.digest(plan.encode(data))
        cli["save"](lab / "plan.json", data)
        self.report = lab / "report.json"
        cli["save"](self.report, dict(status="prepared", attempts=[], plan=approval, base=data["base_sha"],
                    completed=[], id="GATE01", supervisor_sha256=cli["supervisor_digest"]()))
        model = lab / "model.gguf"
        model.write_bytes(b"GGUFfixture")
        self.args = argparse.Namespace(lab=lab, approve=approval, model=model,
                                       sha256=hashlib.sha256(model.read_bytes()).hexdigest())

    def test_rejected_edit_restored_and_retry_bounded(self):
        with patch.dict(run.__globals__, complete=lambda *a: answer, judge=lambda *a: "HOST-GATE"):
            self.assertEqual(run(self.args), 1)
            self.assertEqual(self.file.read_text(), self.source)
            self.assertEqual(plan.read_json(self.report)["status"], "retry")
            self.assertEqual(run(self.args), 1)
            with self.assertRaises(ValueError):
                run(self.args)
            self.assertEqual(plan.read_json(self.report)["status"], "blocked")
        self.assertFalse((self.args.lab / "candidate.patch").exists())

    def test_acceptance_leaves_patch_for_manual_review_only(self):
        with patch.dict(run.__globals__, complete=lambda *a: answer, judge=lambda *a: "PASS"):
            self.assertEqual(run(self.args), 0)
        report = plan.read_json(self.report)
        self.assertEqual(report["status"], "review")
        self.assertEqual(report["patch_sha256"], plan.digest((self.args.lab / "candidate.patch").read_bytes()))

    def test_mismatches_fail_before_inference(self):
        for key in ("approve", "sha256"):
            with patch.object(self.args, key, "wrong"), self.assertRaises(ValueError):
                run(self.args)
        self.file.write_text("changed")
        with self.assertRaises(ValueError):
            run(self.args)
        self.assertEqual(plan.read_json(self.report)["attempts"], [])

    def test_docker_policy(self):
        with patch("offline.subprocess.run") as call:
            offline.container(offline.ENGINE, "/app/llama-completion", [],
                              {self.args.model: "/model.gguf"}, time.monotonic() + 10)
            cmd = call.call_args.args[0]
            self.assertEqual(cmd[cmd.index("--network")+1], "none")
            self.assertEqual(cmd[cmd.index("--pull")+1], "never")
            self.assertIn("--read-only", cmd)
            self.assertTrue(cmd[cmd.index("-v")+1].endswith(":ro"))
            self.assertNotIn("-e", cmd)

    def test_wrong_or_empty_judge_output_fails(self):
        def run_case(*args):
            return subprocess.CompletedProcess([], 0, b"", b"")
        with patch("offline.container", side_effect=run_case):
            result = offline.judge(self.args.lab / "candidate", time.monotonic()+10)
        self.assertEqual(result, "HOST-GATE")

    def test_timeout_restores_candidate_and_records_attempt(self):
        def timed_out(*args):
            raise TimeoutError
        with patch.dict(run.__globals__, complete=lambda *a: answer, judge=timed_out):
            self.assertEqual(run(self.args), 1)
        self.assertEqual(self.file.read_text(), self.source)
        self.assertEqual(plan.read_json(self.report)["attempts"][0]["check"], "TIMEOUT")

    def test_malformed_response_cannot_execute(self):
        with patch.dict(run.__globals__, complete=lambda *a: "tasks.clear()", judge=self.fail):
            self.assertEqual(run(self.args), 1)
        self.assertEqual(self.file.read_text(), self.source)
        self.assertEqual(plan.read_json(self.report)["attempts"][0]["check"], "FORMAT")

    def batch(self):
        data = plan.read_json(ROOT / "examples/self-batch.json")
        report = plan.read_json(self.report)
        data["base_sha"] = report["base"]
        self.args.approve = plan.digest(plan.encode(data))
        report["plan"] = self.args.approve
        cli["save"](self.args.lab / "plan.json", data)
        cli["save"](self.report, report)

    def test_batch_retry_preserves_first_patch_then_waits_for_review(self):
        self.batch()
        prompts = []
        def model(_, prompt, deadline):
            prompts.append(prompt)
            return answer if len(prompts) == 1 else "t.get('spec') or t.get('prompt').strip()"
        checks = iter(["PASS", "NONBLANK-PROMPT", "PASS"])
        with patch.dict(run.__globals__, complete=model, judge=lambda *args: next(checks)):
            self.assertEqual(run(self.args), 0)
            accepted = self.file.read_bytes()
            self.assertEqual(run(self.args), 1)
            self.assertEqual(self.file.read_bytes(), accepted)
            self.assertEqual(run(self.args), 0)
            with self.assertRaisesRegex(ValueError, "waiting REVIEW"):
                run(self.args)
        self.assertNotIn("Replace:", prompts[1])
        self.assertIn("Replace:", prompts[2])
        report = plan.read_json(self.report)
        self.assertEqual(report["completed"], ["GATE01", "TEXT02"])
        self.assertEqual([a["number"] for a in report["attempts"]], [1, 1, 2])
        self.args.task = "REVIEW"
        self.args.patch_sha256 = "wrong"
        with self.assertRaisesRegex(ValueError, "patch mismatch"):
            cli["review"](self.args)
        self.args.patch_sha256 = report["patch_sha256"]
        cli["review"](self.args)
        self.assertEqual(plan.read_json(self.report)["status"], "review")
        with self.assertRaises(ValueError):
            cli["review"](self.args)

    def test_tampered_snapshot_or_plan_stops_before_model(self):
        self.batch()
        with patch.dict(run.__globals__, complete=lambda *a: answer, judge=lambda *a: "PASS"):
            self.assertEqual(run(self.args), 0)
        with patch.dict(run.__globals__, complete=self.fail):
            (self.args.lab / "GATE01.accepted.patch").write_bytes(b"edited")
            with self.assertRaisesRegex(ValueError, "accepted patch changed"):
                run(self.args)
            data = plan.read_json(self.args.lab / "plan.json")
            data["tasks"][1]["prompt"] = "other"
            cli["save"](self.args.lab / "plan.json", data)
            with self.assertRaisesRegex(ValueError, "approval mismatch"):
                run(self.args)

    def test_unsafe_scope_rejected_at_preparation(self):
        data = plan.read_json(ROOT / "examples/self-batch.json")
        task = data["tasks"][1]
        for key, value in (("read", ["other.py"]), ("write", ["tests/test_queue.py"]),
                           ("acceptance", ["HOST-GATE"]), ("edit", dict(task["edit"], include_anchor=0))):
            with patch.dict(task, {key: value}), self.assertRaises(ValueError):
                cli["reviewed_tasks"](data)

    def test_only_known_string_operations_allowed(self):
        edit = plan.read_json(ROOT / "examples/self-batch.json")["tasks"][1]["edit"]
        for code in ("t.clear()", "t.get('private')", "t.get('spec').lower()",
                     "t.get('prompt').strip('x')", "t.get('spec').__class__"):
            with self.subTest(code=code), self.assertRaises(ValueError):
                offline.replacement(self.source, edit, code)

    def test_host_cannot_be_skipped_by_rewriting_progress(self):
        self.batch()
        report = plan.read_json(self.report)
        report.update(completed=["GATE01", "TEXT02"], id="REVIEW", status="waiting")
        cli["save"](self.report, report)
        with self.assertRaisesRegex(ValueError, "inconsistent evidence"):
            cli["review"](self.args)
