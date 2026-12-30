#!/usr/bin/env bash
# End-to-end test in Docker mode (SANDBOX=1), with the fake agent mounted into
# the worker image. Skips when Docker is not usable.
#   FREESHIFT_TEST_IMAGE=freeshift-worker:latest bash tests/e2e-docker.sh
# Checks: agent and verify both run in the container, verify leftovers are not
# committed, doctor's sandbox smoke test, no container outlives a timeout, and
# parallel mode (worker clones and the re-verify after a merge) in containers.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$(cd "$HERE/.." && pwd)"
IMAGE="${FREESHIFT_TEST_IMAGE:-freeshift-worker:latest}"
pass() { printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; exit 1; }

if ! docker info >/dev/null 2>&1; then
  if [[ "${FREESHIFT_REQUIRE_DOCKER:-0}" == "1" ]]; then fail "Docker is required (FREESHIFT_REQUIRE_DOCKER=1)"; fi
  echo "skip: Docker is not available"; exit 0
fi
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  if [[ "${FREESHIFT_REQUIRE_DOCKER:-0}" == "1" ]]; then fail "image $IMAGE is required (FREESHIFT_REQUIRE_DOCKER=1)"; fi
  echo "skip: image $IMAGE not built (docker build -f docker/Dockerfile.worker -t $IMAGE .)"; exit 0
fi

WORK="$(mktemp -d)"
clone_label() { (cd "$1/ops/relay" && bash -c 'source ./lib.sh; sandbox_label'); }
cleanup() {
  local r
  for r in "$WORK"/*-relay; do
    [[ -d "$r" ]] || continue
    docker ps -aq --filter "label=$(clone_label "$r")" | xargs -r docker rm -f >/dev/null 2>&1 || true
  done
  rm -rf "$WORK"
}
trap cleanup EXIT
AGENT="$WORK/fake-agent.sh"
cp "$HERE/fake-agent.sh" "$AGENT"

make_project() {
  local dir="$1" models="$2" extra="$3" queue="${4:-}"
  mkdir -p "$dir/ops"
  git -C "$dir" init -q -b main
  cp -R "$SRC/relay" "$dir/ops/relay"
  rm -rf "$dir/ops/relay/state"
  printf 'def add(a, b):\n    raise NotImplementedError\n' > "$dir/calc.py"
  printf 'import calc\nassert calc.add(2, 3) == 5\n' > "$dir/test_calc.py"
  # The verify command fails outside a container, so a pass proves where it ran.
  cat > "$dir/ops/relay/TASKS_QUEUE.json" <<'EOF'
{"defaults": {"verify_cmd": "test -f /.dockerenv && python3 test_calc.py", "max_attempts": 2},
 "tasks": [{"id": "T01", "title": "Implement add", "prompt": "Make add() work."}]}
EOF
  [[ -z "$queue" ]] || printf '%s\n' "$queue" > "$dir/ops/relay/TASKS_QUEUE.json"
  printf '%b' "$models" > "$dir/ops/relay/models.conf"
  cat > "$dir/ops/relay/relay.env" <<EOF
RELAY_RUNNER='bash /opt/fake-agent.sh {model} {prompt_file}'
SANDBOX=1
SANDBOX_IMAGE=$IMAGE
SANDBOX_MOUNTS="$AGENT:/opt/fake-agent.sh:ro"
RELAY_SLEEP=0
RELAY_MIN_RUNTIME=1
$extra
EOF
  git -C "$dir" add -A
  git -C "$dir" -c user.name=t -c user.email=t@t commit -qm init
  (cd "$dir" && bash ops/relay/bootstrap.sh --dest "$dir-relay" >/dev/null)
}

# --- 1. Agent and verify in the sandbox, clean commit ----------------------
P="$WORK/proj"
make_project "$P" 'code fake/wrong\ncode fake/good\n' ''
R="$P-relay"
(cd "$R" && bash ops/relay/doctor.sh) >"$WORK/doctor.log" 2>&1 || { cat "$WORK/doctor.log"; fail "doctor"; }
grep -q 'sandbox starts' "$WORK/doctor.log" || fail "doctor did not run the sandbox smoke test"
pass "doctor starts a real sandbox"

(cd "$R" && bash ops/relay/watchdog.sh) 2>"$WORK/run1.log" || { cat "$WORK/run1.log"; fail "watchdog run"; }
summary="$(cd "$R" && python3 ops/relay/queue.py summary | head -1)"
[[ "$summary" == *"done=1 "* ]] || { cat "$WORK/run1.log"; fail "T01 not done: $summary"; }
pass "agent and verify ran in the container (fallback from fake/wrong to fake/good)"

files="$(git -C "$R" show --name-only --format= HEAD)"
[[ "$files" == "calc.py" ]] || fail "commit holds more than the agent's change: $files"
[[ -z "$(git -C "$R" status --porcelain)" ]] || fail "clone not clean after the run"
pass "verify leftovers (__pycache__) not committed, clone clean"

# --- 2. An agent that ignores SIGTERM does not outlive the timeout ----------
P2="$WORK/stuck"
make_project "$P2" 'code fake/stubborn\n' 'RELAY_TASK_TIMEOUT=3'
R2="$P2-relay"
(cd "$R2" && bash ops/relay/watchdog.sh) 2>"$WORK/run2.log" || true
grep -q 'exited 137' "$WORK/run2.log" || { cat "$WORK/run2.log"; fail "stubborn agent was not killed"; }
left="$(docker ps -aq --filter "label=$(clone_label "$R2")")"
[[ -z "$left" ]] || fail "containers left running after timeout: $left"
pass "no container outlives a timeout"

# --- 3. Parallel mode: two workers, each in a container ----------------------
QP='{"defaults": {"max_attempts": 1},
 "tasks": [
  {"id": "P01", "title": "Write a", "prompt": "x", "verify_cmd": "test -f /.dockerenv && grep -qx A a.txt"},
  {"id": "P02", "title": "Write P02", "prompt": "x", "verify_cmd": "test -f /.dockerenv && grep -qx P02 P02.txt"}
 ]}'
P3="$WORK/par"
make_project "$P3" 'code fake/par\n' $'RELAY_PARALLEL=2\nexport FAKE_MARKS=/tmp/marks\nSANDBOX_PASS_ENV=FAKE_MARKS' "$QP"
R3="$P3-relay"
(cd "$R3" && bash ops/relay/watchdog.sh) 2>"$WORK/run3.log" || { cat "$WORK/run3.log"; fail "parallel watchdog run"; }
summary="$(cd "$R3" && python3 ops/relay/queue.py summary | head -1)"
[[ "$summary" == *"done=2 "* ]] || { cat "$WORK/run3.log"; fail "parallel tasks not done: $summary"; }
[[ "$(git -C "$R3" rev-list --count main..relay/v1)" == 2 ]] || fail "expected 2 commits on relay/v1"
[[ -z "$(git -C "$R3" status --porcelain)" ]] || fail "clone not clean after the parallel run"
left="$(docker ps -aq --filter "label=$(clone_label "$R3")")"
[[ -z "$left" ]] || fail "containers left after the parallel run: $left"
pass "parallel mode: both tasks ran and were verified in containers, then merged"

echo "all docker e2e checks passed"
