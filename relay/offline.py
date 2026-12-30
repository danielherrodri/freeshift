"""Offline execution primitives. No model-controlled paths, commands, URLs or Git operations."""
import ast
import hashlib
import json
import os
import re
import subprocess
import tempfile
import time
import uuid
from pathlib import Path

if __package__:
    from .plan import require
else:
    from plan import require
if __package__:
    from .guidance import role
else:
    from guidance import role

ENGINE = "ghcr.io/ggml-org/llama.cpp@sha256:187ddcffd9739170801ea42e03e25ed22335e7cbe56adbbad02a0774ffb5f6cb"
WORKER = "ghcr.io/danielherrodri/freeshift-worker@sha256:87172cd12b5d1c3b8613474a2160a45ef1018257658c18f13dcdc8dc83438740"


def weights(path):
    model = Path(path).resolve(strict=True)
    require(model.is_file() and model.suffix.lower() == ".gguf", "expected a local GGUF file")
    sha = hashlib.sha256()
    with model.open("rb") as f:
        require(f.read(4) == b"GGUF", "bad GGUF header")
        sha.update(b"GGUF")
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            sha.update(chunk)
    return sha.hexdigest()


def container(image, entry, args, mounts, deadline):
    """Run without any external service, inherited secrets, writable host files or network."""
    name = "freeshift-" + uuid.uuid4().hex
    cmd = ["docker", "--host", "unix:///var/run/docker.sock", "run", "--rm", "--pull", "never", "--name", name,
           "--network", "none", "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
           "--user", f"{os.getuid()}:{os.getgid()}", "--read-only", "--cpus", "1",
           "--memory", "2800m", "--pids-limit", "96", "--tmpfs", "/tmp:size=64m,mode=1777",
           "--entrypoint", entry]
    for source, dest in mounts.items():
        require(":" not in str(source), "invalid bind path")
        cmd.extend(["-v", f"{source.resolve(strict=True)}:{dest}:ro"])
    if image not in {ENGINE, WORKER}:
        raise ValueError("unapproved offline image")
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TimeoutError
    try:
        result = subprocess.run(cmd + [image] + args, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                timeout=remaining)
    except (subprocess.TimeoutExpired, KeyboardInterrupt) as exc:
        subprocess.run(["docker", "--host", "unix:///var/run/docker.sock", "rm", "-f", name], capture_output=True, timeout=10)
        if isinstance(exc, KeyboardInterrupt):
            raise
        raise TimeoutError from exc
    if result.returncode in (125, 126, 127, 137):
        raise RuntimeError("container unavailable, timed out or out of memory")
    return result


def complete(model, prompt, deadline, language='python'):
    """Qwen ChatML. Input via private file, never process arguments."""
    require(len(prompt.encode()) < 3000, "split the edit into a smaller prompt")
    with tempfile.TemporaryDirectory() as tmp:
        context = Path(tmp) / "prompt"
        context.write_text("<|im_start|>system\n" + role(language) +
                           "<|im_end|>\n<|im_start|>user\n" + prompt +
                           "<|im_end|>\n<|im_start|>assistant\n", encoding="utf-8")
        result = container(ENGINE, "/app/llama-completion",
                           ["-m", "/model.gguf", "-f", "/prompt", "-t", "1", "-c", "4096",
                            "-n", "512", "--temp", "0", "--no-warmup", "--no-display-prompt",
                            "--no-conversation"], {model: "/model.gguf", context: "/prompt"}, deadline)
    if result.returncode:
        raise RuntimeError("local model failed")
    response = result.stdout.decode().split("[end of text]")[0].strip()
    return unwrap(response)


def unwrap(response):
    """Accept one code block or inline span. Never extract code from prose."""
    inline = re.fullmatch(r"`([^`\n]+)`", response)
    if inline:
        return inline[1].strip()
    match = re.fullmatch(r"```(?:python|py)?\s*([\s\S]*?)\s*```", response)
    return (match[1] if match else response).strip()


def task_get(node):
    return (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
            and isinstance(node.func.value, ast.Name) and node.func.value.id == "t"
            and node.func.attr == "get" and len(node.args) == 1
            and isinstance(node.args[0], ast.Constant) and node.args[0].value in ("prompt", "spec")
            and not node.keywords)


def replacement(source, edit, answer):
    """Allow only a Python boolean expression, with no arbitrary calls."""
    require(source.count(edit["before"]) == edit["count"], "stale edit anchor")
    require(answer and len(answer) <= 1500, "empty or oversized response")
    try:
        tree = ast.parse(answer, mode="eval")
        text_edit = edit["before"] == 't.get("prompt") or t.get("spec")'
        names = {"t", "str", "isinstance"} if text_edit else {"state_of", "tasks", "status", "d"}
        for node in ast.walk(tree):
            require(isinstance(node, (ast.Expression, ast.Name, ast.Load, ast.BoolOp, ast.UnaryOp,
                                      ast.Not, ast.And, ast.Or, ast.Compare, ast.Eq, ast.NotEq,
                                      ast.Is, ast.IsNot, ast.Constant, ast.Subscript, ast.Call, ast.Attribute)),
                    "unsupported expression")
            if isinstance(node, ast.Call):
                func = node.func
                allowed = (isinstance(func, ast.Name) and func.id == "state_of" and len(node.args) == 2)
                if text_edit:
                    allowed = (task_get(node) or
                               (isinstance(func, ast.Name) and func.id == "isinstance"
                                and len(node.args) == 2 and task_get(node.args[0])
                                and isinstance(node.args[1], ast.Name) and node.args[1].id == "str") or
                               (isinstance(func, ast.Attribute) and func.attr == "strip"
                                and task_get(func.value) and not node.args))
                require(allowed and not node.keywords, "unsupported call")
            if isinstance(node, ast.Attribute):
                require(text_edit and ((node.attr == "strip" and task_get(node.value)) or
                        (node.attr == "get" and isinstance(node.value, ast.Name)
                         and node.value.id == "t")), "unsupported attribute")
            if isinstance(node, ast.Name):
                require(node.id in names, "unsupported variable")
        # Re-emit the parsed expression so comments or trailing syntax cannot leak into the file.
        updated = source.replace(edit["before"], "(" + ast.unparse(tree) + ")")
        ast.parse(updated)
        require(updated != source, "unchanged file")
        return updated
    except SyntaxError as exc:
        raise ValueError("invalid Python") from exc


def judge(candidate, deadline, checks=()):
    """External assertions on real CLI responses. Only fixture data reaches the candidate."""
    queue = candidate / "relay" / "queue.py"
    with tempfile.TemporaryDirectory() as tmp:
        fixtures = Path(tmp)
        (fixtures / "queue.py").write_bytes(queue.read_bytes())
        first = dict(id="A", title="a", prompt="x", verify_cmd="true")
        second = dict(first, id="B", depends_on=["A"])

        def invoke(action, rows, status):
            (fixtures / "TASKS_QUEUE.json").write_text(json.dumps({"tasks": rows}))
            (state / "status.json").write_text(json.dumps({"A": {"status": status}}))
            return container(WORKER, "python3", ["-IB", "/fixture/queue.py", action],
                             {fixtures: "/fixture"}, deadline)

        state = fixtures / "state"
        state.mkdir()
        # queue.py uses state/status.json by default.
        for host, status, expected in [(True, "skipped", b""), (True, "done", b"B code"),
                                       (False, "skipped", b"B code"), (False, "pending", b"A code"),
                                       (False, "blocked", b"")]:
            rows = [dict(first, host=host), second]
            for action in ("ready", "next"):
                r = invoke(action, rows, status)
                want = expected if action == "ready" else expected.partition(b" ")[0]
                if r.returncode != (3 if action == "next" and not want else 0) or r.stdout.strip() != want:
                    return "HOST-GATE" if host else "QUEUE-ORDER"
        if "NONBLANK-PROMPT" in checks:
            (fixtures / "specs").mkdir()
            (fixtures / "specs" / "OK.md").write_text("Synthetic spec")
            for value in ("   ", "\t\n", "", None, 7, True):
                result = invoke("validate", [dict(first, prompt=value)], "pending")
                if result.returncode != 1 or b"ERROR" not in result.stdout:
                    return "NONBLANK-PROMPT"
            spec_only = dict(id="S", title="s", spec="OK", verify_cmd="true")
            for row in (spec_only, dict(first, prompt="  go  "), dict(spec_only, prompt=" ")):
                if invoke("validate", [row], "pending").returncode:
                    return "NONBLANK-PROMPT"
        valid = invoke("validate", [first, second], "pending")
        if valid.returncode:
            return "QUEUE-ORDER"
        cycle = invoke("validate", [dict(first, depends_on=["B"]), second], "pending")
        if cycle.returncode != 1 or b"dependency cycle" not in cycle.stdout:
            return "QUEUE-CYCLE"
    mounts = {candidate / "tests": "/work/tests", candidate / "relay": "/work/relay"}
    pkg_dir = candidate / "freeshift"
    if pkg_dir.is_dir() and not pkg_dir.is_symlink():
        mounts[pkg_dir] = "/work/freeshift"
    docs_dir = candidate / "docs"
    if docs_dir.is_dir() and not docs_dir.is_symlink():
        for doc in docs_dir.rglob("*"):
            if doc.is_file() and not doc.is_symlink() and not any(p.is_symlink() for p in doc.parents if p != candidate):
                rel = doc.relative_to(candidate).as_posix()
                mounts[doc] = "/work/" + rel
    for name in ("install.sh", "docker/Dockerfile.worker", "README.md", "README.es.md",
                 "SECURITY.md", "CONTRIBUTING.md", "pyproject.toml",
                 "bench/run.py", "bench/fixtures/cases.json", "bench/fixtures/holdout.json"):
        fixture = candidate / name
        if fixture.is_file() and not fixture.is_symlink() and not fixture.parent.is_symlink():
            mounts[fixture] = "/work/" + name
    for name in ("self-plan.json", "self-batch.json", "plan/three.json", "self-development.json"):
        example = candidate / "examples" / name
        if example.is_file() and not example.is_symlink() and not example.parent.is_symlink():
            mounts[example] = "/work/examples/" + name
    result = container(WORKER, "python3", ["-IB", "-m", "unittest", "discover", "-s", "/work/tests"],
                       mounts, deadline)
    if result.returncode or not re.search(rb"Ran [1-9]\d* tests?", result.stderr):
        return "UNIT"
    return "PASS"


def benchmark(model):
    """Compare behaviour, not the spelling of a generated answer. Never run it on the host."""
    cases = [
        ("is exactly 'pending'", {"pending"}),
        ("equals 'done' or equals 'skipped'", {"done", "skipped"}),
        ("does not equal 'blocked'", {"done", "skipped", "running", "pending"}),
    ]
    results = []
    for condition, expected in cases:
        start = time.monotonic()
        prompt = (f"Write a Python boolean expression that is true when status {condition}. "
                  "status is a string. Return one Python expression only. No assignments, return or explanations.")
        answer = complete(model, prompt, start + 90)
        outcome = "FORMAT"
        try:
            expr = replacement("OLD", {"before": "OLD", "count": 1}, answer)
        except ValueError:
            pass
        else:
            with tempfile.TemporaryDirectory() as tmp:
                program = Path(tmp) / "case.py"
                program.write_text("for status in ['done', 'skipped', 'running', 'pending', 'blocked']:\n"
                                   f"    if {expr}: print(status)\n", encoding="utf-8")
                result = container(WORKER, "python3", ["-IB", "/case.py"], {program: "/case.py"}, start + 90)
                ok = not result.returncode and set(result.stdout.decode().splitlines()) == expected
                outcome = "PASS" if ok else "BEHAVIOUR"
        results.append({"case": condition, "check": outcome, "seconds": round(time.monotonic()-start, 2)})
    return results
