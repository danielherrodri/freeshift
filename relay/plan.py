"""Compile reviewed, offline edit contracts. Plans contain data, never shell commands."""
import argparse
import hashlib
import json
import re
from graphlib import CycleError, TopologicalSorter
from pathlib import Path, PurePosixPath

if __package__:
    from .contracts import contradictions, missing_refs, shared_paths, valid_budget
else:
    from contracts import contradictions, missing_refs, shared_paths, valid_budget

IDENT = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,63}")
PROFILES = {"python-queue": {"QUEUE-ORDER", "QUEUE-CYCLE", "HOST-GATE", "NONBLANK-PROMPT"}}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def unique(pairs):
    obj = {}
    for key, value in pairs:
        require(key not in obj, "duplicate JSON field")
        obj[key] = value
    return obj


def read_json(file):
    return json.loads(Path(file).read_text(encoding="utf-8"), object_pairs_hook=unique)


def encode(value):
    return (json.dumps(value, sort_keys=True, indent=2, ensure_ascii=False) + "\n").encode()


def digest(data):
    return hashlib.sha256(data).hexdigest()


def safe_path(name):
    if not isinstance(name, str):
        return False
    path = PurePosixPath(name)
    return (str(path) == name and path.parts and not path.is_absolute()
            and not name.lower().startswith("ops/relay/")
            and all(IDENT.fullmatch(p) and p.lower() not in {
                "credentials", "secrets", "state", "id_rsa", "id_ed25519", "relay.env",
                "models.conf", "node_modules", "backup", "backups",
            } and not p.lower().endswith((".env", ".pem", ".key", ".sqlite", ".sql", ".db"))
                    for p in path.parts))


def strings(values):
    return isinstance(values, list) and all(isinstance(v, str) and v.strip() for v in values)


def compile_plan(data):
    require(isinstance(data, dict) and set(data) == {
        "contracts_version", "base_sha", "objective", "constraints", "tasks"
    }, "invalid plan fields")
    require(type(data["contracts_version"]) is int and data["contracts_version"] == 1,
            "unsupported contract version")
    require(isinstance(data["base_sha"], str) and re.fullmatch("[a-f0-9]{40}", data["base_sha"]),
            "base_sha must be a full commit")
    require(strings([data["objective"]]) and strings(data["constraints"]) and data["constraints"], "invalid objective or constraints")
    tasks = data["tasks"]
    require(isinstance(tasks, list) and tasks, "expected nonempty tasks")
    by_id = {}
    specs = {}
    for task in tasks:
        require(isinstance(task, dict), "expected task object")
        tid = task.get("id")
        require(isinstance(tid, str) and IDENT.fullmatch(tid) and tid not in by_id,
                "duplicate or unsafe task id")
        fields = {"id", "title", "prompt", "depends_on"}
        host = task.get("host", False)
        require(type(host) is bool, f"{tid}: host must be boolean")
        if not host:
            fields.update({"read", "write", "acceptance", "budget", "verify_profile"})
        require(fields <= task.keys() <= fields | {"host", "edit"}, f"{tid}: unexpected or missing fields")
        require(strings([task["title"], task["prompt"]]) and strings(task["depends_on"]),
                f"{tid}: invalid title, prompt or dependencies")
        by_id[tid] = dict(task, host=host)
        if host:
            require("edit" not in task, f"{tid}: human task cannot edit")
            continue
        for key in ("read", "write", "acceptance"):
            require(strings(task[key]) and task[key], f"{tid}: invalid {key}")
        for field in ("read", "write"):
            require(all(safe_path(p) for p in task[field]), f"{tid}: unsafe {field} path")
            require(len(set(task[field])) == len(task[field]), f"{tid}: duplicate {field} path")
        denied = [c[5:] for c in data["constraints"] if c.startswith("deny:")]
        require(not contradictions(task["write"], denied), f"{tid}: write contradicts deny rule")
        profile = task["verify_profile"]
        require(isinstance(profile, str) and set(task["acceptance"]) <= PROFILES.get(profile, set()),
                f"{tid}: unknown profile or acceptance id")
        budget = task["budget"]
        require(valid_budget(budget), f"{tid}: invalid budget")
        if "edit" in task:
            edit = task["edit"]
            require(isinstance(edit, dict) and {"before", "count"} <= set(edit) <= {
                        "before", "count", "include_anchor"}
                    and type(edit.get("include_anchor", True)) is bool
                    and strings([edit["before"]]) and type(edit["count"]) is int and edit["count"] > 0,
                    f"{tid}: invalid edit")
        specs[tid] = "\n".join([data["objective"], *data["constraints"],
                               "Acceptance: " + ", ".join(task["acceptance"]),
                               "Write: " + ", ".join(task["write"])]) + "\n"
        # Never dispatch a protected contract through an unrestricted legacy runner.
        by_id[tid].update(spec=tid, max_attempts=budget["max_attempts"], verify_cmd="python3 -m unittest discover -s tests")
    graph = {tid: t["depends_on"] for tid, t in by_id.items()}
    for tid, deps in graph.items():
        missing = missing_refs(deps, graph)
        require(not missing, f"{tid}: missing dependency {missing}")
        require(len(deps) == len(set(deps)), f"{tid}: duplicate dependency")
    try:
        TopologicalSorter(graph).prepare()
    except CycleError as exc:
        raise ValueError("dependency cycle: " + " -> ".join(exc.args[1])) from exc
    return dict(data, tasks=list(by_id.values())), specs


def inspect(plan):
    queue, _ = compile_plan(plan)
    tasks = queue["tasks"]
    readers, writers, conflicts = {}, {}, []
    for t in tasks:
        blocked = set()
        for name in t.get("read", []):
            blocked.update(writers.get(name, ()))
        for name in t.get("write", []):
            blocked.update(readers.get(name, ()))
            blocked.update(writers.get(name, ()))
        conflicts.extend([other, t["id"]] for other in sorted(blocked))
        for name in t.get("read", []):
            readers.setdefault(name, set()).add(t["id"])
        for name in t.get("write", []):
            writers.setdefault(name, set()).add(t["id"])
    return {"base": plan["base_sha"], "digest": digest(encode(plan)), "network": "none",
            "tasks": len(tasks), "conflicts": conflicts, "shared": shared_paths(tasks),
            "writes": {t["id"]: t.get("write", []) for t in tasks}, "api_budget_usd": 0,
            "max_seconds": sum(t["budget"]["max_attempts"] * t["budget"]["timeout_seconds"]
                               for t in tasks if not t["host"])}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["compile", "inspect"])
    parser.add_argument("plan", type=Path)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    try:
        plan = read_json(args.plan)
        print(encode(inspect(plan)).decode(), end="")
        if args.action == "compile":
            queue, specs = compile_plan(plan)
            require(args.out, "--out required")
            args.out.mkdir()
            (args.out / "specs").mkdir()
            for tid, text in specs.items():
                (args.out / "specs" / (tid + ".md")).write_text(text, encoding="utf-8")
            (args.out / "TASKS_QUEUE.json").write_bytes(encode(queue))
    except (OSError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
