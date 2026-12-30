"""Unified CLI for freeshift (PyPI / uvx / pipx)."""
from __future__ import annotations

import argparse
import os
import shutil
import stat
import subprocess
import sys
from pathlib import Path, PurePosixPath

from . import VERSION

QUEUE_COMMANDS = frozenset({
    "validate",
    "summary",
    "next",
    "ready",
    "pools",
    "get",
    "prompt",
    "mark",
    "unblock",
    "recover",
    "reset",
})

OFFLINE_COMMANDS = frozenset({
    "models",
    "improve",
    "run",
    "review",
    "report",
})

LOCAL_CONFIG_NAMES = frozenset({"models.conf", "relay.env", ".relay-clone"})


def _asset_root() -> Path:
    """Return bundled assets inside a wheel, or the repository root in a checkout."""
    pkg_dir = Path(__file__).resolve().parent
    bundled = pkg_dir / "_bundled"
    if (bundled / "relay" / "watchdog.sh").is_file():
        return bundled
    repo_root = pkg_dir.parent
    if (repo_root / "relay" / "watchdog.sh").is_file():
        return repo_root
    raise RuntimeError("freeshift runtime assets not found (expected relay/watchdog.sh)")


def _git_root(cwd: Path | None = None) -> Path:
    cmd = ["git", "rev-parse", "--show-toplevel"]
    res = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, check=False)
    if res.returncode != 0 or not res.stdout.strip():
        raise RuntimeError("run this inside your project's git repo")
    return Path(res.stdout.strip()).resolve()


def _validate_rel_dir(raw_dir: str) -> PurePosixPath:
    if not raw_dir or raw_dir.startswith("/") or raw_dir.startswith("\\"):
        raise ValueError("--dir must be a path inside the repo, like ops/relay")
    if len(raw_dir) >= 2 and raw_dir[1] == ":" and raw_dir[0].isalpha():
        raise ValueError("--dir must be a path inside the repo, like ops/relay")
    normalized = raw_dir.replace("\\", "/")
    rel = PurePosixPath(normalized)
    if rel.is_absolute() or any(part == ".." for part in rel.parts) or not rel.parts:
        raise ValueError("--dir must be a path inside the repo, like ops/relay")
    return rel


def _chmod_exec(path: Path) -> None:
    if os.name == "nt" or not path.is_file():
        return
    mode = path.stat().st_mode
    path.chmod(mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def install_into_repo(
    rel_dir: str = "ops/relay",
    *,
    update: bool = False,
    examples: bool = True,
    cwd: Path | None = None,
) -> int:
    """Install or update freeshift inside the current Git repository."""
    try:
        rel = _validate_rel_dir(rel_dir)
    except ValueError as exc:
        print(f"freeshift: {exc}", file=sys.stderr)
        return 1

    try:
        root = _git_root(cwd)
    except FileNotFoundError:
        print("freeshift: git is required", file=sys.stderr)
        return 1
    except RuntimeError as exc:
        print(f"freeshift: {exc}", file=sys.stderr)
        return 1

    dest = (root / Path(*rel.parts)).resolve()
    try:
        dest.relative_to(root)
    except ValueError:
        print("freeshift: --dir must be a path inside the repo, like ops/relay", file=sys.stderr)
        return 1

    if dest.exists() and not update:
        print(
            f"freeshift: {rel.as_posix()} already exists. Use --update to refresh the code and keep your files.",
            file=sys.stderr,
        )
        return 1
    if not dest.exists() and update:
        print(f"freeshift: nothing to update at {rel.as_posix()}", file=sys.stderr)
        return 1

    src = _asset_root()
    relay_src = src / "relay"
    dest.mkdir(parents=True, exist_ok=True)

    for entry in sorted(relay_src.iterdir()):
        if not entry.is_file():
            continue
        if entry.name in LOCAL_CONFIG_NAMES or entry.name.endswith(".pyc"):
            continue
        target = dest / entry.name
        shutil.copy2(entry, target)
        if entry.suffix == ".sh" or entry.name == "freeshift":
            _chmod_exec(target)

    # User-owned files: created once, never overwritten.
    models_dest = dest / "models.conf"
    if not models_dest.exists():
        shutil.copy2(relay_src / "models.conf.example", models_dest)
    env_dest = dest / "relay.env"
    if not env_dest.exists():
        shutil.copy2(relay_src / "relay.env.example", env_dest)
    dockerfile_src = src / "docker" / "Dockerfile.worker"
    dockerfile_dest = dest / "Dockerfile.worker"
    if dockerfile_src.is_file() and not dockerfile_dest.exists():
        shutil.copy2(dockerfile_src, dockerfile_dest)

    if examples:
        queue_example = src / "examples" / "TASKS_QUEUE.json"
        queue_dest = dest / "TASKS_QUEUE.json"
        if queue_example.is_file() and not queue_dest.exists():
            shutil.copy2(queue_example, queue_dest)
        specs_example = src / "examples" / "specs"
        specs_dest = dest / "specs"
        if specs_example.is_dir() and not specs_dest.exists():
            shutil.copytree(specs_example, specs_dest)

    if update:
        print(f"freeshift: updated the code in {rel.as_posix()} (your config, queue and specs are unchanged)")
        return 0

    d = rel.as_posix()
    print(f"freeshift installed in {d}")
    print()
    print("Next:")
    print(f"  1. Put real model ids in {d}/models.conf   (OpenCode: opencode models)")
    print(f"  2. Write your queue: {d}/TASKS_QUEUE.json and {d}/specs/")
    print(f"     python3 {d}/queue.py validate")
    print("  3. Build the sandbox image (add what your verify_cmd needs to the Dockerfile):")
    print(f"     docker build -f {d}/Dockerfile.worker -t freeshift-worker:latest .")
    print(f'     git add {d} && git commit -m "Add freeshift"')
    print(f"  4. bash {d}/bootstrap.sh --base main")
    return 0


def _cmd_install(args: list[str]) -> int:
    parser = argparse.ArgumentParser(
        prog="freeshift install",
        description="Install or update freeshift inside the current git repository.",
    )
    parser.add_argument("--dir", default="ops/relay", help="Target path inside the repo (default: ops/relay)")
    parser.add_argument("--update", action="store_true", help="Refresh relay code while keeping your config and queue")
    parser.add_argument("--no-examples", action="store_true", help="Skip the example queue and specs")
    ns = parser.parse_args(args)
    return install_into_repo(ns.dir, update=ns.update, examples=not ns.no_examples)


def _cmd_queue(command: str, args: list[str]) -> int:
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--dir", dest="relay_dir", default=None)
    ns, rest = parser.parse_known_args(args)

    src = _asset_root()
    queue_py = src / "relay" / "queue.py"
    env = os.environ.copy()

    # Resolve defaults from the project's relay directory when not explicitly overridden.
    relay_dir: Path | None = None
    if ns.relay_dir:
        relay_dir = Path(ns.relay_dir).resolve()
    else:
        try:
            candidate = _git_root() / "ops" / "relay"
            if candidate.is_dir():
                relay_dir = candidate
        except (FileNotFoundError, RuntimeError):
            relay_dir = None

    if relay_dir is not None:
        env.setdefault("RELAY_QUEUE", str(relay_dir / "TASKS_QUEUE.json"))
        env.setdefault("RELAY_SPECS_DIR", str(relay_dir / "specs"))
        env.setdefault("RELAY_STATE_DIR", str(relay_dir / "state"))

    res = subprocess.run([sys.executable, str(queue_py), command, *rest], env=env, check=False)
    return res.returncode


def _cmd_offline(command: str, args: list[str]) -> int:
    if os.name == "nt":
        print(
            "freeshift: offline runner commands require a POSIX environment (Linux/WSL2 with Docker).",
            file=sys.stderr,
        )
        return 1
    src = _asset_root()
    relay_dir = src / "relay"
    offline_cli = relay_dir / "freeshift"
    env = os.environ.copy()
    existing_py = env.get("PYTHONPATH", "")
    env["PYTHONPATH"] = str(relay_dir) + (os.pathsep + existing_py if existing_py else "")
    res = subprocess.run([sys.executable, str(offline_cli), command, *args], env=env, check=False)
    return res.returncode


def _print_help() -> None:
    print(f"freeshift {VERSION} — a night shift for coding agents")
    print()
    print("Usage:")
    print("  freeshift --version")
    print("  freeshift install [--dir ops/relay] [--update] [--no-examples]")
    print("  freeshift <queue-cmd> [--dir PATH] [args...]")
    print("  freeshift <offline-cmd> [args...]")
    print()
    print("Queue commands (cross-platform):")
    print("  " + ", ".join(sorted(QUEUE_COMMANDS)))
    print()
    print("Offline lab commands (Linux/WSL2 + Docker):")
    print("  " + ", ".join(sorted(OFFLINE_COMMANDS)))
    print()
    print("The overnight supervisor (bootstrap.sh, doctor.sh, watchdog.sh) requires POSIX")
    print("(Linux/WSL2 with bash 4+, git, flock, timeout, and Docker).")


def main(argv: list[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if not args or args[0] in ("-h", "--help", "help"):
        _print_help()
        return 0
    if args[0] in ("-V", "--version", "version"):
        print(f"freeshift {VERSION}")
        return 0
    cmd, rest = args[0], args[1:]
    if cmd in ("install", "init"):
        return _cmd_install(rest)
    if cmd in QUEUE_COMMANDS:
        return _cmd_queue(cmd, rest)
    if cmd in OFFLINE_COMMANDS:
        return _cmd_offline(cmd, rest)
    print(f"freeshift: unknown command '{cmd}'. Run 'freeshift --help' for usage.", file=sys.stderr)
    return 1
