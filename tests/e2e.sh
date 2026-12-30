#!/usr/bin/env bash
# End-to-end test: a throwaway repo, a fake agent, no Docker, no network.
# Checks: fallback to the next model, verify gate, dependency order, agent
# self-commits folded, relay folder protected, the circuit breaker, out-of-quota
# fallback, wait and hand-over to the next run, and the optional agy agent.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass() { printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; exit 1; }

make_project() {
  local dir="$1" models="$2" extra_env="${3:-}"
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
export FAKE_MARKS='$dir.marks'
$extra_env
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

# --- 3. Out of quota: next model, no attempt spent, breaker not tripped ----
P3="$WORK/proj3"
make_project "$P3" 'code fake/quota\ncode fake/quota0\ncode fake/good\ndocs fake/good\n'
sed -i 's/"max_attempts": 3/"max_attempts": 1/' "$P3/ops/relay/TASKS_QUEUE.json"
git -C "$P3" -c user.name=t -c user.email=t@t commit -qam "one attempt per task"
(cd "$P3" && bash ops/relay/bootstrap.sh --dest "$WORK/proj3-relay" >/dev/null)
R3="$WORK/proj3-relay"
(cd "$R3" && bash ops/relay/watchdog.sh) 2>"$WORK/run3.log" || { cat "$WORK/run3.log"; fail "watchdog run 3"; }
summary="$(python3 "$R3/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=1 running=0 done=3 blocked=0 skipped=0" ]] || { cat "$WORK/run3.log"; fail "quota run: $summary"; }
grep -q "fake/quota is out of quota" "$WORK/run3.log" || fail "429 not seen as out of quota"
grep -q "fake/quota0 made no changes and reported it is out of quota" "$WORK/run3.log" || fail "exit-0 quota message not seen"
if grep -q "circuit breaker" "$WORK/run3.log"; then fail "quota errors tripped the circuit breaker"; fi
pass "out of quota passes the task to the next model without spending its one attempt"
grep -q "half done" "$R3"/ops/relay/state/partial/T01-*.patch || fail "partial work not saved"
[[ ! -e "$R3/partial.txt" ]] || fail "partial work leaked into the clone"
pass "partial work saved as a patch, retry starts from the clean commit"

# --- 4. Whole pool out of quota: wait, then retry the same task -----------
P4="$WORK/proj4"
make_project "$P4" 'code fake/quota-once\ndocs fake/good\n' 'RELAY_QUOTA_BACKOFF=1'
(cd "$P4" && bash ops/relay/bootstrap.sh --dest "$WORK/proj4-relay" >/dev/null)
R4="$WORK/proj4-relay"
(cd "$R4" && bash ops/relay/watchdog.sh) 2>"$WORK/run4.log" || { cat "$WORK/run4.log"; fail "watchdog run 4"; }
summary="$(python3 "$R4/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=1 running=0 done=3 blocked=0 skipped=0" ]] || { cat "$WORK/run4.log"; fail "wait run: $summary"; }
grep -q "out of quota; waiting 1s (wait 1/4)" "$WORK/run4.log" || fail "no wait when the whole pool was out of quota"
pass "whole pool out of quota: waits, then the same task is done"

# --- 5. Quota never comes back: task left pending for the next run --------
P5="$WORK/proj5"
make_project "$P5" 'code fake/quota\ndocs fake/good\n' $'RELAY_QUOTA_BACKOFF=1\nRELAY_QUOTA_MAX_WAITS=1'
(cd "$P5" && bash ops/relay/bootstrap.sh --dest "$WORK/proj5-relay" >/dev/null)
R5="$WORK/proj5-relay"
rc=0; (cd "$R5" && bash ops/relay/watchdog.sh) 2>"$WORK/run5.log" || rc=$?
[[ $rc -eq 75 ]] || { cat "$WORK/run5.log"; fail "expected exit 75, got $rc"; }
summary="$(python3 "$R5/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=4 running=0 done=0 blocked=0 skipped=0" ]] || fail "quota run blamed tasks: $summary"
grep -q '"note": "out of quota in pool' "$R5/ops/relay/state/status.json" || fail "no quota note on the task"
[[ -z "$(git -C "$R5" status --porcelain)" ]] || fail "clone left dirty after quota stop"
pass "quota that never comes back leaves the task pending, not blocked"

# --- 6. agy, optional, first in the pool ----------------------------------
mkdir -p "$WORK/bin"
cat > "$WORK/bin/agy" <<AGY
#!/usr/bin/env bash
# fake agy: agy -p PROMPT --model MODEL --dangerously-skip-permissions
set -euo pipefail
prompt="" model=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in -p) prompt="\$2"; shift 2 ;; --model) model="\$2"; shift 2 ;; *) shift ;; esac
done
f="\$(mktemp)"; printf '%s\n' "\$prompt" > "\$f"
exec bash $HERE/fake-agent.sh "fake/\$model" "\$f"
AGY
chmod +x "$WORK/bin/agy"
P6="$WORK/proj6"
make_project "$P6" 'code fake/wrong\ndocs fake/wrong\nagy good\n' "USE_AGY=1
export PATH='$WORK/bin':\$PATH"
(cd "$P6" && bash ops/relay/bootstrap.sh --dest "$WORK/proj6-relay" >/dev/null)
R6="$WORK/proj6-relay"
(cd "$R6" && bash ops/relay/watchdog.sh) 2>"$WORK/run6.log" || { cat "$WORK/run6.log"; fail "watchdog run 6"; }
summary="$(python3 "$R6/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=1 running=0 done=3 blocked=0 skipped=0" ]] || { cat "$WORK/run6.log"; fail "agy run: $summary"; }
grep -q "T01 attempt 1/3 with agy:good" "$WORK/run6.log" || fail "agy was not tried first"
git -C "$R6" log -1 --format=%b | grep -q "Model: agy:good" || fail "commit does not name agy"
pass "USE_AGY=1 puts agy first in every pool"

# --- 7. Verify failure writes state/<tid>.err; unblock clears counters & .err
P7="$WORK/proj7"
make_project "$P7" 'code fake/wrong\ndocs fake/wrong\n'
sed -i 's/"max_attempts": 3/"max_attempts": 1/' "$P7/ops/relay/TASKS_QUEUE.json"
git -C "$P7" -c user.name=t -c user.email=t@t commit -qam "single attempt"
(cd "$P7" && bash ops/relay/bootstrap.sh --dest "$WORK/proj7-relay" >/dev/null)
R7="$WORK/proj7-relay"
(cd "$R7" && bash ops/relay/watchdog.sh) 2>"$WORK/run7.log" || { cat "$WORK/run7.log"; fail "watchdog run 7"; }
[[ -f "$R7/ops/relay/state/T01.err" ]] || fail "T01.err was not written on verify failure"
grep -q "AssertionError" "$R7/ops/relay/state/T01.err" || { cat "$R7/ops/relay/state/T01.err"; fail "T01.err missing AssertionError"; }
grep -q '"model_failures"' "$R7/ops/relay/state/status.json" || fail "model_failures not recorded"
python3 "$R7/ops/relay/queue.py" unblock T01 >/dev/null
[[ ! -e "$R7/ops/relay/state/T01.err" ]] || fail "unblock did not remove T01.err"
if grep -q '"model_failures"' "$R7/ops/relay/state/status.json"; then fail "unblock did not clear model_failures"; fi
pass "verify failure creates state/<tid>.err and unblock cleans counters and .err"

# --- 8. Docker missing image (startup auto-build + mid-run exit 125 recovery + build fail)
mkdir -p "$WORK/mockbin"
cat > "$WORK/mockbin/docker" <<'DOCKER'
#!/usr/bin/env bash
set -euo pipefail
st="${MOCK_DOCKER_STATE:?}"
mkdir -p "$st"
case "${1:-}" in
  image)
    [[ "${2:-}" == "inspect" && -f "$st/built" ]] && exit 0
    exit 1 ;;
  build)
    if [[ "${MOCK_DOCKER_BUILD_FAIL:-0}" == "1" ]]; then
      echo "ERROR: simulated docker build failure" >&2
      exit 1
    fi
    echo "build" >> "$st/builds"
    touch "$st/built"
    exit 0 ;;
  ps|rm) exit 0 ;;
  run)
    shift
    if [[ "${MOCK_DOCKER_PRUNE_ONCE:-0}" == "1" && ! -f "$st/pruned" ]]; then
      touch "$st/pruned"
      rm -f "$st/built"
      echo "Unable to find image 'freeshift-worker:latest' locally" >&2
      exit 125
    fi
    if [[ ! -f "$st/built" ]]; then
      echo "Error response from daemon: No such image: freeshift-worker:latest" >&2
      exit 125
    fi
    work="" prompt=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -v)
          spec="$2"; shift 2
          case "$spec" in
            *:/work) work="${spec%:/work}" ;;
            *:/relay/prompt.md:ro) prompt="${spec%:/relay/prompt.md:ro}" ;;
          esac ;;
        bash)
          shift
          [[ "${1:-}" == "-lc" ]] && shift
          cmd="$1"
          if [[ -n "$prompt" ]]; then cmd="${cmd//\/relay\/prompt.md/$prompt}"; fi
          cd "$work"
          exec bash -c "$cmd" ;;
        *) shift ;;
      esac
    done
    exit 1 ;;
esac
exit 0
DOCKER
chmod +x "$WORK/mockbin/docker"

P8="$WORK/proj8"
make_project "$P8" 'code fake/good\ndocs fake/good\n' "SANDBOX=1
SANDBOX_IMAGE=freeshift-worker:latest
export PATH='$WORK/mockbin':\$PATH
export MOCK_DOCKER_STATE='$WORK/docker8'
export MOCK_DOCKER_PRUNE_ONCE=1"
cp "$SRC/docker/Dockerfile.worker" "$P8/ops/relay/Dockerfile.worker"
sed -i 's/"max_attempts": 3/"max_attempts": 1/' "$P8/ops/relay/TASKS_QUEUE.json"
git -C "$P8" add -A
git -C "$P8" -c user.name=t -c user.email=t@t commit -qm "sandbox mock"
(cd "$P8" && bash ops/relay/bootstrap.sh --dest "$WORK/proj8-relay" >/dev/null)
R8="$WORK/proj8-relay"
(cd "$R8" && bash ops/relay/watchdog.sh) 2>"$WORK/run8.log" || { cat "$WORK/run8.log"; fail "watchdog run 8"; }
summary="$(python3 "$R8/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=1 running=0 done=3 blocked=0 skipped=0" ]] || { cat "$WORK/run8.log"; fail "docker 125 recovery summary: $summary"; }
[[ "$(wc -l < "$WORK/docker8/builds" | tr -d ' ')" == "2" ]] || fail "expected 2 builds (startup + mid-run prune)"
if grep -q "circuit breaker" "$WORK/run8.log"; then fail "exit 125 tripped circuit breaker"; fi
pass "missing worker image auto-builds on startup and recovers from exit 125 mid-run"

P9="$WORK/proj9"
make_project "$P9" 'code fake/good\ndocs fake/good\n' "SANDBOX=1
SANDBOX_IMAGE=freeshift-worker:latest
export PATH='$WORK/mockbin':\$PATH
export MOCK_DOCKER_STATE='$WORK/docker9'
export MOCK_DOCKER_PRUNE_ONCE=1
export MOCK_DOCKER_BUILD_FAIL=1"
cp "$SRC/docker/Dockerfile.worker" "$P9/ops/relay/Dockerfile.worker"
mkdir -p "$WORK/docker9" && touch "$WORK/docker9/built"   # present at startup, pruned mid-run, rebuild fails
git -C "$P9" add -A
git -C "$P9" -c user.name=t -c user.email=t@t commit -qm "sandbox build fail"
(cd "$P9" && bash ops/relay/bootstrap.sh --dest "$WORK/proj9-relay" >/dev/null)
R9="$WORK/proj9-relay"
rc=0; (cd "$R9" && bash ops/relay/watchdog.sh) 2>"$WORK/run9.log" || rc=$?
[[ $rc -eq 76 ]] || { cat "$WORK/run9.log"; fail "expected exit 76 on build failure, got $rc"; }
summary="$(python3 "$R9/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=4 running=0 done=0 blocked=0 skipped=0" ]] || { cat "$WORK/run9.log"; fail "build failure blamed tasks: $summary"; }
pass "failed docker build aborts cleanly (exit 76) and leaves task pending"

# --- 9. Continuous quota wait (RELAY_WAIT_QUOTA=1) recovers past MAX_WAITS ---
P10="$WORK/proj10"
make_project "$P10" 'code fake/quota-twice\ndocs fake/good\n' \
  $'RELAY_WAIT_QUOTA=1\nRELAY_QUOTA_BACKOFF=1\nRELAY_QUOTA_MAX_BACKOFF=2\nRELAY_QUOTA_MAX_WAITS=1'
(cd "$P10" && bash ops/relay/bootstrap.sh --dest "$WORK/proj10-relay" >/dev/null)
R10="$WORK/proj10-relay"
(cd "$R10" && bash ops/relay/watchdog.sh) 2>"$WORK/run10.log" || { cat "$WORK/run10.log"; fail "watchdog run 10"; }
summary="$(python3 "$R10/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=1 running=0 done=3 blocked=0 skipped=0" ]] || { cat "$WORK/run10.log"; fail "continuous quota summary: $summary"; }
grep -q "continuous wait #1" "$WORK/run10.log" || fail "missing continuous wait #1"
grep -q "continuous wait #2" "$WORK/run10.log" || fail "missing continuous wait #2"
pass "RELAY_WAIT_QUOTA=1 waits exponentially past MAX_WAITS and finishes"

# --- 10. Per-model quarantine skips broken model while healthy model succeeds
P11="$WORK/proj11"
make_project "$P11" 'code fake/broken\ncode fake/good\ndocs fake/good\n' \
  $'RELAY_MIN_RUNTIME=1\nRELAY_MODEL_FAST_FAILS=2\nRELAY_MODEL_COOLDOWN=600'
(cd "$P11" && bash ops/relay/bootstrap.sh --dest "$WORK/proj11-relay" >/dev/null)
R11="$WORK/proj11-relay"
(cd "$R11" && bash ops/relay/watchdog.sh) 2>"$WORK/run11.log" || { cat "$WORK/run11.log"; fail "watchdog run 11"; }
summary="$(python3 "$R11/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=1 running=0 done=3 blocked=0 skipped=0" ]] || { cat "$WORK/run11.log"; fail "quarantine summary: $summary"; }
grep -q "fake/broken quarantined" "$WORK/run11.log" || { cat "$WORK/run11.log"; fail "fake/broken was not quarantined"; }
[[ -f "$R11/ops/relay/state/cooldown.json" ]] || fail "cooldown.json not persisted"
if grep -q "circuit breaker" "$WORK/run11.log"; then fail "circuit breaker tripped despite healthy model"; fi
pass "fast-failing model is quarantined while healthy model completes the queue"

# --- 11. Verify error feedback injected into second model's prompt -----------
P12="$WORK/proj12"
make_project "$P12" 'code fake/wrong\ncode fake/check-feedback\ndocs fake/good\n' \
  $'RELAY_ERR_FEEDBACK=1\nRELAY_ERR_FEEDBACK_LINES=40'
(cd "$P12" && bash ops/relay/bootstrap.sh --dest "$WORK/proj12-relay" >/dev/null)
R12="$WORK/proj12-relay"
(cd "$R12" && bash ops/relay/watchdog.sh) 2>"$WORK/run12.log" || { cat "$WORK/run12.log"; fail "watchdog run 12"; }
summary="$(python3 "$R12/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=1 running=0 done=3 blocked=0 skipped=0" ]] || { cat "$WORK/run12.log"; fail "feedback summary: $summary"; }
grep -q "T01: done with fake/check-feedback" "$WORK/run12.log" || { cat "$WORK/run12.log"; fail "check-feedback model did not finish T01"; }
pass "state/<tid>.err feedback is injected into the next model's prompt"

# --- 12. Disk space guard aborts cleanly with exit 77 and leaves tasks pending
P13="$WORK/proj13"
make_project "$P13" 'code fake/good\ndocs fake/good\n' 'RELAY_MIN_DISK_MB=999999999'
(cd "$P13" && bash ops/relay/bootstrap.sh --dest "$WORK/proj13-relay" >/dev/null)
R13="$WORK/proj13-relay"
rc=0; (cd "$R13" && bash ops/relay/watchdog.sh) 2>"$WORK/run13.log" || rc=$?
[[ $rc -eq 77 ]] || { cat "$WORK/run13.log"; fail "expected exit 77 on low disk space, got $rc"; }
summary="$(python3 "$R13/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=4 running=0 done=0 blocked=0 skipped=0" ]] || { cat "$WORK/run13.log"; fail "disk guard blamed tasks: $summary"; }
pass "disk space guard aborts cleanly (exit 77) and leaves tasks pending"

# --- 13. Planted hooks/filters must not run code on the host ----------------
# The agent works inside the same .git the relay later runs git on: a hook or a
# filter command planted there would execute on the host (and could reach
# state/status.json). The change itself must still be committed.
P14="$WORK/proj14"
make_project "$P14" 'code fake/hooky\ndocs fake/good\n'
sed -i 's/"max_attempts": 3/"max_attempts": 1/' "$P14/ops/relay/TASKS_QUEUE.json"
git -C "$P14" -c user.name=t -c user.email=t@t commit -qam "single attempt"
(cd "$P14" && bash ops/relay/bootstrap.sh --dest "$WORK/proj14-relay" >/dev/null)
R14="$WORK/proj14-relay"
(cd "$R14" && bash ops/relay/watchdog.sh) 2>"$WORK/run14.log" || { cat "$WORK/run14.log"; fail "watchdog run 14"; }
summary="$(python3 "$R14/ops/relay/queue.py" summary | head -1)"
[[ "$summary" == "pending=1 running=0 done=3 blocked=0 skipped=0" ]] || { cat "$WORK/run14.log"; fail "hooky summary: $summary"; }
if ls "$P14.marks"/PWNED-* >/dev/null 2>&1; then
  ls "$P14.marks"/PWNED-* >&2
  fail "agent code ran on the host through .git (hooks/filters/diff)"
fi
for bad_key in remote.origin.uploadpack remote.origin.receivepack core.gitProxy core.alternateRefsCommand protocol.ext.allow; do
  if git -C "$R14" config --local --get "$bad_key" >/dev/null 2>&1; then
    fail "sanitize_git failed to remove $bad_key from .git/config"
  fi
done
grep -q '"tampered"' "$R14/ops/relay/TASKS_QUEUE.json" && fail "queue was tampered"
pass "planted hooks, filters, diff drivers and remote/protocol keys never run on the host"

echo "all e2e checks passed"
