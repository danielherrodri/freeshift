"""Build hook that embeds relay/, docker/, and examples/ inside the wheel."""
from pathlib import Path
import shutil

from setuptools import setup
from setuptools.command.build_py import build_py as _build_py

ROOT = Path(__file__).resolve().parent
SKIP_NAMES = {"__pycache__", "state", "relay.env", "models.conf", ".relay-clone"}


def _ignore(_directory, names):
    return [n for n in names if n in SKIP_NAMES or n.endswith(".pyc")]


class BuildWithAssets(_build_py):
    def run(self):
        super().run()
        target = Path(self.build_lib) / "freeshift" / "_bundled"
        if target.exists():
            shutil.rmtree(target)
        target.mkdir(parents=True, exist_ok=True)
        for folder in ("relay", "docker", "examples"):
            src = ROOT / folder
            if src.is_dir():
                shutil.copytree(src, target / folder, ignore=_ignore)


setup(cmdclass={"build_py": BuildWithAssets})
