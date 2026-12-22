"""Develop reviewed Python features across files in an offline, disposable snapshot."""
import argparse
from threading import Thread
from budget import available
from models import inventory
from routing import select
import ast
import difflib
import fcntl
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import evidence
import scope
from evidence import atomic
from judge import counts_match
from guidance import feedback
from recovery import strategy
from redact import safe_diagnostic
from context import paths
from offline import ENGINE, WORKER, complete, container, weights
from plan import IDENT, digest, encode, read_json, require

ROOT = Path(__file__).resolve().parents[1]
SOURCE = re.compile(r"(?:relay/[a-z][a-z0-9_]*|tests/test_[a-z0-9_]+)\.py")
RESERVED = {"relay/develop.py", "relay/freeshift", "relay/offline.py", "relay/plan.py"}
NAME = re.compile(r"[A-Za-z][A-Za-z0-9_]{0,60}")


def manifest(files):
    return digest(encode({path: digest(text.encode()) for path, text in files.items()}))


def supervisor():
    names = [*ROOT.joinpath("relay").glob("*.py"), ROOT / "relay/freeshift"]
    return manifest({p.name: p.read_text() for p in names})


def valid_name(x):
    return isinstance(x, str) and NAME.fullmatch(x)


def validate(plan):
    require(set(plan) == {"version", "base_sha", "objective", "sources", "tasks"}
            and type(plan["version"]) is int and plan["version"] == 2
            and re.fullmatch("[a-f0-9]{40}", plan["base_sha"])
            and isinstance(plan["objective"], str) and plan["objective"].strip(), "invalid feature plan")
    sources = plan["sources"]
    require(isinstance(sources, list) and len(sources) == len(set(sources)) <= 64
            and all(SOURCE.fullmatch(p) and p not in RESERVED for p in sources)
            and any(p.startswith("tests/") for p in sources), "invalid regression sources")
    tasks = plan["tasks"]
    require(isinstance(tasks, list) and 2 <= len(tasks) <= 64, "expected tasks and a final review")
    seen = set()
    for index, t in enumerate(tasks):
        tid = t["id"]
        require(IDENT.fullmatch(tid) and tid not in seen and isinstance(t["depends_on"], list)
                and set(t["depends_on"]) <= seen, "duplicate task or unordered dependency")
        if index == len(tasks) - 1:
            require(set(t) == {"id", "depends_on", "host"} and t["host"] is True
                    and set(t["depends_on"]) == seen, "last task must review the entire batch")
            continue
        seen.add(tid)
        require(set(t) == {"id", "title", "depends_on", "parts", "budget"}
                and isinstance(t["title"], str) and t["title"].strip(), "unexpected task fields")
        b = t["budget"]
        require(set(b) == {"max_attempts", "timeout_seconds"} and all(type(v) is int for v in b.values())
                and 1 <= b["max_attempts"] <= 3 and 1 <= b["timeout_seconds"] <= 1200, "bad budget")
        parts = t["parts"]
        require(isinstance(parts, list) and 2 <= len(parts) <= 16, "expected production and test code")
        kinds = set()
        symbols = set()
        for p in parts:
            require(p["name"] not in symbols, "duplicate symbol in task")
            symbols.add(p["name"])
            path = p["path"]
            test = path.startswith("tests/")
            kinds.add(test)
            require(SOURCE.fullmatch(path) and path not in RESERVED and valid_name(p["name"])
                    and p["operation"] in ("add", "replace") and (not test or p["operation"] == "add"),
                    "invalid edit scope")
            require(isinstance(p["prompt"], str) and p["prompt"].strip()
                    and len(p["prompt"].encode()) <= 2000 and "<|" not in p["prompt"], "invalid instruction")
            fields = {"path", "name", "operation", "prompt"}
            if "hints" in p:
                hints = p["hints"]
                require(isinstance(hints, dict) and hints.keys() <= {"MUTATION", "FORMAT", "TEST", "CALL", "CASE"}
                        and all(isinstance(h, str) and 0 < len(h.encode()) <= 500 and "<|" not in h
                                for h in hints.values()), "invalid repair hints")
                fields.add("hints")
            if test:
                require(set(p) == fields | {"module"} and valid_name(p["module"]), "invalid test module")
            else:
                require(set(p) == fields | {"cases"} and isinstance(p["cases"], list)
                        and 2 <= len(p["cases"]) <= 64, "missing independent checks")
                for c in p["cases"]:
                    require(isinstance(c["args"], list) and (set(c) == {"args", "expected"} or
                            (set(c) == {"args", "contains"} and isinstance(c["contains"], list)
                             and c["contains"] and all(isinstance(s, str) and s for s in c["contains"]))),
                            "bad test case")
        require(kinds == {True, False}, "include code and tests")
    return tasks


def baseline(plan):
    files = {}
    for path in paths(plan["sources"], []):
        git = ["git", "-C", str(ROOT)]
        rows = subprocess.check_output(git + ["ls-tree", plan["base_sha"], "--", path]).split()
        require(len(rows) == 4 and rows[0] in (b"100644", b"100755") and rows[1] == b"blob",
                "missing or unsafe source")
        content = subprocess.check_output(git + ["cat-file", "blob", rows[2].decode()])
        require(len(content) <= 262144 and content.endswith(b"\n"), "unsupported source size or ending")
        files[path] = content.decode()
    for t in plan["tasks"][:-1]:
        for p in t["parts"]:
            if p["path"] not in files:
                require(not subprocess.check_output(["git", "-C", str(ROOT), "ls-tree",
                            plan["base_sha"], "--", p["path"]]), "existing target missing from sources")
    return files


def patch(base, files):
    lines = []
    for path in sorted(files):
        old = base.get(path, "")
        if files[path] == old:
            continue
        lines.append(f"diff --git a/{path} b/{path}\n")
        if path not in base:
            lines.append("new file mode 100644\n")
        lines.extend(difflib.unified_diff(old.splitlines(True), files[path].splitlines(True),
                     "a/" + path if path in base else "/dev/null", "b/" + path))
    return "".join(lines).encode()


def source_block(before, p, answer):
    """Accept a single definition. The model never chooses its path or runs on the host."""
    require(0 < len(answer) < 8000, "SIZE")
    tree = ast.parse(answer)
    is_test = p["path"].startswith("tests/")
    kind = ast.ClassDef if is_test else ast.FunctionDef
    require(len(tree.body) == 1 and isinstance(tree.body[0], kind)
            and tree.body[0].name == p["name"], "DEFINITION")
    node = tree.body[0]
    for n in ast.walk(node):
        require(not isinstance(n, (ast.Import, ast.ImportFrom, ast.Global, ast.Nonlocal))
                and not getattr(n, "decorator_list", []), "SCOPE")
        if isinstance(n, ast.Name):
            require(n.id not in {"open", "exec", "eval", "compile", "breakpoint", "input",
                                 "globals", "locals", "getattr", "setattr", "delattr"}
                    and not n.id.startswith("__"), "SCOPE")
        if isinstance(n, ast.Attribute):
            require(not n.attr.startswith("__"), "SCOPE")
    if is_test:
        require(len(node.bases) == 1 and ast.unparse(node.bases[0]) == "unittest.TestCase"
                and any(isinstance(m, ast.FunctionDef) and m.name.startswith("test_")
                        for m in node.body)
                and any(isinstance(m, ast.Call) and isinstance(m.func, ast.Attribute)
                        and m.func.attr.startswith("assert") for m in ast.walk(node)), "TEST")
    existing = [n for n in ast.parse(before).body if getattr(n, "name", None) == node.name]
    code = ast.unparse(node) + "\n"
    if p["operation"] == "replace":
        require(len(existing) == 1 and isinstance(existing[0], kind)
                and not existing[0].decorator_list, "ANCHOR")
        lines = before.splitlines(keepends=True)
        text = "".join(lines[:existing[0].lineno-1]) + code + "".join(lines[existing[0].end_lineno:])
    else:
        require(not existing, "DUPLICATE")
        if is_test and not before:
            before = ("import sys\nimport unittest\nfrom pathlib import Path\n\n"
                      "sys.path.insert(0, str(Path(__file__).resolve().parents[1]))\n"
                      "from relay import " + p["module"] + "\n")
        text = (before.rstrip() + "\n\n\n" if before else "") + code
    require(text != before, "UNCHANGED")
    ast.parse(text)
    return text


def prompt(p, before, failure, guided=False):
    hint = ("Return only class " + p["name"] + "(unittest.TestCase). Already imported unittest and "
            + p["module"] + ". Use self.assertEqual. " if "module" in p else
            "Return only the full Python function def " + p["name"] + ". ")
    if p["operation"] == "replace":
        matches = [n for n in ast.parse(before).body if getattr(n, "name", None) == p["name"]]
        require(len(matches) == 1, "missing symbol")
        hint += "Existing function:\n" + ast.unparse(matches[0]) + "\n"
    repair = p.get("hints", {}).get(failure.split("_")[0])
    result = hint + (repair or p["prompt"]) + " No imports, markdown or explanations."
    if repair:
        return result
    if failure == "MUTATION":
        result += "\nReturn a new value. Never modify the input or its members."
    elif failure:
        result += "\nPrevious attempt failed " + failure + ". "
        if guided:
            result += feedback(failure.split("_")[0]) + " "
        result += "Return exactly one definition."
    require(len(result.encode()) < 3000, "context too long")
    return result


def materialize(root, files):
    for name, source in files.items():
        target = root / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(source, encoding="utf-8")


# No expected answer, plan, model, Docker socket or writable checkout inside the worker.
CALL = """import sys,json,importlib
sys.path.insert(0, '/work')
fn=getattr(importlib.import_module(sys.argv[1]),sys.argv[2])
with open('/cases.json') as f: args=json.load(f)
answers=[fn(*a) for a in args]
print(json.dumps([answers,args],allow_nan=False))
"""
UNIT = """import sys,unittest
sys.path.insert(0,'/work')
sys.path.insert(1,'/work/tests')
if len(sys.argv)>2:
    suite=unittest.defaultTestLoader.loadTestsFromName(sys.argv[1]+'.'+sys.argv[2])
else:
    suite=unittest.defaultTestLoader.discover('/work/tests',pattern=sys.argv[1])
r=unittest.TextTestRunner().run(suite)
sys.exit(0 if r.wasSuccessful() and r.testsRun and not r.skipped else 1)
"""


# Candidate output stays in a size-limited tmpfs until the child terminates.
BOUNDED = """import resource,subprocess,sys,tempfile
resource.setrlimit(resource.RLIMIT_FSIZE,(131072,131072))
with tempfile.TemporaryFile() as out,tempfile.TemporaryFile() as err:
    r=subprocess.run([sys.executable,'-IB','-c',*sys.argv[1:]],stdout=out,stderr=err)
    for source,target in [(out,sys.stdout.buffer),(err,sys.stderr.buffer)]:
        source.seek(0)
        target.write(source.read(131072))
    sys.exit(1 if r.returncode else 0)
"""


def verify(files, tasks, deadline):
    count = 0
    with tempfile.TemporaryDirectory() as d:
        work = Path(d) / "tree"
        materialize(work, files)
        cases = Path(d) / "cases.json"
        def worker(code, args, mounts):
            return container(WORKER, "python3", ["-IB", "-c", BOUNDED, code, *args],
                             {work: "/work", **mounts}, deadline)
        for t in tasks:
            for p in t["parts"]:
                if "cases" not in p:
                    continue
                cases.write_bytes(encode([c["args"] for c in p["cases"]]))
                result = worker(CALL, ["relay." + Path(p["path"]).stem, p["name"]], {cases: "/cases.json"})
                try:
                    answers, after = json.loads(result.stdout)
                    if encode(after) != cases.read_bytes():
                        return "MUTATION", p["name"], count
                except (ValueError, TypeError, UnicodeError):
                    answers = None
                if result.returncode or not isinstance(answers, list) or len(answers) != len(p["cases"]):
                    return "CALL", p["name"], count
                for index, (answer, case) in enumerate(zip(answers, p["cases"])):
                    count += 1
                    if "expected" in case:
                        ok = encode(answer) == encode(case["expected"])
                    else:
                        ok = isinstance(answer, str) and all(s in answer for s in case["contains"])
                    if not ok:
                        return f"CASE_{index+1}", p["name"], count
        for p in tasks[-1]["parts"]:
            if "module" in p:
                result = worker(UNIT, [Path(p["path"]).stem, p["name"]], {})
                if result.returncode or not re.search(rb"Ran [1-9]\d* test", result.stderr):
                    return "TEST", p["name"], count
        result = worker(UNIT, ["test*.py"], {})
        if result.returncode or not re.search(rb"Ran [1-9]\d* test", result.stderr):
            return "REGRESSION", None, count
    expected = sum(len(p.get("cases", [])) for t in tasks for p in t["parts"])
    require(counts_match(expected, count, 0), "incomplete oracle")
    return "PASS", None, count


def prepare(path, lab):
    plan = read_json(path)
    tasks = validate(plan)
    require(ROOT != lab and ROOT not in lab.parents, "lab must be outside checkout")
    base = baseline(plan)
    lab.mkdir(mode=0o700)
    atomic(lab / "plan.json", encode(plan))
    report = {"plan": digest(encode(plan)), "base": plan["base_sha"], "supervisor": supervisor(),
              "tree": manifest(base), "status": "prepared", "completed": [], "attempts": [],
              "pending": [t["id"] for t in tasks], "id": tasks[0]["id"], "api_spend_usd": 0, "files": []}
    atomic(lab / "report.json", encode(report))
    print("Review plan.json. Plan SHA-256", report["plan"])


def restore(lab, plan, report, approval):
    tasks = validate(plan)
    require(digest(encode(plan)) == approval == report["plan"] and report["supervisor"] == supervisor()
            and report["base"] == plan["base_sha"], "approval, supervisor or base mismatch")
    base = baseline(plan)
    files = base.copy()
    i = len(report["completed"])
    ids = [t["id"] for t in tasks]
    require(report["completed"] == ids[:i] == [a["task"] for a in report["attempts"] if a["check"] == "PASS"]
            and report["pending"] == ids[i:] and i < len(tasks) and report["id"] == ids[i], "bad history")
    if not i:
        require(not (lab / "candidate.patch").exists(), "unexpected patch")
    if i:
        snapshot = lab / ("snapshot-" + str(i))
        require(not snapshot.is_symlink() and snapshot.is_dir(), "missing snapshot")
        files = {}
        for file in snapshot.rglob("*"):
            require(not file.is_symlink(), "linked evidence")
            if not file.is_dir():
                name = file.relative_to(snapshot).as_posix()
                require(SOURCE.fullmatch(name) and file.is_file(), "unexpected evidence")
                files[name] = file.read_text()
        require(patch(base, files) == (lab / "candidate.patch").read_bytes()
                and digest(patch(base, files)) == report["patch_sha256"], "patch mismatch")
    require(manifest(files) == report["tree"], "source changed")
    evidence.verify_history(lab, report, files)
    return base, files, i


def generate(task, files, cache, args, last, entry, deadline):
    """Reserve read/write paths before dispatch. Only the supervisor applies the resulting edits."""
    jobs = [dict(id=i, depends_on=[], write=[p["path"]], read=[])
            for i, p in enumerate(task["parts"]) if i not in cache]

    def ask(job):
        k = job["id"]
        part = task["parts"][k]
        question = prompt(part, files.get(part["path"], ""), last, getattr(args, "guided_retries", False))
        answer = complete(args.model, question, deadline)
        return k, answer, {"path": part["path"], "name": part["name"],
                           "prompt_sha256": digest(question.encode()),
                           "answer_sha256": digest(answer.encode())}

    workers = getattr(args, "workers", 1)
    while jobs:
        wave = scope.independent(jobs, [], workers)
        outcomes = {}

        def run_part(job):
            try:
                outcomes[job["id"]] = ask(job)
            except Exception as exc:
                outcomes[job["id"]] = exc

        threads = [Thread(target=run_part, args=(job,)) for job in wave]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        for job in wave:
            result = outcomes[job["id"]]
            if isinstance(result, Exception):
                raise result
            k, answer, record = result
            entry["generated"].append(record)
            cache[k] = answer
        jobs = [j for j in jobs if j not in wave]


def attempt(args, plan, report, base, files, index, cache):
    lab = args.lab
    task = plan["tasks"][index]
    budget = task["budget"]
    n = evidence.next_attempt(report["attempts"], task["id"])
    require(n <= budget["max_attempts"], "attempts exhausted")
    start = time.monotonic()
    deadline = min(start + budget["timeout_seconds"], args.deadline)
    last = report["attempts"][-1]["check"] if n > 1 else ""
    entry = {"task": task["id"], "number": n, "model_sha256": args.sha256,
             "engine": ENGINE, "worker": WORKER, "check": "INFRA", "generated": []}
    report["attempts"].append(entry)
    report["status"] = "running"
    atomic(lab / "report.json", encode(report))
    entry["reused"] = [task["parts"][k]["name"] for k in cache]
    stage = files.copy()
    try:
        generate(task, files, cache, args, last, entry, deadline)
        for k, part in enumerate(task["parts"]):
            path, symbol = part["path"], part["name"]
            before = stage.get(path, "")
            try:
                stage[path] = source_block(before, part, cache[k])
            except (SyntaxError, ValueError, RecursionError):
                cache.pop(k)
                entry.update(check="FORMAT", failed=symbol)
                return False
        check, symbol, count = verify(stage, plan["tasks"][:index+1], deadline)
        entry["cases"] = count
        if check != "PASS":
            entry.update(check=check, failed=symbol)
            for k, part in enumerate(task["parts"]):
                if symbol is None or symbol == part["name"]:
                    cache.pop(k, None)
            return False
        changed = [p for p in stage if stage[p] != files.get(p)]
        require(scope.permitted(changed, [p["path"] for p in task["parts"]], RESERVED),
                "unauthorized changes")
        changes = patch(base, stage)
        require(changes and len(changes) <= 256000, "oversize or empty patch")
        snapshot = lab / ("snapshot-" + str(index + 1))
        snapshot.mkdir(mode=0o700)
        materialize(snapshot, stage)
        report["completed"].append(report["pending"].pop(0))
        report.update(tree=manifest(stage), patch_sha256=digest(changes), id=report["pending"][0],
                      files=sorted(p for p in stage if stage[p] != base.get(p)),
                      status="waiting" if plan["tasks"][index+1].get("host") else "prepared")
        entry.update(check="PASS", tree=report["tree"], patch_sha256=report["patch_sha256"])
        return True
    except TimeoutError:
        entry["check"] = "TIMEOUT"
        return False
    finally:
        entry["seconds"] = round(time.monotonic() - start, 2)
        if entry["check"] == "PASS":
            evidence.prepare_commit(lab, report, stage, changes, files,
                                    [part["path"] for part in task["parts"]], RESERVED)
            evidence.finish(lab, report["plan"], report["supervisor"])
        else:
            error = entry["check"].split("_")[0]
            entry["diagnostic"] = safe_diagnostic(error, entry.get("failed"), 1)
            action = strategy(error, n)
            report["status"] = ("retry" if action == "repair" and n < budget["max_attempts"]
                                else "paused" if action == "pause" else "blocked")
            atomic(lab / "report.json", encode(report))
        print(task["id"], n, entry["check"], entry.get("failed", ""), entry["seconds"], flush=True)


def run(args):
    lab = args.lab
    plan = read_json(lab / "plan.json")
    require(digest(encode(plan)) == args.approve, "approval mismatch")
    evidence.finish(lab, args.approve, supervisor())
    report = read_json(lab / "report.json")
    if getattr(args, "auto", None):
        eligible = list(inventory(args.auto))
        chosen, reason = select(eligible, [read_json(p) for p in args.calibration], args.memory, 4096)
        require(chosen, reason)
        print(chosen["id"], reason)
        args.model, args.sha256 = args.auto / chosen["filename"], chosen["sha256"]
    require(args.model and args.sha256, "provide pinned weights or use --auto")
    args.deadline = time.monotonic() + getattr(args, "seconds", 86400)
    limit = getattr(args, "attempts", 192)
    used = 0
    cache = {}
    while True:
        base, files, index = restore(lab, plan, report, args.approve)
        task = plan["tasks"][index]
        if task.get("host"):
            require(report["status"] == "waiting", "bad human review state")
            print("Waiting for human review:", task["id"])
            return 0
        if report["status"] in ("running", "paused"):
            require(report["attempts"][-1]["check"] == "INFRA", "manual recovery required")
            # Only discard unfinished material under a new name. Preserve evidence for inspection.
            snapshot = lab / ("snapshot-" + str(index + 1))
            if snapshot.exists():
                snapshot.rename(lab / ("interrupted-" + str(time.time_ns())))
            report["attempts"][-1]["number"] = 0
            report["status"] = "retry"
        require(report["status"] in ("prepared", "retry"), "not runnable: " + report["status"])
        require(weights(args.model) == args.sha256 and
                all(a["model_sha256"] == args.sha256 for a in report["attempts"]), "model SHA mismatch")
        if not available(used, limit, time.monotonic(), args.deadline):
            print("Turn limit reached. Resume with the same plan.")
            return 2
        used += 1
        accepted = attempt(args, plan, report, base, files, index, cache)
        if accepted:
            cache.clear()
        if report["status"] in ("blocked", "paused") or args.step:
            return int(not accepted)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    init = commands.add_parser("prepare")
    init.add_argument("--plan", type=Path, required=True)
    execute = commands.add_parser("run")
    for cmd in (init, execute):
        cmd.add_argument("--lab", type=Path, required=True)
    execute.add_argument("--budget", choices=["0"], required=True)
    execute.add_argument("--approve", required=True)
    mode = execute.add_mutually_exclusive_group(required=True)
    mode.add_argument("--model", type=Path)
    mode.add_argument("--auto", type=Path, help="directory with pinned local GGUF weights")
    execute.add_argument("--sha256")
    execute.add_argument("--memory", type=int, default=2800, help="MiB per worker")
    execute.add_argument("--calibration", type=Path, action="append", default=[])
    execute.add_argument("--workers", type=int, choices=(1, 2), default=1)
    execute.add_argument("--attempts", type=int, default=192, help="turn cap across all workers")
    execute.add_argument("--seconds", type=int, default=86400, help="turn wall time cap")
    execute.add_argument("--guided-retries", action="store_true", help="append category-specific advice")
    execute.add_argument("--step", action="store_true", help="stop after one attempt")
    args = parser.parse_args()
    args.lab = args.lab.resolve()
    try:
        if args.action == "prepare":
            prepare(args.plan, args.lab)
        else:
            with (args.lab / ".lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return run(args)
    except (OSError, ValueError, KeyError, RuntimeError, TypeError, subprocess.CalledProcessError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    sys.exit(main())
