#!/usr/bin/env bash
# freeshift/relay/doctor.sh — check the setup before you leave it running all night.
# Exit 0 when everything a run needs is in place.
# shellcheck shell=bash
# Protected runs never source the legacy environment or load its network settings.
if [[ "${1:-}" == "--offline" ]]; then
  shift
  exec python3 -E -s "$(dirname "${BASH_SOURCE[0]}")/models.py" "$@"
fi
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
set +o errexit

fails=0
ok()   { printf '  ok    %s\n' "$*"; }
warn() { printf '  warn  %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; fails=$((fails + 1)); }

echo "freeshift doctor"
for bin in git python3 tmux timeout flock curl; do
  if command -v "$bin" >/dev/null; then ok "$bin"; else bad "$bin is not installed"; fi
done
echo "  bash  ${BASH_VERSION} (patsub_replacement: $(shopt -q patsub_replacement 2>/dev/null && echo on || echo off/absent))"

if [[ "$SANDBOX" == "1" ]]; then
  if ! command -v docker >/dev/null; then bad "docker is not installed (or set SANDBOX=0 at your own risk)"
  elif ! docker info >/dev/null 2>&1; then bad "cannot talk to the Docker daemon (is it running? is $(id -un) in the docker group?)"
  elif ! docker image inspect "$SANDBOX_IMAGE" >/dev/null 2>&1; then
    if df="$(sandbox_dockerfile)" && [[ -f "$df" ]]; then
      bad "image $SANDBOX_IMAGE not built yet (docker build -f $df -t $SANDBOX_IMAGE . ; watchdog.sh can also auto-build it)"
    else
      bad "image $SANDBOX_IMAGE not built and Dockerfile.worker not found (set SANDBOX_DOCKERFILE)"
    fi
  else
    ok "sandbox image $SANDBOX_IMAGE"
    if df="$(sandbox_dockerfile)" && [[ -f "$df" ]]; then
      ok "sandbox Dockerfile $df"
    else
      warn "Dockerfile.worker not found (mid-run auto-rebuild will not work if the image is pruned)"
    fi
    # Start a real sandbox the way the watchdog does: mounts, uid, git, agent CLI.
    agent_bin="$(render_runner "provider/some-model" "probe" "/relay/prompt.md" 2>/dev/null | awk '{print $1}')"
    printf -v quoted_bin '%q' "${agent_bin:-true}"
    smoke="git rev-parse --verify -q HEAD >/dev/null && command -v $quoted_bin >/dev/null"
    if out="$(bash -c "$(sandbox_wrap "$smoke")" 2>&1)"; then
      ok "sandbox starts, sees the repo and finds '${agent_bin}'"
    else
      bad "sandbox smoke test failed (repo mount, git or '${agent_bin}' missing in the image): ${out:0:200}"
    fi
  fi
else
  warn "SANDBOX=0: the agent runs on the host with your user's permissions"
fi

# The bug that cost a night: check the runner template resolves for real.
probe_prompt='Fix A & B; keep "quotes", $dollars and {braces}'
if rendered="$(render_runner "provider/some-model" "$probe_prompt" "/relay/prompt.md" 2>&1)"; then
  if [[ "$rendered" == *"{model"* || "$rendered" == *"{prompt"* ]]; then
    bad "runner still has a placeholder: $rendered"
  else
    ok "runner template: ${rendered:0:120}"
  fi
else
  bad "runner template: $rendered"
fi

if [[ "$USE_AGY" == "1" ]]; then
  agy_models="$(awk '!/^[[:space:]]*#/ && NF>=2 && $1=="agy" {print $2}' "$RELAY_MODELS" 2>/dev/null)"
  if [[ -z "$agy_models" ]]; then bad "USE_AGY=1 but $(basename "$RELAY_MODELS") has no 'agy MODEL' line"
  else ok "agy models first in every pool: $(echo "$agy_models" | tr '\n' ' ')"; fi
  if rendered="$(RR_RUNNER="$RELAY_AGY_RUNNER" render_runner "some-model" "$probe_prompt" "/relay/prompt.md" 2>&1)"; then
    ok "agy runner template: ${rendered:0:120}"
  else
    bad "agy runner template: $rendered"
  fi
  if [[ "$AGY_SANDBOX" == "1" ]]; then
    ok "agy runs in the sandbox (the image needs agy and its login mounted)"
  else
    if command -v agy >/dev/null; then ok "agy $(command -v agy)"; else bad "USE_AGY=1 but agy is not on PATH"; fi
    warn "agy runs on the host with your user's permissions (AGY_SANDBOX=0), like SANDBOX=0"
  fi
fi

if out="$(queue validate 2>&1)"; then ok "queue: ${out##*$'\n'}"; else bad "queue: $out"; fi

if [[ -f "$RELAY_MODELS" ]]; then
  for pool in $(queue pools); do
    n="$(models_for "$pool" | wc -l)"
    if ((n > 0)); then ok "pool '$pool': $n model(s)"; else bad "pool '$pool' has no models in $(basename "$RELAY_MODELS")"; fi
  done
else
  bad "missing $(basename "$RELAY_MODELS") (cp models.conf.example models.conf)"
fi

if [[ "$RELAY_PARALLEL" == "1" ]]; then
  ok "serial mode: one task at a time"
elif ! [[ "$RELAY_PARALLEL" =~ ^[1-9][0-9]*$ ]]; then
  bad "RELAY_PARALLEL must be a whole number >= 1 (got '$RELAY_PARALLEL')"
else
  ok "parallel mode: up to $RELAY_PARALLEL tasks at once"
  for bin in setsid pkill; do command -v "$bin" >/dev/null || bad "parallel mode needs $bin"; done
  for item in $RELAY_POOL_PARALLEL; do
    [[ "$item" =~ ^[A-Za-z0-9_.-]+=[1-9][0-9]*$ ]] || bad "RELAY_POOL_PARALLEL entry '$item' is not POOL=N"
  done
  if [[ -f "$RELAY_MODELS" ]]; then
    for pool in $(queue pools); do
      cap="$(pool_cap "$pool")"; n="$(models_for "$pool" | wc -l)"
      if ((cap > n)); then
        warn "pool '$pool' may run $cap tasks at once on $n model(s): they share that quota (set RELAY_POOL_PARALLEL=\"$pool=$n\" to match)"
      fi
    done
  fi
fi

if [[ -f "$MARKER_FILE" ]]; then ok "this is a relay clone"; else warn "not a relay clone yet (bootstrap.sh makes one)"; fi

if ! [[ "$RELAY_MIN_DISK_MB" =~ ^[0-9]+$ ]]; then
  bad "RELAY_MIN_DISK_MB must be a non-negative integer (got '$RELAY_MIN_DISK_MB')"
elif ((RELAY_MIN_DISK_MB == 0)); then
  warn "disk space guard off (RELAY_MIN_DISK_MB=0)"
else
  avail_mb="$(available_disk_mb "$STATE_DIR")"
  if [[ "$avail_mb" =~ ^[0-9]+$ ]]; then
    if ((avail_mb < RELAY_MIN_DISK_MB)); then
      bad "low disk space in $STATE_DIR: ${avail_mb}MB free < ${RELAY_MIN_DISK_MB}MB (RELAY_MIN_DISK_MB)"
    else
      ok "disk space: ${avail_mb}MB free (>= ${RELAY_MIN_DISK_MB}MB)"
    fi
  else
    warn "could not read free disk space for $STATE_DIR"
  fi
fi

if [[ -n "${RELAY_TELEGRAM_TOKEN:-}" && -n "${RELAY_TELEGRAM_CHAT:-}" ]]; then ok "telegram alerts on"; else warn "telegram alerts off (optional)"; fi
_pass_envs=()
_mounts=()
if [[ -n "$SANDBOX_PASS_ENV" ]]; then read -r -a _pass_envs <<<"$SANDBOX_PASS_ENV"; fi
if [[ -n "$SANDBOX_MOUNTS" ]]; then read -r -a _mounts <<<"$SANDBOX_MOUNTS"; fi
for name in "${_pass_envs[@]}"; do
  case "$name" in *TELEGRAM*) bad "$name must not be passed into the sandbox" ;; esac
done
for m in "${_mounts[@]}"; do
  case "$m" in *docker.sock*) bad "$m must not expose docker.sock to the sandbox" ;; esac
done

echo
if ((fails)); then echo "$fails problem(s) found"; exit 1; fi
echo "ready"
