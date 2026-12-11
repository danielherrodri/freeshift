#!/usr/bin/env bash
# End-to-end test: a throwaway repo, a fake agent, no Docker, no network.
# Checks: fallback to the next model, verify gate, dependency order, agent
# self-commits folded, relay folder protected, and the circuit breaker.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass() { printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; exit 1; }

make_project() {
  local dir="$1" models="$2"
  mkdir -p "$dir/ops"
  git -C "$dir" init -q -b main
  cp -R "$SRC/relay" "$dir/ops/relay"
  rm -rf "$dir/ops/relay/state"
  printf 'def add(a, b):\n    raise NotImplementedError\n' > "$dir/calc.py"
  cat > "$dir/test_calc.py" <<'EOF'
import calc
assert calc.add(2, 3) == 5
if hasattr(calc, "sub"):
    assert calc.sub(5, 3) == 2
EOF
  cat > "$dir/ops/relay/TASKS_QUEUE.json" <<'EOF'
{"defaults": {"verify_cmd": "python3 test_calc.py", "max_attempts": 3},
 "tasks": [
  {"id": "T01", "title": "Implement add", "prompt": "Make add() work."},
  {"id": "T02", "title": "Add sub", "prompt": "Add sub(a, b).", "depends_on": ["T01"],
   "verify_cmd": "python3 test_calc.py && grep -q 'def sub' calc.py"},
  {"id": "T03", "title": "Document the API", "pool": "docs", "depends_on": ["T02"],
   "prompt": "Write README.md with an API section.", "verify_cmd": "grep -q '^## API' README.md"},
  {"id": "T04", "title": "Host task", "host": true, "prompt": "human only"}
 ]}
EOF
  printf '%b' "$models" > "$dir/ops/relay/models.conf"
  cat > "$dir/ops/relay/relay.env" <<EOF
RELAY_RUNNER='bash $HERE/fake-agent.sh {model} {prompt_file}'
SANDBOX=0
RELAY_SLEEP=0
RELAY_MIN_RUNTIME=1
RELAY_MAX_INFRA_FAILS=2
EOF
  git -C "$dir" add -A
  git -C "$dir" -c user.name=t -c user.email=t@t commit -qm init
}

# --- 1. Happy path with fallback ------------------------------------------
P="$WORK/proj"
make_project "$P" 'code fake/wrong\ncode fake/sneaky\ncode fake/good\ndocs fake/good\n'
(cd "$P" && bash ops/relay/bootstrap.sh --dest "$WORK/proj-relay" >/dev/null)
R="$WORK/proj-relay"
[[ "$(git -C "$R" rev-parse --abbrev-ref HEAD)" == "relay/v1" ]] || fail "bootstrap branch"
pass "bootstrap made relay/v1 clone"

if (cd "$P" && bash ops/relay/watchdog.sh >/dev/null 2>&1); then fail "watchdog ran in the main checkout"; fi
pass "watchdog refuses to run outside a relay clone"

(cd "$R" && bash ops/relay/watchdog.sh) 2>"$WORK/run1.log" || { cat "$WORK/run1.log"; fail "watchdog run 1"; }
summary="$(python3 "$R/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=1 running=0 done=3 blocked=0 skipped=0" ]] || { cat "$WORK/run1.log"; fail "summary: $summary"; }
pass "3 tasks done, host task left pending"

grep -q "T01: verify failed" "$WORK/run1.log" || fail "wrong model was not rejected by verify"
grep -q "edited the relay folder" "$WORK/run1.log" || fail "sneaky model was not caught"
pass "verify gate and relay-folder guard work"

subjects="$(git -C "$R" log --format=%s main..relay/v1)"
expected=$'T03: Document the API\nT02: Add sub\nT01: Implement add'
[[ "$subjects" == "$expected" ]] || fail "commits: $subjects"
pass "one commit per task, in dependency order, agent self-commit folded"
[[ -z "$(git -C "$R" status --porcelain)" ]] || fail "clone left dirty"
grep -q '"tampered"' "$R/ops/relay/TASKS_QUEUE.json" && fail "queue was tampered"
pass "clone clean and queue intact"

# --- 2. Circuit breaker ---------------------------------------------------
P2="$WORK/proj2"
make_project "$P2" 'code fake/broken\ncode fake/broken\ndocs fake/good\n'
(cd "$P2" && bash ops/relay/bootstrap.sh --dest "$WORK/proj2-relay" >/dev/null)
if (cd "$WORK/proj2-relay" && bash ops/relay/watchdog.sh) 2>"$WORK/run2.log"; then fail "breaker did not stop the run"; fi
grep -q "circuit breaker" "$WORK/run2.log" || { cat "$WORK/run2.log"; fail "no breaker message"; }
summary="$(python3 "$WORK/proj2-relay/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=4 running=0 done=0 blocked=0 skipped=0" ]] || fail "breaker blamed tasks: $summary"
pass "circuit breaker stops the run without blocking tasks"

echo "all e2e checks passed"
