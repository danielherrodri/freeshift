#!/usr/bin/env bash
# freeshift/relay/watchdog.sh — work the queue until it is empty, blocked or out of budget.
# Run it inside tmux in the clone made by bootstrap.sh:
#   tmux new -s myproject-relay
#   bash ops/relay/watchdog.sh
#   (Ctrl+B, then D to detach)
# With RELAY_PARALLEL=N (N > 1) it runs up to N independent tasks at once.
# It then also starts itself as "watchdog.sh --worker TASK" for each task;
# that form is internal, do not call it by hand.
# shellcheck shell=bash
# Protected runs never source the legacy environment or load its network settings.
if [[ "${1:-}" == "--offline" ]]; then
  shift
  exec python3 -E -s "$(dirname "${BASH_SOURCE[0]}")/develop.py" "$@"
fi
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT="$(repo_root)"                       # a worker's own clone in --worker mode
REL_RELAY="${RELAY_DIR#"$(clone_root)"/}"

WORKER_TID=""
if [[ "${1:-}" == "--worker" ]]; then
  [[ -n "${2:-}" && -n "${RELAY_WORK_ROOT:-}" ]] || die "--worker is internal to parallel mode"
  WORKER_TID="$2"
fi

[[ "$RELAY_PARALLEL" =~ ^[1-9][0-9]*$ ]] || die "RELAY_PARALLEL must be a whole number >= 1 (got '$RELAY_PARALLEL')"

if [[ -z "$WORKER_TID" ]]; then
  # One watchdog per clone.
  exec 9>"$STATE_DIR/watchdog.lock"
  flock -n 9 || die "another watchdog is already running in this clone"

  guard_clone
  sanitize_git "$(clone_root)"  # a crashed earlier run may have left planted hooks
  sandbox_cleanup   # containers left by a crashed or killed earlier run

  # Freeze the queue and specs for this run, outside the agent's reach.
  rm -rf "$STATE_DIR/run"; mkdir -p "$STATE_DIR/run"
  cp "$RELAY_QUEUE" "$STATE_DIR/run/TASKS_QUEUE.json"
  if [[ -d "$RELAY_SPECS_DIR" ]]; then cp -R "$RELAY_SPECS_DIR" "$STATE_DIR/run/specs"; fi
  export RELAY_QUEUE="$STATE_DIR/run/TASKS_QUEUE.json" RELAY_SPECS_DIR="$STATE_DIR/run/specs" RELAY_STATE_DIR="$STATE_DIR"
  queue validate --legacy >/dev/null || { queue validate --legacy; die "queue is invalid"; }
  queue recover >/dev/null
else
  # Worker mode: the main watchdog already froze the queue; use its copy and
  # shared STATE_DIR so docker-build.lock and logs stay shared across workers.
  export RELAY_QUEUE="$STATE_DIR/run/TASKS_QUEUE.json" RELAY_SPECS_DIR="$STATE_DIR/run/specs" RELAY_STATE_DIR="$STATE_DIR"
fi

START_TS="${RELAY_START_TS:-$(date +%s)}"
DONE_THIS_RUN=0
STOP_REASON="queue finished"

on_exit() {
  local rc=$?
  stop_workers
  sandbox_cleanup
  # Belt and braces: anything still marked "running" belongs to a task whose
  # worker is gone (or never got registered before the stop); put it back.
  queue recover >/dev/null || true
  log "watchdog stopped ($STOP_REASON). $(queue summary | head -1)"
  notify "freeshift: stopped ($STOP_REASON). $(queue summary | head -1)"
  exit "$rc"
}

# Parallel mode: workers still running when the watchdog stops (Ctrl+C, a
# fatal error). Each runs in its own session, so its agent, `timeout` and
# docker CLI all get the signal; sandbox_cleanup then removes the containers.
declare -A WORKER_PID=() WORKER_POOL=() MERGE_TRIES=()
stop_workers() {
  local tid pid
  ((${#WORKER_PID[@]})) || return 0
  for tid in "${!WORKER_PID[@]}"; do
    pid="${WORKER_PID[$tid]}"
    pkill -TERM -s "$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
  done
  sleep 2
  for tid in "${!WORKER_PID[@]}"; do
    pid="${WORKER_PID[$tid]}"
    pkill -KILL -s "$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true
    queue mark "$tid" pending --note "watchdog stopped while it ran" || true
    rm -rf "$STATE_DIR/workers/$tid"
  done
  WORKER_PID=()
}

if [[ -z "$WORKER_TID" ]]; then
  trap on_exit EXIT
  trap 'STOP_REASON="interrupted"; exit 130' INT TERM
fi

restore() {
  local base="$1"
  sanitize_git "$ROOT"   # the agent (or the tests it wrote) may have planted hooks
  git -C "$ROOT" reset --hard -q "$base"
  git -C "$ROOT" clean -fdq   # untracked only; ignored files (state/, relay.env) stay
}

# Keep what an attempt left before it is thrown away (out of quota mid-task),
# as a patch outside the agent's reach. The retry still starts from the last
# clean commit; the patch is only there for you to read or apply by hand.
save_partial() {
  local base="$1" out="$2"
  git -C "$ROOT" add -A || true   # a planted required filter must not kill the run
  if ! git -C "$ROOT" diff --cached --quiet "$base"; then
    mkdir -p "$(dirname "$out")"
    git -C "$ROOT" diff --cached --binary "$base" >"$out"
    log "partial work saved to ${out#"$ROOT"/}"
  fi
  git -C "$ROOT" reset -q
}

# Returns 0 when the staged change touches the relay folder (not allowed).
# Fixed-prefix match: $REL_RELAY is a path, not a regex.
touches_relay() {
  git -C "$ROOT" diff --cached --name-only |
    awk -v p="$REL_RELAY/" 'index($0, p) == 1 { ok = 1 } END { exit !ok }'
}

run_task() {
  local tid="$1" pool verify max_attempts title base prompt_host prompt_arg
  if ! check_disk_space; then
    queue mark "$tid" pending --note "low disk space (< ${RELAY_MIN_DISK_MB}MB free)"
    STOP_REASON="low disk space (< ${RELAY_MIN_DISK_MB}MB free in $STATE_DIR)"
    exit 77
  fi
  pool="$(queue get "$tid" pool)"
  verify="$(queue get "$tid" verify_cmd)"
  title="$(queue get "$tid" title)"
  max_attempts="$(queue get "$tid" max_attempts)"
  max_attempts="${max_attempts:-$RELAY_MAX_ATTEMPTS}"
  base="$(git -C "$ROOT" rev-parse HEAD)"

  [[ -f "$RELAY_MODELS" ]] || die "missing $RELAY_MODELS (copy models.conf.example)"
  local models=()
  mapfile -t models < <(models_for "$pool")
  [[ ${#models[@]} -gt 0 ]] || die "pool '$pool' has no models in $RELAY_MODELS"

  prompt_host="$STATE_DIR/prompts/$tid.md"
  if [[ "$SANDBOX" == "1" ]]; then prompt_arg=/relay/prompt.md; else prompt_arg="$prompt_host"; fi

  queue mark "$tid" running
  log "== $tid ($title) pool=$pool attempts<=$max_attempts"

  local attempt model inner cmd vcmd cname logf vlogf errf t0 elapsed rc vrc k pick try=0 quota_waits=0 used_sandbox=0 img_rebuilt=0
  local cur_backoff="$RELAY_QUOTA_BACKOFF" has_healthy=0 now_ts deadline remaining wait_sec ff_out ff_kind ff_a ff_b
  local -A quota_out=()   # models out of quota since the last wait
  errf="$STATE_DIR/$tid.err"
  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    # First healthy (non-quarantined) model in rotation that still has quota.
    model=""
    has_healthy=0
    for ((k = 0; k < ${#models[@]}; k++)); do
      pick="${models[$(((attempt - 1 + k) % ${#models[@]}))]}"
      if model_is_quarantined "$pick"; then continue; fi
      has_healthy=1
      if [[ -z "${quota_out[$pick]:-}" ]] && ! quota_is_out "$pick"; then model="$pick"; break; fi
    done
    if ((has_healthy == 0)); then
      queue mark "$tid" pending --note "circuit breaker: all models in pool '$pool' quarantined"
      log "$tid: circuit breaker: all models in pool '$pool' are quarantined; task left pending"
      STOP_REASON="circuit breaker: all models in pool '$pool' quarantined; see $STATE_DIR/logs/$tid-*"
      exit 2
    fi
    if [[ -z "$model" ]]; then
      quota_waits=$((quota_waits + 1))
      now_ts=$(date +%s)
      deadline=$((START_TS + RELAY_MAX_HOURS * 3600))
      remaining=$((deadline - now_ts))
      if [[ "$RELAY_WAIT_QUOTA" == "1" ]]; then
        if ((remaining <= 0)); then
          queue mark "$tid" pending --note "time budget of ${RELAY_MAX_HOURS}h reached while waiting for quota"
          log "$tid: time budget of ${RELAY_MAX_HOURS}h reached while waiting for quota; task left pending"
          STOP_REASON="time budget of ${RELAY_MAX_HOURS}h used"
          exit 0
        fi
        wait_sec="$cur_backoff"
        ((wait_sec > RELAY_QUOTA_MAX_BACKOFF)) && wait_sec="$RELAY_QUOTA_MAX_BACKOFF"
        ((wait_sec > remaining)) && wait_sec="$remaining"
        log "$tid: every healthy model in pool '$pool' is out of quota; waiting ${wait_sec}s (continuous wait #$quota_waits)"
        notify "freeshift: $tid waiting ${wait_sec}s for quota (pool $pool, continuous wait #$quota_waits)"
        if is_parallel; then
          for pick in "${models[@]}"; do
            model_is_quarantined "$pick" || quota_mark "$pick" "$wait_sec"
          done
        fi
        sleep "$wait_sec"
        cur_backoff=$((cur_backoff * 2))
        ((cur_backoff > RELAY_QUOTA_MAX_BACKOFF)) && cur_backoff="$RELAY_QUOTA_MAX_BACKOFF"
        quota_out=()
        ((attempt--)) || true
        continue
      fi
      if ((quota_waits > RELAY_QUOTA_MAX_WAITS)) || ((remaining < RELAY_QUOTA_BACKOFF)); then
        queue mark "$tid" pending --note "out of quota in pool '$pool'; retry in the next run"
        log "$tid: every model in pool '$pool' is out of quota; task left pending"
        STOP_REASON="out of quota in pool '$pool'; $tid left pending for the next run"
        exit 75
      fi
      log "$tid: every model in pool '$pool' is out of quota; waiting ${RELAY_QUOTA_BACKOFF}s (wait $quota_waits/$RELAY_QUOTA_MAX_WAITS)"
      notify "freeshift: $tid waiting ${RELAY_QUOTA_BACKOFF}s for quota (pool $pool)"
      sleep "$RELAY_QUOTA_BACKOFF"
      quota_out=()
      ((attempt--)) || true
      continue
    fi

    # Rebuild the prompt cleanly each attempt and append bounded feedback from
    # a prior verify failure on this task (if any), without touching repo files.
    queue prompt "$tid" >"$prompt_host"
    append_err_feedback "$errf" "$prompt_host"

    try=$((try + 1))
    logf="$STATE_DIR/logs/$tid-$attempt-${model//[\/:]/_}.log"
    [[ -f "$logf" ]] && logf="$STATE_DIR/logs/$tid-$attempt-${model//[\/:]/_}-$try.log"
    # A task re-run after a merge conflict must not overwrite its earlier logs.
    k=2; while [[ -f "$logf" ]]; do logf="${logf%.log}.$k.log"; k=$((k + 1)); done
    used_sandbox=0
    if is_agy "$model" && [[ "$AGY_SANDBOX" != "1" ]]; then
      inner="$(render_attempt "$model" "$(cat "$prompt_host")" "$prompt_host")" \
        || die "RELAY_AGY_RUNNER template is broken; run doctor.sh"
      cname="freeshift-$$-$tid-$try"
      cmd="$(SANDBOX=0 sandbox_wrap "$inner")"
    else
      inner="$(render_attempt "$model" "$(cat "$prompt_host")" "$prompt_arg")" \
        || die "runner template is broken; run doctor.sh"
      cname="freeshift-$$-$tid-$try"
      cmd="$(sandbox_wrap "$inner" "$prompt_host" "$cname")"
      [[ "$SANDBOX" == "1" ]] && used_sandbox=1
    fi

    log "$tid attempt $attempt/$max_attempts with $model"
    t0=$(date +%s)
    if timeout --kill-after=30 "$RELAY_TASK_TIMEOUT" bash -c "$cmd" </dev/null 9>&- >"$logf" 2>&1; then rc=0; else rc=$?; fi
    sandbox_kill "$cname"   # a stubborn agent survives `timeout`; stop it before touching /work
    sanitize_git "$ROOT"    # drop hooks/filters it planted before any host-side git runs
    elapsed=$(($(date +%s) - t0))

    # Missing Docker image (exit 125, e.g. pruned mid-shift): rebuild once and
    # retry without spending an attempt or tripping the circuit breaker.
    if [[ "$used_sandbox" == "1" ]] && is_missing_image_error "$logf" "$rc"; then
      log "$tid: sandbox image $SANDBOX_IMAGE missing during agent run (exit 125)"
      restore "$base"
      if ((img_rebuilt == 0)) && ensure_worker_image; then
        img_rebuilt=1
        ((attempt--)) || true
        continue
      fi
      queue mark "$tid" pending --note "sandbox image $SANDBOX_IMAGE missing and docker build failed"
      STOP_REASON="sandbox image $SANDBOX_IMAGE missing and docker build failed; see $STATE_DIR/logs/docker-build.log"
      exit 76
    fi
    img_rebuilt=0

    # Out of quota is not a failure: next model, same attempt, clean tree.
    if [[ $rc -ne 0 ]] && is_quota_error "$logf" "$rc"; then
      queue mark "$tid" running --model "$model" --note "$model out of quota"
      log "$tid: $model is out of quota (exit $rc); not counted as a failure"
      save_partial "$base" "$STATE_DIR/partial/$tid-$try-${model//[\/:]/_}.patch"
      restore "$base"
      model_clear_fast_fails "$model"   # it reached the provider: the setup works
      quota_out[$model]=1
      quota_mark "$model"   # parallel mode: the other workers skip it too
      ((attempt--)) || true
      continue
    fi

    # Fast failure (< RELAY_MIN_RUNTIME): quarantine this model after
    # RELAY_MODEL_FAST_FAILS consecutive fast failures; only trip the global
    # circuit breaker (exit 2) when no healthy model remains in the pool.
    if [[ $rc -ne 0 && $elapsed -lt $RELAY_MIN_RUNTIME ]]; then
      ff_out="$(model_record_fast_fail "$model")"
      read -r ff_kind ff_a ff_b <<<"$ff_out"
      restore "$base"
      if [[ "$ff_kind" == "quarantined" ]]; then
        log "$tid: $model quarantined for ${RELAY_MODEL_COOLDOWN}s after $ff_a consecutive fast failures (exit $rc in ${elapsed}s): $(tail -n 3 "$logf" | tr '\n' ' ')"
      else
        log "$tid: $model exited $rc after ${elapsed}s (fast failure $ff_a/$ff_b): $(tail -n 3 "$logf" | tr '\n' ' ')"
      fi
      if ! pool_has_healthy_model "$pool"; then
        queue mark "$tid" pending --note "circuit breaker: all models in pool '$pool' quarantined"
        STOP_REASON="circuit breaker: all models in pool '$pool' quarantined; see $logf"
        exit 2
      fi
      ((attempt--)) || true  # a fast infra failure does not spend the task's attempts
      continue
    fi
    model_clear_fast_fails "$model"
    cur_backoff="$RELAY_QUOTA_BACKOFF"
    queue mark "$tid" running --attempt --model "$model"

    if [[ $rc -ne 0 ]]; then
      log "$tid: $model exited $rc after ${elapsed}s"
      queue mark "$tid" running --fail-model "$model"
      restore "$base"; continue
    fi

    # The agent may have committed on its own: fold that into one relay commit.
    git -C "$ROOT" reset --soft -q "$base"
    git -C "$ROOT" add -A || true   # a planted required filter must not kill the run
    if git -C "$ROOT" diff --cached --quiet; then
      # Some CLIs print the quota error and still exit 0.
      if is_quota_error "$logf" "$rc"; then
        log "$tid: $model made no changes and reported it is out of quota; not counted as a failure"
        restore "$base"; quota_out[$model]=1; quota_mark "$model"
        ((attempt--)) || true
        continue
      fi
      log "$tid: $model made no changes"
      queue mark "$tid" running --fail-model "$model"
      restore "$base"; continue
    fi
    if touches_relay; then
      log "$tid: $model edited the relay folder; discarded"
      queue mark "$tid" running --fail-model "$model"
      restore "$base"; continue
    fi

    # Verify runs in the sandbox too: the tests may be code the agent just wrote.
    vlogf="$STATE_DIR/logs/$tid-verify.$$.$try.tmp"
    vcmd="$(sandbox_wrap "$verify" "" "$cname-verify")"
    if timeout --kill-after=30 "$VERIFY_TIMEOUT" bash -c "$vcmd" </dev/null 9>&- >"$vlogf" 2>&1; then vrc=0; else vrc=$?; fi
    sandbox_kill "$cname-verify"
    if [[ "$SANDBOX" == "1" ]] && is_missing_image_error "$vlogf" "$vrc"; then
      cat "$vlogf" >>"$logf"
      log "$tid: sandbox image $SANDBOX_IMAGE missing during verify (exit 125)"
      if ((img_rebuilt == 0)) && ensure_worker_image; then
        img_rebuilt=1
        if timeout --kill-after=30 "$VERIFY_TIMEOUT" bash -c "$vcmd" </dev/null 9>&- >"$vlogf" 2>&1; then vrc=0; else vrc=$?; fi
        sandbox_kill "$cname-verify"
      else
        rm -f "$vlogf"
        restore "$base"
        queue mark "$tid" pending --note "sandbox image $SANDBOX_IMAGE missing during verify and docker build failed"
        STOP_REASON="sandbox image $SANDBOX_IMAGE missing and docker build failed; see $STATE_DIR/logs/docker-build.log"
        exit 76
      fi
      if [[ "$SANDBOX" == "1" ]] && is_missing_image_error "$vlogf" "$vrc"; then
        cat "$vlogf" >>"$logf"
        rm -f "$vlogf"
        restore "$base"
        queue mark "$tid" pending --note "sandbox image $SANDBOX_IMAGE still missing after rebuild"
        STOP_REASON="sandbox image $SANDBOX_IMAGE missing after rebuild; see $STATE_DIR/logs/docker-build.log"
        exit 76
      fi
    fi
    cat "$vlogf" >>"$logf"
    if [[ $vrc -ne 0 ]]; then
      write_verify_error "$tid" "$model" "$vrc" "$verify" "$vlogf" "$errf" "${logf#"$STATE_DIR"/}"
      rm -f "$vlogf"
      queue mark "$tid" running --fail-model "$model"
      log "$tid: verify failed ($vrc) after $model (summary in state/$tid.err)"
      restore "$base"; continue
    fi
    rm -f "$vlogf" "$errf"
    # Verify ran agent-written tests in the same tree: sanitize again before
    # the commit below (restore() already covers every failure path).
    sanitize_git "$ROOT"

    # Commit exactly what the agent changed (staged above). Whatever verify
    # left behind (__pycache__, coverage, build output) is thrown away.
    git -C "$ROOT" checkout -q -- .
    git -C "$ROOT" clean -fdq
    git -C "$ROOT" -c user.name="${RELAY_GIT_NAME:-freeshift}" -c user.email="${RELAY_GIT_EMAIL:-freeshift@localhost}" \
      commit -q -m "$tid: $title" -m "Model: $model
Attempt: $attempt
Verified with: $verify"
    if [[ -n "$WORKER_TID" ]]; then
      # Parallel mode: the main watchdog merges it into the relay branch.
      mkdir -p "$STATE_DIR/results"
      printf '%s %s %s\n' "$(git -C "$ROOT" rev-parse HEAD)" "$base" "$model" >"$STATE_DIR/results/$tid"
      queue mark "$tid" running --note "verified with $model in ${elapsed}s; waiting to be merged"
      log "$tid: verified with $model; handing over to be merged"
      return 0
    fi
    queue mark "$tid" "done" --commit "$(git -C "$ROOT" rev-parse --short HEAD)" --note "ok in ${elapsed}s"
    log "$tid: done with $model"
    notify "freeshift: $tid done ($model)"
    DONE_THIS_RUN=$((DONE_THIS_RUN + 1))
    return 0
  done

  local bnote="failed $max_attempts attempts; logs in state/logs/$tid-*"
  if [[ -f "$errf" ]]; then bnote="failed $max_attempts attempts; see state/$tid.err and state/logs/$tid-*"; fi
  queue mark "$tid" blocked --note "$bnote"
  log "$tid: blocked"
  notify "freeshift: $tid blocked after $max_attempts attempts"
}

if [[ -n "$WORKER_TID" ]]; then
  # Worker mode: one task in its own clone, then exit. Exit codes tell the
  # main watchdog what happened: 0 (verified or blocked), 75 (out of quota),
  # 2 (circuit breaker), anything else (fatal).
  run_task "$WORKER_TID"
  exit 0
fi

# ---------------------------------------------------------------------------
# Parallel mode (RELAY_PARALLEL > 1)
#
# The main watchdog schedules, the workers work. Each worker gets a fresh local
# clone of the relay branch under state/workers/TASK and runs the same
# run_task as serial mode there (attempts, fallback, quota, verify, one
# commit). The main watchdog then merges the commits into the relay branch one
# at a time: a fast-forward when nothing landed meanwhile, otherwise a
# cherry-pick followed by verify_cmd again, on top of what landed. A conflict
# or a failing re-verify sends the task back to pending, to run again on top
# of the new commits; after RELAY_MERGE_RETRIES re-runs it is blocked.
# ---------------------------------------------------------------------------
PAR_RC=0

start_worker() {
  local tid="$1" pool="$2" wdir="$STATE_DIR/workers/$1"
  rm -rf "$wdir" "$STATE_DIR/results/$tid"
  git clone -q "$ROOT" "$wdir"      # local clone: objects hard-linked, real .git for the agent
  git -C "$wdir" remote remove origin
  # Register the worker BEFORE marking it running: `queue mark` is slow, and a
  # watchdog stopped in the middle of this function must still see the task in
  # stop_workers (otherwise it stays "running" forever).
  RELAY_WORK_ROOT="$wdir" RELAY_START_TS="$START_TS" \
    setsid bash "$RELAY_DIR/watchdog.sh" --worker "$tid" </dev/null 9>&- &
  WORKER_PID[$tid]=$!
  WORKER_POOL[$tid]="$pool"
  queue mark "$tid" running --note "worker started"
  log "$tid: worker started (pool $pool)"
}

# requeue TASK WHY: back to pending to run again on the new commits, or blocked.
requeue() {
  local tid="$1" why="$2" n
  n=$((${MERGE_TRIES[$tid]:-0} + 1)); MERGE_TRIES[$tid]=$n
  if ((n > RELAY_MERGE_RETRIES)); then
    queue mark "$tid" blocked --note "$why; still failing after $RELAY_MERGE_RETRIES re-run(s)"
    log "$tid: blocked ($why)"
    notify "freeshift: $tid blocked ($why)"
  else
    queue mark "$tid" pending --note "$why; runs again on top of the new commits"
    log "$tid: $why; it runs again on top of the new commits"
  fi
}

merge_result() {
  local tid="$1" wdir="$STATE_DIR/workers/$1" sha wbase model before verify vcmd vrc title vlogf errf
  errf="$STATE_DIR/$tid.err"
  read -r sha wbase model <"$STATE_DIR/results/$tid"
  before="$(git -C "$ROOT" rev-parse HEAD)"
  sanitize_git "$wdir"   # the worker's clone is agent-touched (fetch runs git on it)
  git -C "$ROOT" fetch -q "$wdir" HEAD
  [[ "$(git -C "$ROOT" rev-parse FETCH_HEAD)" == "$sha" ]] || die "$tid: worker result does not match its clone"
  if [[ "$before" == "$wbase" ]]; then
    git -C "$ROOT" merge -q --ff-only FETCH_HEAD
  else
    if ! git -C "$ROOT" -c user.name="${RELAY_GIT_NAME:-freeshift}" -c user.email="${RELAY_GIT_EMAIL:-freeshift@localhost}" \
      cherry-pick FETCH_HEAD >>"$WATCHDOG_LOG" 2>&1; then
      git -C "$ROOT" cherry-pick --abort 2>/dev/null || true
      restore "$before"
      requeue "$tid" "merge conflict with tasks that finished first"
      return 0
    fi
    # It applied, but was only verified alone: check it again with the rest.
    verify="$(queue get "$tid" verify_cmd)"
    vlogf="$STATE_DIR/logs/$tid-merge-verify.$$.tmp"
    vcmd="$(sandbox_wrap "$verify" "" "freeshift-$$-$tid-merge")"
    if timeout --kill-after=30 "$VERIFY_TIMEOUT" bash -c "$vcmd" </dev/null 9>&- >"$vlogf" 2>&1; then vrc=0; else vrc=$?; fi
    sandbox_kill "freeshift-$$-$tid-merge"
    if [[ "$SANDBOX" == "1" ]] && is_missing_image_error "$vlogf" "$vrc"; then
      cat "$vlogf" >>"$STATE_DIR/logs/$tid-merge.log"
      log "$tid: sandbox image $SANDBOX_IMAGE missing during merge verify (exit 125)"
      if ensure_worker_image; then
        if timeout --kill-after=30 "$VERIFY_TIMEOUT" bash -c "$vcmd" </dev/null 9>&- >"$vlogf" 2>&1; then vrc=0; else vrc=$?; fi
        sandbox_kill "freeshift-$$-$tid-merge"
      else
        rm -f "$vlogf"
        restore "$before"
        queue mark "$tid" pending --note "sandbox image $SANDBOX_IMAGE missing during merge verify and docker build failed"
        PAR_RC=76
        STOP_REASON="sandbox image $SANDBOX_IMAGE missing and docker build failed; see $STATE_DIR/logs/docker-build.log"
        return 0
      fi
      if [[ "$SANDBOX" == "1" ]] && is_missing_image_error "$vlogf" "$vrc"; then
        cat "$vlogf" >>"$STATE_DIR/logs/$tid-merge.log"
        rm -f "$vlogf"
        restore "$before"
        queue mark "$tid" pending --note "sandbox image $SANDBOX_IMAGE still missing after rebuild"
        PAR_RC=76
        STOP_REASON="sandbox image $SANDBOX_IMAGE missing after rebuild; see $STATE_DIR/logs/docker-build.log"
        return 0
      fi
    fi
    cat "$vlogf" >>"$STATE_DIR/logs/$tid-merge.log"
    if [[ $vrc -ne 0 ]]; then
      write_verify_error "$tid" "$model" "$vrc" "$verify" "$vlogf" "$errf" "logs/$tid-merge.log"
      rm -f "$vlogf"
      restore "$before"
      requeue "$tid" "verify failed ($vrc) after merging on top of newer commits"
      return 0
    fi
    rm -f "$vlogf"
    sanitize_git "$ROOT"   # re-verify ran in this tree; clean up before touching git
    git -C "$ROOT" checkout -q -- .
    git -C "$ROOT" clean -fdq
  fi
  rm -f "$errf"
  title="$(queue get "$tid" title)"
  queue mark "$tid" "done" --commit "$(git -C "$ROOT" rev-parse --short HEAD)" --note "ok with $model, merged"
  log "$tid: done with $model ($title), merged into $(git -C "$ROOT" rev-parse --abbrev-ref HEAD)"
  notify "freeshift: $tid done ($model)"
  DONE_THIS_RUN=$((DONE_THIS_RUN + 1))
}

# A worker exited: merge its commit, or decide whether the run goes on.
reap_workers() {
  local tid pid rc
  for tid in "${!WORKER_PID[@]}"; do
    pid="${WORKER_PID[$tid]}"
    if kill -0 "$pid" 2>/dev/null; then continue; fi
    rc=0; wait "$pid" || rc=$?
    unset "WORKER_PID[$tid]" "WORKER_POOL[$tid]"
    case "$rc" in
      0) if [[ -f "$STATE_DIR/results/$tid" ]]; then merge_result "$tid"; fi ;;  # else blocked
      75) PAR_RC=75; STOP_REASON="out of quota; $tid left pending for the next run" ;;
      76) PAR_RC=76; STOP_REASON="sandbox image build failed for $tid; see $STATE_DIR/logs/docker-build.log" ;;
      77) PAR_RC=77; STOP_REASON="low disk space (< ${RELAY_MIN_DISK_MB}MB free in $STATE_DIR)" ;;
      2) PAR_RC=2; STOP_REASON="circuit breaker in the worker for $tid; see its logs" ;;
      *) PAR_RC=1; STOP_REASON="worker for $tid failed (exit $rc); see $WATCHDOG_LOG"
         queue mark "$tid" pending --note "worker failed (exit $rc)" ;;
    esac
    rm -rf "$STATE_DIR/workers/$tid" "$STATE_DIR/results/$tid"
  done
}

run_parallel() {
  local stopping="" tid pool n busy ready
  rm -rf "$STATE_DIR/workers" "$STATE_DIR/results" "$STATE_DIR/quota"
  log "parallel mode: up to $RELAY_PARALLEL tasks at once${RELAY_POOL_PARALLEL:+ (per pool: $RELAY_POOL_PARALLEL)}"
  while true; do
    reap_workers
    if [[ -z "$stopping" ]]; then
      if ((PAR_RC != 0)); then stopping=1
      elif (($(date +%s) - START_TS >= RELAY_MAX_HOURS * 3600)); then
        STOP_REASON="time budget of ${RELAY_MAX_HOURS}h used"; stopping=1
      elif ((RELAY_MAX_TASKS > 0 && DONE_THIS_RUN >= RELAY_MAX_TASKS)); then
        STOP_REASON="task budget of $RELAY_MAX_TASKS reached"; stopping=1
      elif ! check_disk_space; then
        PAR_RC=77
        STOP_REASON="low disk space (< ${RELAY_MIN_DISK_MB}MB free in $STATE_DIR)"
        stopping=1
      fi
      [[ -z "$stopping" ]] || log "no new tasks: $STOP_REASON; waiting for ${#WORKER_PID[@]} running task(s)"
    fi
    ready=0
    if [[ -z "$stopping" ]]; then
      while read -r tid pool; do
        [[ -n "$tid" ]] || continue
        ready=$((ready + 1))
        if ! pool_has_healthy_model "$pool"; then
          PAR_RC=2
          STOP_REASON="circuit breaker: all models in pool '$pool' are quarantined"
          stopping=1
          break
        fi
        ((${#WORKER_PID[@]} < RELAY_PARALLEL)) || break
        if ((RELAY_MAX_TASKS > 0 && DONE_THIS_RUN + ${#WORKER_PID[@]} >= RELAY_MAX_TASKS)); then break; fi
        busy=0
        for n in "${WORKER_POOL[@]}"; do [[ "$n" == "$pool" ]] && busy=$((busy + 1)); done
        ((busy < $(pool_cap "$pool"))) || continue
        pool_has_quota "$pool" || continue   # its models are resting; a later loop retries
        start_worker "$tid" "$pool"
      done < <(queue ready)
    fi
    if ((${#WORKER_PID[@]} == 0)); then
      sandbox_cleanup   # idle between waves: safe to reap any orphan clone containers
      [[ -z "$stopping" ]] || break
      if ((ready == 0)); then STOP_REASON="no runnable tasks left"; break; fi
    fi
    sleep 1
  done
}

if ! check_disk_space; then
  STOP_REASON="low disk space (< ${RELAY_MIN_DISK_MB}MB free in $STATE_DIR)"
  exit 77
fi

if [[ "$SANDBOX" == "1" ]]; then
  ensure_worker_image || {
    STOP_REASON="sandbox image $SANDBOX_IMAGE could not be built; see $STATE_DIR/logs/docker-build.log"
    exit 76
  }
fi

log "watchdog started in $ROOT on $(git -C "$ROOT" rev-parse --abbrev-ref HEAD)"
notify "freeshift: watchdog started. $(queue summary | head -1)"

if is_parallel; then
  [[ -f "$RELAY_MODELS" ]] || die "missing $RELAY_MODELS (copy models.conf.example)"
  command -v setsid >/dev/null || die "parallel mode needs setsid (util-linux)"
  for item in $RELAY_POOL_PARALLEL; do
    [[ "$item" =~ ^[A-Za-z0-9_.-]+=[1-9][0-9]*$ ]] || die "RELAY_POOL_PARALLEL entry '$item' is not POOL=N"
  done
  run_parallel
  ((PAR_RC == 0)) || exit "$PAR_RC"
fi

while ! is_parallel; do
  if (($(date +%s) - START_TS >= RELAY_MAX_HOURS * 3600)); then
    STOP_REASON="time budget of ${RELAY_MAX_HOURS}h used"; break
  fi
  if ((RELAY_MAX_TASKS > 0 && DONE_THIS_RUN >= RELAY_MAX_TASKS)); then
    STOP_REASON="task budget of $RELAY_MAX_TASKS reached"; break
  fi
  if ! check_disk_space; then
    STOP_REASON="low disk space (< ${RELAY_MIN_DISK_MB}MB free in $STATE_DIR)"
    exit 77
  fi
  if ! TID="$(queue next)"; then
    STOP_REASON="no runnable tasks left"; break
  fi
  run_task "$TID"   # called bare so errexit stays on inside it
  sandbox_cleanup   # periodic sweep of clone containers between tasks
  sleep "$RELAY_SLEEP"
done

if [[ "${RELAY_AUTO_PR:-0}" == "1" && $DONE_THIS_RUN -gt 0 ]]; then
  bash "$RELAY_DIR/publish.sh" || log "publish failed; branch left local"
fi
