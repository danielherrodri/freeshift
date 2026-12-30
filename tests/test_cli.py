"""Unit tests for the PyPI CLI wrapper (`freeshift`)."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from freeshift import VERSION
from freeshift import cli


class CliTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)

    def _init_repo(self, name: str) -> Path:
        repo = self.work / name
        repo.mkdir(parents=True, exist_ok=True)
        subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
        return repo

    def _run_cli(self, *args: str, cwd: Path | None = None) -> subprocess.CompletedProcess:
        env = os.environ.copy()
        existing = env.get("PYTHONPATH", "")
        env["PYTHONPATH"] = str(ROOT) + (os.pathsep + existing if existing else "")
        return subprocess.run(
            [sys.executable, "-m", "freeshift", *args],
            cwd=cwd or self.work,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_version_matches_package(self):
        res = self._run_cli("--version")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(res.stdout.strip(), f"freeshift {VERSION}")

    def test_install_update_and_queue_commands(self):
        repo = self._init_repo("app")
        res = self._run_cli("install", cwd=repo)
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)

        relay = repo / "ops" / "relay"
        for rel in (
            "watchdog.sh",
            "lib.sh",
            "queue.py",
            "freeshift",
            "offline.py",
            "plan.py",
            "bootstrap.sh",
            "doctor.sh",
            "publish.sh",
            "notify.sh",
            "models.conf",
            "relay.env",
            "Dockerfile.worker",
            "TASKS_QUEUE.json",
            "specs/SPEC-01.md",
            ".gitignore",
        ):
            self.assertTrue((relay / rel).exists(), f"missing {rel}")

        # Second plain install must refuse without changing files.
        (relay / "relay.env").write_text("RELAY_MAX_HOURS=3\n", encoding="utf-8")
        (relay / "models.conf").write_text("code m/one\n", encoding="utf-8")
        (relay / "Dockerfile.worker").write_text("FROM scratch\n", encoding="utf-8")
        (relay / "specs" / "SPEC-01.md").write_text("custom spec\n", encoding="utf-8")
        (relay / "lib.sh").write_text("stale\n", encoding="utf-8")
        (relay / "state").mkdir()
        (relay / "state" / "status.json").write_text("{}", encoding="utf-8")

        refused = self._run_cli("install", cwd=repo)
        self.assertNotEqual(refused.returncode, 0)
        self.assertEqual((relay / "lib.sh").read_text(encoding="utf-8"), "stale\n")

        # --update refreshes code while keeping user-owned files intact.
        updated = self._run_cli("install", "--update", cwd=repo)
        self.assertEqual(updated.returncode, 0, updated.stdout + updated.stderr)
        self.assertEqual((relay / "lib.sh").read_bytes(), (ROOT / "relay" / "lib.sh").read_bytes())
        self.assertEqual((relay / "relay.env").read_text(encoding="utf-8"), "RELAY_MAX_HOURS=3\n")
        self.assertEqual((relay / "models.conf").read_text(encoding="utf-8"), "code m/one\n")
        self.assertEqual((relay / "Dockerfile.worker").read_text(encoding="utf-8"), "FROM scratch\n")
        self.assertEqual((relay / "specs" / "SPEC-01.md").read_text(encoding="utf-8"), "custom spec\n")
        self.assertEqual((relay / "state" / "status.json").read_text(encoding="utf-8"), "{}")

        # Queue subcommands resolve ops/relay automatically inside the repo.
        for sub in ("validate", "summary"):
            qres = self._run_cli(sub, cwd=repo)
            self.assertEqual(qres.returncode, 0, qres.stdout + qres.stderr)
        prompt_res = self._run_cli("prompt", "T01", cwd=repo)
        self.assertEqual(prompt_res.returncode, 0, prompt_res.stdout + prompt_res.stderr)
        self.assertIn("custom spec", prompt_res.stdout)

    def test_refuses_outside_git_and_path_traversal(self):
        plain = self.work / "plain"
        plain.mkdir()
        self.assertNotEqual(cli.install_into_repo(cwd=plain), 0)
        self.assertFalse((plain / "ops").exists())

        repo = self._init_repo("guard")
        for bad_dir in ("../escape", "/tmp/escape", "ops/../escape", "C:/escape"):
            self.assertNotEqual(cli.install_into_repo(bad_dir, cwd=repo), 0, bad_dir)
        self.assertFalse((self.work / "escape").exists())

    def test_dir_and_no_examples(self):
        repo = self._init_repo("custom")
        res = self._run_cli("install", "--dir", "tools/fs", "--no-examples", cwd=repo)
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertTrue((repo / "tools" / "fs" / "watchdog.sh").is_file())
        self.assertFalse((repo / "tools" / "fs" / "TASKS_QUEUE.json").exists())


if __name__ == "__main__":
    unittest.main()
