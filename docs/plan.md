# Compile a v1 plan

Run from a clean checkout. The destination must be new.

```bash
out="$(mktemp -d)/compiled"
python3 relay/plan.py inspect examples/plan/three.json
python3 relay/plan.py compile examples/plan/three.json --out "$out"
export RELAY_QUEUE="$out/TASKS_QUEUE.json" RELAY_SPECS_DIR="$out/specs"
python3 relay/queue.py validate
python3 relay/queue.py prompt GATE01
```

Use the [three-task plan](../examples/plan/three.json) with the [v1 pilot](offline.md). The compiler validates dependencies, budgets, relative paths and named checks. Prefix an exact forbidden path with `deny:` in constraints. Other prose constraints are instructions for review. The compiled files are deterministic. Protected queues reject legacy dispatch and state edits. An approval digest binds the reviewed plan and base on a trusted machine. It does not authenticate a person's identity.

The [v2 development runner](self-improvement.md) uses a separate contract and an external lab directory.
