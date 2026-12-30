#!/usr/bin/env python3
"""freeshift queue: an immutable task list plus a mutable status file.

TASKS_QUEUE.json is reviewed and committed like code. It never changes while
the relay runs. Everything that changes (status, attempts, models, commits)
lives in state/status.json, which is git-ignored and locked on every write.

Commands:
  validate                  check ids, specs, dependencies and cycles
  summary                   counts per status, plus blocked tasks
  next                      print the next runnable task id (exit 3 if none)
  ready                     print every runnable task as "ID POOL", in queue order
  pools                     print the model pools the tasks use
  get ID FIELD              print one task field (defaults applied)
  prompt ID                 print the full prompt sent to the agent
  mark ID STATUS [--model M] [--commit SHA] [--note TEXT] [--attempt] [--fail-model M]
  unblock ID...|--all       move blocked tasks back to pending, clear failure counters & .err files
                            (partial quota patches in state/partial/ are preserved)
  recover                   move tasks left "running" by a crash back to pending
  reset                     forget all status and model cooldowns (keeps a backup of status.json)
"""
from __future__ import annotations

import argparse
import contextlib
import datetime as dt
try:
    import fcntl
except ImportError:  # Windows fallback for queue inspection commands
    fcntl = None
import json
import os
import re
import sys
from pathlib import Path
from graphlib import CycleError, TopologicalSorter

HERE = Path(__file__).resolve().parent
QUEUE = Path(os.environ.get("RELAY_QUEUE", HERE / "TASKS_QUEUE.json"))
SPECS = Path(os.environ.get("RELAY_SPECS_DIR", HERE / "specs"))
STATE = Path(os.environ.get("RELAY_STATE_DIR", HERE / "state"))
STATUS = STATE / "status.json"

STATUSES = ("pending", "running", "done", "blocked", "skipped")
DEFAULTS = {
    "pool": "code",
    "verify_cmd": "",
    "max_attempts": None,  # falls back to RELAY_MAX_ATTEMPTS
    "depends_on": [],
    "host": False,         # host tasks are skipped by the relay, done by a human
}

PROMPT_RULES = """\
## Rules for this task
- Work only on this task. Touch only the files it needs.
- Do not commit, push, or change git config. The relay commits for you.
- Do not edit the relay itself (the folder that holds TASKS_QUEUE.json).
- Never print, create or commit secrets, tokens or .env files.
- When you finish, this command must pass from the repo root:
"""


def now() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def load_queue() -> dict:
    try:
        def unique(pairs):
            result = dict(pairs)
            if len(result) != len(pairs):
                sys.exit("duplicate queue field")
            return result
        data = json.loads(QUEUE.read_text(encoding="utf-8"), object_pairs_hook=unique)
    except FileNotFoundError:
        sys.exit(f"queue not found: {QUEUE}")
    except json.JSONDecodeError as exc:
        sys.exit(f"{QUEUE} is not valid JSON: {exc}")
    return data


def tasks_by_id(data: dict) -> dict[str, dict]:
    defaults = {**DEFAULTS, **data.get("defaults", {})}
    out: dict[str, dict] = {}
    for raw in data.get("tasks", []):
        task = {**defaults, **raw}
        out[task["id"]] = task
    return out


@contextlib.contextmanager
def locked_status():
    STATE.mkdir(parents=True, exist_ok=True)
    with open(STATE / ".lock", "w", encoding="utf-8") as lock:
        if fcntl is not None:
            fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            status = json.loads(STATUS.read_text(encoding="utf-8")) if STATUS.exists() else {}
            yield status
            tmp = STATUS.with_suffix(".tmp")
            tmp.write_text(json.dumps(status, indent=2, sort_keys=True) + "\n", encoding="utf-8", newline="\n")
            tmp.replace(STATUS)
        finally:
            if fcntl is not None:
                fcntl.flock(lock, fcntl.LOCK_UN)


def read_status() -> dict:
    return json.loads(STATUS.read_text(encoding="utf-8")) if STATUS.exists() else {}


def state_of(status: dict, tid: str) -> str:
    return status.get(tid, {}).get("status", "pending")


def spec_path(spec_id: str) -> Path:
    return SPECS / f"{spec_id}.md"


# --------------------------------------------------------------------------
def cmd_validate(_args) -> int:
    data = load_queue()
    if not isinstance(data, dict) or not isinstance(data.get("defaults", {}), dict):
        print("ERROR invalid queue or defaults")
        return 1
    if "contracts_version" in data:
        if getattr(_args, "legacy", False):
            print("ERROR protected plan: use freeshift run --budget 0")
            return 1
        from plan import compile_plan
        try:
            normalized = []
            for task in data["tasks"]:
                if not isinstance(task, dict) or ("max_attempts" in task and type(task["max_attempts"]) is not int):
                    raise ValueError("expected task object")
                normalized.append({k: v for k, v in task.items()
                                   if k not in {"spec", "verify_cmd", "max_attempts"}})
            rebuilt, specs = compile_plan(dict(data, tasks=normalized))
            if rebuilt != data or any(spec_path(k).read_text(encoding="utf-8") != v
                                      for k, v in specs.items()):
                raise ValueError("compiled queue or spec differs from contract")
        except (KeyError, OSError, TypeError, ValueError) as exc:
            print("ERROR", exc)
            return 1
    errors: list[str] = []
    seen: set[str] = set()
    raw_tasks = data.get("tasks")
    if not isinstance(raw_tasks, list) or not raw_tasks:
        errors.append("'tasks' must be a non-empty list")
        raw_tasks = []
    tasks = {}
    for i, raw in enumerate(raw_tasks):
        if not isinstance(raw, dict):
            errors.append(f"task #{i} must be an object")
            continue
        t = {**DEFAULTS, **data.get("defaults", {}), **raw}
        tid = t.get("id")
        if not isinstance(tid, str) or not re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_.-]*", tid):
            errors.append(f"task #{i} has no id or unsafe id")
            continue
        if tid in seen:
            errors.append(f"{tid}: duplicate id")
        seen.add(tid)
        if not isinstance(t.get("title"), str) or not t["title"].strip():
            errors.append(f"{tid}: missing title")
        prompt = t.get("prompt")
        if not (t.get("spec") or (isinstance(prompt, str) and prompt.strip())):
            errors.append(f"{tid}: needs 'prompt' or 'spec'")
        if prompt is not None and not isinstance(prompt, str):
            errors.append(f"{tid}: invalid prompt")
        spec = t.get("spec")
        if spec:
            if not isinstance(spec, str) or not spec_path(spec).resolve().is_relative_to(SPECS.resolve()):
                errors.append(f"{tid}: invalid spec")
            elif not spec_path(spec).is_file():
                errors.append(f"{tid}: spec file {spec_path(spec)} not found")
        if type(t["host"]) is not bool:
            errors.append(f"{tid}: host must be boolean")
        if not t["host"] and (not isinstance(t["verify_cmd"], str) or not t["verify_cmd"].strip()):
            errors.append(f"{tid}: no verify_cmd (set one in the task or in defaults)")
        if t["max_attempts"] is not None and (type(t["max_attempts"]) is not int or t["max_attempts"] <= 0):
            errors.append(f"{tid}: invalid max_attempts")
        if not isinstance(t["depends_on"], list) or not all(isinstance(d, str) for d in t["depends_on"]):
            errors.append(f"{tid}: invalid depends_on")
            continue
        tasks[tid] = t
    for tid, t in tasks.items():
        for dep in t["depends_on"]:
            if dep not in tasks:
                errors.append(f"{tid}: depends on unknown task {dep}")
    try:
        TopologicalSorter({k: t["depends_on"] for k, t in tasks.items()}).prepare()
    except CycleError as exc:
        errors.append("dependency cycle: " + " -> ".join(exc.args[1]))
    for e in errors:
        print("ERROR", e)
    specs = len({t["spec"] for t in tasks.values() if isinstance(t.get("spec"), str)})
    print(f"{len(tasks)} tasks, {specs} specs, {len(errors)} errors")
    return 1 if errors else 0


def cmd_summary(_args) -> int:
    tasks = tasks_by_id(load_queue())
    status = read_status()
    counts = {s: 0 for s in STATUSES}
    for tid in tasks:
        counts[state_of(status, tid)] += 1
    print(" ".join(f"{k}={v}" for k, v in counts.items()))
    for tid in tasks:
        st = status.get(tid, {})
        if st.get("status") == "blocked":
            print(f"  blocked {tid}: {st.get('note', '')}")
    return 0


def ready_tasks(tasks: dict, status: dict) -> list[str]:
    """Resolve prerequisites once, then preserve the author's queue order."""
    graph = {tid: task["depends_on"] for tid, task in tasks.items()}
    satisfied = set()
    ready = set()
    for tid in TopologicalSorter(graph).static_order():
        if tid not in tasks or not all(dep in satisfied for dep in graph[tid]):
            continue
        state = state_of(status, tid)
        host = tasks[tid]["host"]
        # A skipped worker cannot bypass an unfinished human ancestor.
        if state == "done" or (state == "skipped" and not host):
            satisfied.add(tid)
        elif not host and state == "pending":
            ready.add(tid)
    return [tid for tid in tasks if tid in ready]


def next_task(tasks: dict, status: dict) -> str | None:
    return next(iter(ready_tasks(tasks, status)), None)


def cmd_ready(_args) -> int:
    tasks = tasks_by_id(load_queue())
    for tid in ready_tasks(tasks, read_status()):
        print(tid, tasks[tid]["pool"])
    return 0


def cmd_next(_args) -> int:
    tid = next_task(tasks_by_id(load_queue()), read_status())
    if tid is None:
        return 3
    print(tid)
    return 0


def cmd_pools(_args) -> int:
    print(" ".join(sorted({t["pool"] for t in tasks_by_id(load_queue()).values() if not t["host"]})))
    return 0


def cmd_get(args) -> int:
    t = tasks_by_id(load_queue()).get(args.id)
    if t is None:
        sys.exit(f"unknown task {args.id}")
    val = t.get(args.field, "")
    print(json.dumps(val) if isinstance(val, (list, dict, bool)) else ("" if val is None else val))
    return 0


def cmd_prompt(args) -> int:
    t = tasks_by_id(load_queue()).get(args.id)
    if t is None:
        sys.exit(f"unknown task {args.id}")
    parts = [f"# Task {t['id']}: {t['title']}", ""]
    if t.get("prompt"):
        parts += [t["prompt"].strip(), ""]
    if t.get("spec"):
        parts += [f"## Spec {t['spec']}", spec_path(t["spec"]).read_text(encoding="utf-8").strip(), ""]
    parts += [PROMPT_RULES + f"    {t['verify_cmd']}", ""]
    print("\n".join(parts))
    return 0


def cmd_mark(args) -> int:
    if args.status not in STATUSES:
        sys.exit(f"status must be one of {STATUSES}")
    tasks = tasks_by_id(load_queue())
    if args.id not in tasks:
        sys.exit(f"unknown task {args.id}")
    with locked_status() as status:
        st = status.setdefault(args.id, {"status": "pending", "attempts": 0})
        st["status"] = args.status
        st["updated"] = now()
        if args.attempt:
            st["attempts"] = st.get("attempts", 0) + 1
        if args.model:
            st["last_model"] = args.model
        if args.commit:
            st["commit"] = args.commit
        if args.note is not None:
            st["note"] = args.note
        if args.fail_model:
            mf = st.setdefault("model_failures", {})
            mf[args.fail_model] = mf.get(args.fail_model, 0) + 1
    return 0


FAILURE_KEYS = ("model_failures", "failures", "failed_models", "last_model", "error_file")


def remove_task_errors(tid: str) -> None:
    """Remove .err files associated with tid under STATE (keeps state/partial/)."""
    candidates = [STATE / f"{tid}.err", *STATE.glob(f"{tid}-*.err")]
    err_dir = STATE / "errors"
    if err_dir.is_dir():
        candidates.extend(err_dir.glob(f"{tid}.err"))
        candidates.extend(err_dir.glob(f"{tid}-*.err"))
    for path in candidates:
        if path.is_file():
            path.unlink()


def cmd_unblock(args) -> int:
    if args.all and args.ids:
        sys.exit("pass task ids or --all, not both")
    if not args.all and not args.ids:
        sys.exit("give one or more task ids or --all")
    tasks = tasks_by_id(load_queue())
    if args.ids:
        unknown = [tid for tid in args.ids if tid not in tasks]
        if unknown:
            sys.exit(f"unknown task(s): {' '.join(unknown)}")
    wanted = set(args.ids)
    with locked_status() as status:
        for tid, st in status.items():
            if st.get("status") in ("blocked", "running") and (args.all or tid in wanted):
                st.update(status="pending", attempts=0, updated=now(), note="unblocked " + now())
                for key in FAILURE_KEYS:
                    st.pop(key, None)
                remove_task_errors(tid)
                print("unblocked", tid)
    return 0


def cmd_recover(_args) -> int:
    with locked_status() as status:
        for tid, st in status.items():
            if st.get("status") == "running":
                st.update(status="pending", note="recovered after crash " + now())
                print("recovered", tid)
    return 0


def cmd_reset(_args) -> int:
    if STATUS.exists():
        backup = STATUS.with_name(f"status.{dt.datetime.now():%Y%m%d-%H%M%S}.json")
        STATUS.replace(backup)
        print("old status saved as", backup.name)
    cooldown = STATE / "cooldown.json"
    if cooldown.exists():
        STATE.mkdir(parents=True, exist_ok=True)
        with open(STATE / ".cooldown.lock", "w", encoding="utf-8") as lock:
            if fcntl is not None:
                fcntl.flock(lock, fcntl.LOCK_EX)
            try:
                if cooldown.is_file():
                    cooldown.unlink()
                    print("model cooldown cleared")
            finally:
                if fcntl is not None:
                    fcntl.flock(lock, fcntl.LOCK_UN)
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("validate").add_argument("--legacy", action="store_true")
    sub.add_parser("summary")
    sub.add_parser("next")
    sub.add_parser("ready")
    sub.add_parser("pools")
    g = sub.add_parser("get"); g.add_argument("id"); g.add_argument("field")
    pr = sub.add_parser("prompt"); pr.add_argument("id")
    m = sub.add_parser("mark"); m.add_argument("id"); m.add_argument("status")
    m.add_argument("--model"); m.add_argument("--commit"); m.add_argument("--note")
    m.add_argument("--attempt", action="store_true"); m.add_argument("--fail-model")
    u = sub.add_parser("unblock"); u.add_argument("ids", nargs="*")
    u.add_argument("--all", action="store_true")
    sub.add_parser("recover")
    sub.add_parser("reset")
    args = p.parse_args()
    if args.cmd != "validate" and QUEUE.is_file():
        data = load_queue()
        if isinstance(data, dict) and "contracts_version" in data:
            import io
            with contextlib.redirect_stdout(io.StringIO()) as errors:
                invalid = cmd_validate(args)
            if invalid:
                print(errors.getvalue(), file=sys.stderr)
                return 1
            if args.cmd in {"mark", "unblock", "recover", "reset"}:
                sys.exit("protected queue requires an external approval record")
    return globals()[f"cmd_{args.cmd}"](args)


if __name__ == "__main__":
    sys.exit(main())
