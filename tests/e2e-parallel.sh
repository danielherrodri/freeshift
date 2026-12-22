#!/usr/bin/env bash
# End-to-end test of parallel mode (RELAY_PARALLEL > 1): a throwaway repo, the
# fake agent, no Docker, no network.
# Checks: tasks overlap, the per-pool cap holds, dependencies wait for the merge,
# a merge conflict re-runs the task on top of the new commits, a change that
# only passes alone is caught by the re-verify, out of quota is shared between
# workers, Ctrl+C leaves no worker behind, and serial mode is the default.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass() { printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; exit 1; }

# make_project DIR QUEUE_JSON MODELS EXTRA_ENV
make_project() {
  local dir="$1" queue="$2" models="$3" extra_env="${4:-}"
  mkdir -p "$dir/ops"
  git -C "$dir" init -q -b main
  cp -R "$SRC/relay" "$dir/ops/relay"
  rm -rf "$dir/ops/relay/state"
  echo base > "$dir/shared.txt"
  printf '%s\n' "$queue" > "$dir/ops/relay/TASKS_QUEUE.json"
  printf '%b' "$models" > "$dir/ops/relay/models.conf"
  cat > "$dir/ops/relay/relay.env" <<ENV
RELAY_RUNNER='bash $HERE/fake-agent.sh {model} {prompt_file}'
SANDBOX=0
RELAY_SLEEP=0
RELAY_MIN_RUNTIME=0
export FAKE_MARKS='$dir.marks'
$extra_env
ENV
  git -C "$dir" add -A
  git -C "$dir" -c user.name=t -c user.email=t@t commit -qm init
  (cd "$dir" && bash ops/relay/bootstrap.sh --dest "$dir-relay" >/dev/null)
}
summary() { python3 "$1/ops/relay/queue.py" summary | head -1; }

# overlap MARKS A B -> exit 0 when the runs of tasks A and B overlapped in time
overlap() {
  python3 - "$1/intervals" "$2" "$3" <<'PY'
import sys
runs = {}
for line in open(sys.argv[1]):
    t, a, b = line.split()
    runs.setdefault(t, []).append((float(a), float(b)))
x, y = runs[sys.argv[2]], runs[sys.argv[3]]
sys.exit(0 if any(a1 < b2 and a2 < b1 for a1, b1 in x for a2, b2 in y) else 1)
PY
}

# --- 1. Overlap, pool cap, dependencies, merge conflict ---------------------
Q1='{"defaults": {"max_attempts": 2},
 "tasks": [
  {"id": "P04", "title": "Shared line, slow", "prompt": "x", "verify_cmd": "grep -qx P04 shared.txt"},
  {"id": "P05", "title": "Shared line, fast", "prompt": "x", "verify_cmd": "grep -qx P05 shared.txt"},
  {"id": "P01", "title": "Write a", "prompt": "x", "verify_cmd": "grep -qx A a.txt"},
  {"id": "P02", "title": "Write P02", "prompt": "x", "verify_cmd": "grep -qx P02 P02.txt"},
  {"id": "P03", "title": "Needs a", "prompt": "x", "depends_on": ["P01"], "verify_cmd": "grep -qx C c.txt"},
  {"id": "D01", "title": "Doc one", "pool": "docs", "prompt": "x", "verify_cmd": "test -f D01.txt"},
  {"id": "D02", "title": "Doc two", "pool": "docs", "prompt": "x", "verify_cmd": "test -f D02.txt"}
 ]}'
P="$WORK/par"
make_project "$P" "$Q1" 'code fake/par\ndocs fake/par\n' \
  $'RELAY_PARALLEL=3\nRELAY_POOL_PARALLEL="docs=1"\nexport FAKE_SLEEP_P04=5 FAKE_SLEEP_P05=1'
R="$P-relay"
(cd "$R" && bash ops/relay/watchdog.sh) 2>"$WORK/run1.log" || { cat "$WORK/run1.log"; fail "parallel run"; }
s="$(summary "$R")"
[[ "$s" == "pending=0 running=0 done=7 blocked=0 skipped=0" ]] || { cat "$WORK/run1.log"; fail "summary: $s"; }
pass "parallel run finished all 7 tasks"

overlap "$P.marks" P04 P05 || fail "P04 and P05 did not run at the same time"
overlap "$P.marks" P04 P01 || fail "P04 and P01 did not run at the same time"
pass "tasks of the same pool ran at the same time"
if overlap "$P.marks" D01 D02; then fail "docs=1 was not respected"; fi
pass "per-pool cap (docs=1) holds"

p01_end="$(awk '$1=="P01"{e=$3} END{print e}' "$P.marks/intervals")"
p03_start="$(awk '$1=="P03"{print $2; exit}' "$P.marks/intervals")"
python3 -c "import sys; sys.exit(0 if $p03_start > $p01_end else 1)" || fail "P03 started before P01 finished"
[[ "$(git -C "$R" show relay/v1:c.txt)" == $'A\nC' ]] || fail "P03 did not see P01's change"
pass "a dependent task waits for its dependency to be merged"

grep -q "P04: merge conflict" "$WORK/run1.log" || { cat "$WORK/run1.log"; fail "no merge conflict for P04"; }
[[ "$(git -C "$R" show relay/v1:shared.txt)" == "P04" ]] || fail "P04 was not re-run on top of P05"
pass "a merge conflict re-runs the task on top of the new commits"

n="$(git -C "$R" rev-list --count main..relay/v1)"
[[ "$n" == 7 ]] || fail "expected 7 commits on relay/v1, got $n"
[[ -z "$(git -C "$R" status --porcelain)" ]] || fail "clone left dirty"
[[ ! -e "$R/ops/relay/state/workers" || -z "$(ls -A "$R/ops/relay/state/workers")" ]] || fail "worker clones left behind"
pass "one commit per task, clone clean, worker clones removed"

# --- 2. Passes alone, fails with the rest: caught by the re-verify ----------
Q2='{"defaults": {"max_attempts": 1},
 "tasks": [
  {"id": "P06", "title": "Needs no stop file", "prompt": "x", "verify_cmd": "test -f f.txt && test ! -e stop.txt"},
  {"id": "P07", "title": "Adds a stop file", "prompt": "x", "verify_cmd": "test -e stop.txt"}
 ]}'
P2="$WORK/reverify"
make_project "$P2" "$Q2" 'code fake/par\n' $'RELAY_PARALLEL=2\nexport FAKE_SLEEP_P06=3 FAKE_SLEEP_P07=1'
R2="$P2-relay"
(cd "$R2" && bash ops/relay/watchdog.sh) 2>"$WORK/run2.log" || { cat "$WORK/run2.log"; fail "re-verify run"; }
grep -q "P06: verify failed (1) after merging on top of newer commits" "$WORK/run2.log" \
  || { cat "$WORK/run2.log"; fail "re-verify did not catch P06"; }
s="$(summary "$R2")"
[[ "$s" == "pending=0 running=0 done=1 blocked=1 skipped=0" ]] || { cat "$WORK/run2.log"; fail "summary: $s"; }
if git -C "$R2" cat-file -e relay/v1:f.txt 2>/dev/null; then fail "P06's change reached the branch"; fi
pass "a change that only passes alone is kept off the branch"

# --- 3. Out of quota is shared between workers --------------------------------
Q3='{"tasks": [
  {"id": "Q01", "title": "First", "prompt": "x", "verify_cmd": "test -f Q01.txt"},
  {"id": "Q02", "title": "Second", "prompt": "x", "depends_on": ["Q01"], "verify_cmd": "test -f Q02.txt"}
 ]}'
P3="$WORK/quota"
make_project "$P3" "$Q3" 'code fake/quota\ncode fake/par\n' 'RELAY_PARALLEL=2'
R3="$P3-relay"
(cd "$R3" && bash ops/relay/watchdog.sh) 2>"$WORK/run3.log" || { cat "$WORK/run3.log"; fail "quota run"; }
[[ "$(summary "$R3")" == "pending=0 running=0 done=2 blocked=0 skipped=0" ]] || { cat "$WORK/run3.log"; fail "quota summary"; }
grep -q "Q01: fake/quota is out of quota" "$WORK/run3.log" || fail "Q01 did not hit the quota"
if grep -q "Q02 attempt .* with fake/quota$" "$WORK/run3.log"; then fail "Q02 tried a model another worker found out of quota"; fi
pass "a model out of quota in one worker is skipped by the next"

# --- 4. Ctrl+C stops every worker and leaves the tasks pending ---------------
Q4='{"tasks": [
  {"id": "S01", "title": "Slow one", "prompt": "x", "verify_cmd": "true"},
  {"id": "S02", "title": "Slow two", "prompt": "x", "verify_cmd": "true"}
 ]}'
P4="$WORK/stop"
make_project "$P4" "$Q4" 'code fake/par\n' $'RELAY_PARALLEL=2\nexport FAKE_SLEEP_S01=60 FAKE_SLEEP_S02=60'
R4="$P4-relay"
(cd "$R4" && exec bash ops/relay/watchdog.sh) 2>"$WORK/run4.log" &
wd=$!
for _ in $(seq 1 50); do
  [[ "$(grep -c 'worker started' "$WORK/run4.log" 2>/dev/null)" == 2 ]] && break
  sleep 0.2
done
# Observe only sessions created by this watchdog, including their grandchildren.
# A shared host can have unrelated "sleep 60" commands.
mapfile -t sessions < <(pgrep -P "$wd" -f -- '--worker S0[12]$')
[[ ${#sessions[@]} -eq 2 ]] || { kill -TERM "$wd"; fail "expected two worker sessions"; }
sleep 1
kill -TERM "$wd"; rc=0; wait "$wd" || rc=$?
[[ $rc -eq 130 ]] || { cat "$WORK/run4.log"; fail "watchdog exit $rc after TERM"; }
sleep 1
for sid in "${sessions[@]}"; do
  if ps -eo sid=,stat= | awk -v sid="$sid" '$1 == sid && $2 !~ /^Z/ { live=1 } END { exit !live }'; then
    fail "worker processes still running in session $sid after the watchdog stopped"
  fi
done
[[ "$(summary "$R4")" == "pending=2 running=0 done=0 blocked=0 skipped=0" ]] || fail "tasks not left pending: $(summary "$R4")"
[[ -z "$(ls -A "$R4/ops/relay/state/workers" 2>/dev/null)" ]] || fail "worker clones left after stop"
pass "stopping the watchdog stops every worker; tasks stay pending"

# --- 5. Serial is still the default ------------------------------------------
P5="$WORK/serial"
make_project "$P5" "$Q4" 'code fake/par\n' 'export FAKE_SLEEP_S01=1 FAKE_SLEEP_S02=1'
(cd "$P5-relay" && bash ops/relay/watchdog.sh) 2>"$WORK/run5.log" || { cat "$WORK/run5.log"; fail "serial run"; }
grep -q "parallel mode" "$WORK/run5.log" && fail "parallel mode without RELAY_PARALLEL"
if overlap "$P5.marks" S01 S02; then fail "serial mode ran two tasks at once"; fi
pass "without RELAY_PARALLEL the relay stays serial"

echo "all parallel e2e checks passed"
