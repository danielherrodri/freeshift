#!/usr/bin/env bash
# freeshift/relay/watchdog.sh — work the queue until it is empty, blocked or out of budget.
# Run it inside tmux in the clone made by bootstrap.sh:
#   tmux new -s myproject-relay
#   bash ops/relay/watchdog.sh
#   (Ctrl+B, then D to detach)
# shellcheck shell=bash
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT="$(repo_root)"
REL_RELAY="${RELAY_DIR#"$ROOT"/}"

# One watchdog per clone.
exec 9>"$STATE_DIR/watchdog.lock"
flock -n 9 || die "another watchdog is already running in this clone"

guard_clone
sandbox_cleanup   # containers left by a crashed or killed earlier run
queue validate >/dev/null || { queue validate; die "queue is invalid"; }

# Freeze the queue and specs for this run, outside the agent's reach.
rm -rf "$STATE_DIR/run"; mkdir -p "$STATE_DIR/run"
cp "$RELAY_QUEUE" "$STATE_DIR/run/TASKS_QUEUE.json"
if [[ -d "$RELAY_SPECS_DIR" ]]; then cp -R "$RELAY_SPECS_DIR" "$STATE_DIR/run/specs"; fi
export RELAY_QUEUE="$STATE_DIR/run/TASKS_QUEUE.json" RELAY_SPECS_DIR="$STATE_DIR/run/specs" RELAY_STATE_DIR="$STATE_DIR"
queue recover >/dev/null

START_TS=$(date +%s)
INFRA_FAILS=0
DONE_THIS_RUN=0
STOP_REASON="queue finished"

on_exit() {
  local rc=$?
  sandbox_cleanup
  log "watchdog stopped ($STOP_REASON). $(queue summary | head -1)"
  notify "freeshift: stopped ($STOP_REASON). $(queue summary | head -1)"
  exit "$rc"
}
trap on_exit EXIT
trap 'STOP_REASON="interrupted"; exit 130' INT TERM

restore() {
  local base="$1"
  git -C "$ROOT" reset --hard -q "$base"
  git -C "$ROOT" clean -fdq   # untracked only; ignored files (state/, relay.env) stay
}

# Returns 0 when the staged change touches the relay folder (not allowed).
touches_relay() {
  git -C "$ROOT" diff --cached --name-only | grep -q "^$REL_RELAY/"
}

run_task() {
  local tid="$1" pool verify max_attempts title base prompt_host prompt_arg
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
  queue prompt "$tid" >"$prompt_host"
  if [[ "$SANDBOX" == "1" ]]; then prompt_arg=/relay/prompt.md; else prompt_arg="$prompt_host"; fi

  queue mark "$tid" running
  log "== $tid ($title) pool=$pool attempts<=$max_attempts"

  local attempt model inner cmd vcmd cname logf t0 elapsed rc vrc
  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    model="${models[$(((attempt - 1) % ${#models[@]}))]}"
    logf="$STATE_DIR/logs/$tid-$attempt-${model//\//_}.log"
    inner="$(render_runner "$model" "$(cat "$prompt_host")" "$prompt_arg")" \
      || die "RELAY_RUNNER template is broken; run doctor.sh"
    cname="freeshift-$$-$tid-$attempt"
    cmd="$(sandbox_wrap "$inner" "$prompt_host" "$cname")"

    log "$tid attempt $attempt/$max_attempts with $model"
    t0=$(date +%s)
    if timeout --kill-after=30 "$RELAY_TASK_TIMEOUT" bash -c "$cmd" >"$logf" 2>&1; then rc=0; else rc=$?; fi
    sandbox_kill "$cname"   # a stubborn agent survives `timeout`; stop it before touching /work
    elapsed=$(($(date +%s) - t0))
    queue mark "$tid" running --attempt --model "$model"

    # Circuit breaker: a model that dies in a second did not try, the setup is broken.
    if [[ $rc -ne 0 && $elapsed -lt $RELAY_MIN_RUNTIME ]]; then
      INFRA_FAILS=$((INFRA_FAILS + 1))
      log "$tid: $model exited $rc after ${elapsed}s (infra failure $INFRA_FAILS/$RELAY_MAX_INFRA_FAILS): $(tail -n 3 "$logf" | tr '\n' ' ')"
      restore "$base"
      if ((INFRA_FAILS >= RELAY_MAX_INFRA_FAILS)); then
        queue mark "$tid" pending --note "circuit breaker: setup failing, task not blamed"
        STOP_REASON="circuit breaker after $INFRA_FAILS instant failures; see $logf"
        exit 2
      fi
      ((attempt--)) || true  # an infra failure does not spend the task's attempts
      if ((${#models[@]} > 1)); then models=("${models[@]:1}" "${models[0]}"); fi
      continue
    fi
    INFRA_FAILS=0

    if [[ $rc -ne 0 ]]; then
      log "$tid: $model exited $rc after ${elapsed}s"
      restore "$base"; continue
    fi

    # The agent may have committed on its own: fold that into one relay commit.
    git -C "$ROOT" reset --soft -q "$base"
    git -C "$ROOT" add -A
    if git -C "$ROOT" diff --cached --quiet; then
      log "$tid: $model made no changes"
      restore "$base"; continue
    fi
    if touches_relay; then
      log "$tid: $model edited the relay folder; discarded"
      restore "$base"; continue
    fi

    # Verify runs in the sandbox too: the tests may be code the agent just wrote.
    vcmd="$(sandbox_wrap "$verify" "" "$cname-verify")"
    if timeout --kill-after=30 "$VERIFY_TIMEOUT" bash -c "$vcmd" >>"$logf" 2>&1; then vrc=0; else vrc=$?; fi
    sandbox_kill "$cname-verify"
    if [[ $vrc -ne 0 ]]; then
      log "$tid: verify failed ($vrc) after $model"
      restore "$base"; continue
    fi

    # Commit exactly what the agent changed (staged above). Whatever verify
    # left behind (__pycache__, coverage, build output) is thrown away.
    git -C "$ROOT" checkout -q -- .
    git -C "$ROOT" clean -fdq
    git -C "$ROOT" -c user.name="${RELAY_GIT_NAME:-freeshift}" -c user.email="${RELAY_GIT_EMAIL:-freeshift@localhost}" \
      commit -q -m "$tid: $title" -m "Model: $model
Attempt: $attempt
Verified with: $verify"
    queue mark "$tid" "done" --commit "$(git -C "$ROOT" rev-parse --short HEAD)" --note "ok in ${elapsed}s"
    log "$tid: done with $model"
    notify "freeshift: $tid done ($model)"
    DONE_THIS_RUN=$((DONE_THIS_RUN + 1))
    return 0
  done

  queue mark "$tid" blocked --note "failed $max_attempts attempts; logs in state/logs/$tid-*"
  log "$tid: blocked"
  notify "freeshift: $tid blocked after $max_attempts attempts"
}

log "watchdog started in $ROOT on $(git -C "$ROOT" rev-parse --abbrev-ref HEAD)"
notify "freeshift: watchdog started. $(queue summary | head -1)"

while true; do
  if (($(date +%s) - START_TS > RELAY_MAX_HOURS * 3600)); then
    STOP_REASON="time budget of ${RELAY_MAX_HOURS}h used"; break
  fi
  if ((RELAY_MAX_TASKS > 0 && DONE_THIS_RUN >= RELAY_MAX_TASKS)); then
    STOP_REASON="task budget of $RELAY_MAX_TASKS reached"; break
  fi
  if ! TID="$(queue next)"; then
    STOP_REASON="no runnable tasks left"; break
  fi
  run_task "$TID"   # called bare so errexit stays on inside it
  sleep "$RELAY_SLEEP"
done

if [[ "${RELAY_AUTO_PR:-0}" == "1" && $DONE_THIS_RUN -gt 0 ]]; then
  bash "$RELAY_DIR/publish.sh" || log "publish failed; branch left local"
fi
