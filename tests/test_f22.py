import unittest


def unchanged(before, after):
    return all(k in after and after[k] == v for k, v in before.items())


class TestF22(unittest.TestCase):

    def test_unchanged(self):
        self.assertEqual(unchanged({'queue': 'a'}, {'queue': 'a', 'new': 'b'}), True)
        self.assertEqual(unchanged({'queue': 'a'}, {}), False)

    def test_install_reinstall_and_validate_without_network(self):
        import os
        from pathlib import Path
        import subprocess
        import sys
        import tempfile
        source = Path(__file__).resolve().parents[1]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = dict(os.environ, FREESHIFT_SRC=str(source))
            def call(*args):
                return subprocess.run(args, cwd=root, env=env, check=True, capture_output=True)
            call("git", "init", "-q")
            call("bash", source / "install.sh", "--no-examples")
            relay = root / "ops/relay"
            (relay / "models.conf").write_text("# local test\n")
            (relay / "state").mkdir()
            (relay / "state/status.json").write_text("{}")
            call(sys.executable, relay / "plan.py", "compile", source / "examples/plan/three.json",
                 "--out", root / "compiled")
            env.update(RELAY_QUEUE=str(root / "compiled/TASKS_QUEUE.json"),
                       RELAY_SPECS_DIR=str(root / "compiled/specs"))
            def snapshot():
                return {name: (relay / name).read_bytes()
                        for name in ("models.conf", "state/status.json", "relay.env")}
            before = snapshot()
            for _ in range(2):
                call("bash", source / "install.sh", "--no-examples", "--update")
                call(sys.executable, relay / "queue.py", "validate")
                self.assertTrue(unchanged(before, snapshot()))
            self.assertFalse(call("git", "remote").stdout)
