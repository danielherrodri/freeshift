#!/usr/bin/env bash
# freeshift/relay/lib.sh — shared helpers. Sourced by the other scripts.
# shellcheck shell=bash

set -o errexit -o nounset -o pipefail

RELAY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${RELAY_STATE_DIR:-$RELAY_DIR/state}"
MARKER_FILE="$RELAY_DIR/.relay-clone"

# Optional per-project config. It holds no secrets: tokens stay in the host env.
if [[ -f "$RELAY_DIR/relay.env" ]]; then
  # shellcheck disable=SC1091
  source "$RELAY_DIR/relay.env"
fi

# ---------------------------------------------------------------------------
# Hardened git for every host-side git call (the agent's container never sees
# these). The agent writes inside the same .git the relay later runs git on
# (add, diff, checkout, commit...). Without this, a planted pre-commit hook,
# core.fsmonitor or filter command executes on the host with your user, and can
# reach state/status.json — the agent grading itself. Env config beats whatever
# the agent writes in the repo config; sanitize_git (below) removes the keys
# this list cannot express (filter.*, diff.*, merge.*, credential.*...).
# ---------------------------------------------------------------------------
export GIT_CONFIG_COUNT=6
export "GIT_CONFIG_KEY_0=core.hooksPath" "GIT_CONFIG_VALUE_0=/dev/null"
export GIT_CONFIG_KEY_1=core.fsmonitor GIT_CONFIG_VALUE_1=false
export "GIT_CONFIG_KEY_2=commit.gpgSign" "GIT_CONFIG_VALUE_2=false"
export GIT_CONFIG_KEY_3=tag.gpgSign GIT_CONFIG_VALUE_3=false
export GIT_CONFIG_KEY_4=core.pager GIT_CONFIG_VALUE_4=cat
export GIT_CONFIG_KEY_5=protocol.ext.allow GIT_CONFIG_VALUE_5=never

# ---------------------------------------------------------------------------
# Defaults.
#
# FIX 1: never write a default that contains braces inside ${VAR:-...}.
#   RELAY_RUNNER="${RELAY_RUNNER:-opencode run -m {model} {prompt}}"
# expands to "opencode run -m {model {prompt}}": the first "}" closes the
# expansion early. Keep the default in its own single-quoted variable.
# ---------------------------------------------------------------------------
_default_runner='opencode run -m {model} {prompt}'
RELAY_RUNNER="${RELAY_RUNNER:-$_default_runner}"

RELAY_QUEUE="${RELAY_QUEUE:-$RELAY_DIR/TASKS_QUEUE.json}"
RELAY_SPECS_DIR="${RELAY_SPECS_DIR:-$RELAY_DIR/specs}"
RELAY_MODELS="${RELAY_MODELS:-$RELAY_DIR/models.conf}"
RELAY_BRANCH_PREFIX="${RELAY_BRANCH_PREFIX:-relay/}"
RELAY_TASK_TIMEOUT="${RELAY_TASK_TIMEOUT:-1800}"      # seconds per model attempt
VERIFY_TIMEOUT="${VERIFY_TIMEOUT:-900}"                # seconds for verify_cmd
RELAY_MAX_ATTEMPTS="${RELAY_MAX_ATTEMPTS:-3}"          # models tried per task
RELAY_MIN_RUNTIME="${RELAY_MIN_RUNTIME:-5}"            # faster non-zero exits = infra failure
RELAY_MAX_INFRA_FAILS="${RELAY_MAX_INFRA_FAILS:-3}"    # legacy knob (see RELAY_MODEL_FAST_FAILS)
RELAY_MODEL_FAST_FAILS="${RELAY_MODEL_FAST_FAILS:-2}"  # consecutive fast failures before model cooldown
RELAY_MODEL_COOLDOWN="${RELAY_MODEL_COOLDOWN:-1800}"   # seconds a fast-failing model stays quarantined
RELAY_MAX_HOURS="${RELAY_MAX_HOURS:-10}"               # wall-clock budget for one run
RELAY_MAX_TASKS="${RELAY_MAX_TASKS:-0}"                # 0 = no limit
RELAY_SLEEP="${RELAY_SLEEP:-5}"                        # pause between tasks
RELAY_MIN_DISK_MB="${RELAY_MIN_DISK_MB:-1024}"         # min free MB in STATE_DIR (0 = disabled)
RELAY_ERR_FEEDBACK="${RELAY_ERR_FEEDBACK:-1}"          # 1 = append previous verify .err to next model's prompt
RELAY_ERR_FEEDBACK_LINES="${RELAY_ERR_FEEDBACK_LINES:-40}"  # max lines of .err included in prompt feedback
SANDBOX="${SANDBOX:-1}"                                # 1 = run the agent in Docker
SANDBOX_IMAGE="${SANDBOX_IMAGE:-freeshift-worker:latest}"
SANDBOX_DOCKERFILE="${SANDBOX_DOCKERFILE:-}"           # auto: <relay>/Dockerfile.worker or docker/Dockerfile.worker
SANDBOX_NETWORK="${SANDBOX_NETWORK:-bridge}"           # agents need the model API
SANDBOX_MOUNTS="${SANDBOX_MOUNTS:-}"                   # "host:ctr:ro host2:ctr2:ro"
SANDBOX_PASS_ENV="${SANDBOX_PASS_ENV:-}"               # env var NAMES allowed in
SANDBOX_CPUS="${SANDBOX_CPUS:-2}"
SANDBOX_MEMORY="${SANDBOX_MEMORY:-4g}"

# Out of quota (429, rate limit, quota exceeded...): not the model's fault.
# The next model gets the task without spending an attempt; when the whole
# pool is out, the relay waits RELAY_QUOTA_BACKOFF seconds and tries again from
# the last clean commit. After RELAY_QUOTA_MAX_WAITS waits the task stays
# pending (not blocked) and the run stops, so the next run picks it up.
# Defaults with braces or bars live in their own single-quoted variable (FIX 1).
_default_quota_re='\b429\b|too many requests|rate[ _-]?limit|quota|resource[ _-]?exhausted|usage limit|limit reached|insufficient[ _-]?(credits|balance)|out of credits|credit balance is too low'
RELAY_QUOTA_RE="${RELAY_QUOTA_RE:-$_default_quota_re}"
_default_missing_image_re='unable to find image|no such image'
RELAY_QUOTA_TAIL="${RELAY_QUOTA_TAIL:-40}"             # log lines searched for RELAY_QUOTA_RE
RELAY_QUOTA_BACKOFF="${RELAY_QUOTA_BACKOFF:-900}"      # seconds to wait when the whole pool is out
RELAY_QUOTA_MAX_WAITS="${RELAY_QUOTA_MAX_WAITS:-4}"    # waits per task before it is left pending
RELAY_WAIT_QUOTA="${RELAY_WAIT_QUOTA:-0}"              # 1 = keep waiting with capped exponential backoff
RELAY_QUOTA_MAX_BACKOFF="${RELAY_QUOTA_MAX_BACKOFF:-1800}"  # max backoff seconds when RELAY_WAIT_QUOTA=1

# Antigravity CLI (agy), optional. USE_AGY=1 puts the models of the "agy" lines
# of models.conf, as agy:MODEL, ahead of every pool. agy runs with its own
# runner; by default on the host, because the sandbox image has no agy.
USE_AGY="${USE_AGY:-0}"
_default_agy_runner='agy -p {prompt} --model {model} --dangerously-skip-permissions'
RELAY_AGY_RUNNER="${RELAY_AGY_RUNNER:-$_default_agy_runner}"
AGY_SANDBOX="${AGY_SANDBOX:-0}"                        # 1 = run agy in the sandbox (your image must have it)

# Parallel mode, optional and off by default. RELAY_PARALLEL=1 is the classic
# one-task-at-a-time relay. With N > 1 the watchdog runs up to N independent
# tasks at once, each in its own throwaway clone under state/workers/, and
# merges each verified commit into the relay branch one at a time.
RELAY_PARALLEL="${RELAY_PARALLEL:-1}"                  # max tasks running at once
RELAY_POOL_PARALLEL="${RELAY_POOL_PARALLEL:-}"         # per-pool caps: "code=2 docs=1"
RELAY_MERGE_RETRIES="${RELAY_MERGE_RETRIES:-1}"        # re-runs after a merge conflict

mkdir -p "$STATE_DIR/logs" "$STATE_DIR/prompts"
WATCHDOG_LOG="$STATE_DIR/watchdog.log"

log() {
  local line
  line="$(date -u +%Y-%m-%dT%H:%M:%SZ) $*"
  printf '%s\n' "$line" | tee -a "$WATCHDOG_LOG" >&2
}

die() { log "FATAL: $*"; exit 1; }

queue() { python3 "$RELAY_DIR/queue.py" "$@"; }

notify() { "$RELAY_DIR/notify.sh" "$@" || true; }

# The relay clone made by bootstrap.sh (the one holding this relay folder).
clone_root() { git -C "$RELAY_DIR" rev-parse --show-toplevel; }

# Where the agent works: the relay clone, or a worker's own clone in parallel mode.
repo_root() {
  if [[ -n "${RELAY_WORK_ROOT:-}" ]]; then printf '%s\n' "$RELAY_WORK_ROOT"; else clone_root; fi
}

# ---------------------------------------------------------------------------
# render_runner MODEL PROMPT PROMPT_FILE
#
# FIX 2: do NOT substitute with bash pattern replacement:
#   cmd="${RELAY_RUNNER//\{model\}/$model}"
# Behaviour differs across bash versions, and since bash 5.2 the option
# patsub_replacement is ON by default, so every "&" in the replacement turns
# into the matched text: the prompt "fix A & B" becomes "fix A {prompt} B".
# Python does a literal replace and shell-quotes each value.
# ---------------------------------------------------------------------------
render_runner() {
  RR_TEMPLATE="${RR_RUNNER:-$RELAY_RUNNER}" RR_MODEL="$1" RR_PROMPT="$2" RR_PROMPT_FILE="$3" \
    python3 -I -c '
import os, shlex, sys
t = os.environ["RR_TEMPLATE"]
if "{model}" not in t:
    sys.exit("RELAY_RUNNER has no {model} placeholder: %r" % t)
if "{prompt}" not in t and "{prompt_file}" not in t:
    sys.exit("RELAY_RUNNER needs {prompt} or {prompt_file}: %r" % t)
values = {
    "{model}": shlex.quote(os.environ["RR_MODEL"]),
    "{prompt}": shlex.quote(os.environ["RR_PROMPT"]),
    "{prompt_file}": shlex.quote(os.environ["RR_PROMPT_FILE"]),
}
for key, val in values.items():
    t = t.replace(key, val)
leftover = [p for p in ("{model", "{prompt") if p in t]
if leftover:
    sys.exit("unresolved placeholder in runner: %r" % t)
print(t)
'
}

# models_for POOL -> one model per line, in order.
# With USE_AGY=1 the "agy" lines come first, as agy:MODEL.
models_for() {
  local pool="$1"
  [[ -f "$RELAY_MODELS" ]] || die "missing $RELAY_MODELS (copy models.conf.example)"
  if [[ "$USE_AGY" == "1" ]]; then
    local agy
    agy="$(awk '!/^[[:space:]]*#/ && NF>=2 && $1=="agy" {print "agy:" $2}' "$RELAY_MODELS")"
    [[ -n "$agy" ]] || die "USE_AGY=1 but $RELAY_MODELS has no 'agy MODEL' line"
    printf '%s\n' "$agy"
  fi
  awk -v p="$pool" '!/^[[:space:]]*#/ && NF>=2 && $1==p {print $2}' "$RELAY_MODELS"
}

is_agy() { [[ "$1" == agy:* ]]; }

# render_attempt MODEL PROMPT PROMPT_FILE -> the agent command for one attempt.
# agy:MODEL uses RELAY_AGY_RUNNER with MODEL; anything else uses RELAY_RUNNER.
render_attempt() {
  if is_agy "$1"; then
    RR_RUNNER="$RELAY_AGY_RUNNER" render_runner "${1#agy:}" "$2" "$3"
  else
    render_runner "$1" "$2" "$3"
  fi
}

# is_quota_error LOG RC -> 0 when the attempt stopped because the model is out
# of quota. A timeout (124, or 137 after the kill) is never a quota error: the
# model did run, so that attempt counts as a real failure.
is_quota_error() {
  local logf="$1" rc="$2"
  [[ "$rc" == 124 || "$rc" == 137 ]] && return 1
  [[ -f "$logf" ]] || return 1
  tail -n "$RELAY_QUOTA_TAIL" "$logf" | grep -Eiq -- "$RELAY_QUOTA_RE"
}

# --- Parallel mode helpers ---------------------------------------------------
is_parallel() { [[ "$RELAY_PARALLEL" != "1" ]]; }

# pool_cap POOL -> how many tasks of that pool may run at once.
pool_cap() {
  local item
  for item in $RELAY_POOL_PARALLEL; do
    if [[ "${item%%=*}" == "$1" ]]; then printf '%s\n' "${item#*=}"; return; fi
  done
  printf '%s\n' "$RELAY_PARALLEL"
}

# Out-of-quota marks shared by every worker of a run, one file per model that
# holds the epoch second until which the model is skipped. Serial mode keeps
# its marks in memory, as before, and never touches these files.
_quota_file() { printf '%s/quota/%s\n' "$STATE_DIR" "${1//[^A-Za-z0-9._-]/_}"; }

quota_mark() {
  is_parallel || return 0
  local ttl="${2:-$RELAY_QUOTA_BACKOFF}"
  mkdir -p "$STATE_DIR/quota"
  printf '%s\n' "$(($(date +%s) + ttl))" >"$(_quota_file "$1")"
}

quota_is_out() {
  is_parallel || return 1
  local f until
  f="$(_quota_file "$1")"
  [[ -f "$f" ]] || return 1
  until="$(cat "$f" 2>/dev/null || echo 0)"
  [[ "$until" =~ ^[0-9]+$ ]] && ((until > $(date +%s)))
}

# pool_has_quota POOL -> 0 when at least one healthy model is not marked out of quota.
pool_has_quota() {
  local m
  while read -r m; do
    [[ -n "$m" ]] || continue
    model_is_quarantined "$m" && continue
    quota_is_out "$m" || return 0
  done < <(models_for "$1")
  return 1
}

# --- Per-model fast-fail quarantine (shared across parallel workers) --------
# Persisted under $STATE_DIR/cooldown.json with fcntl.flock on .cooldown.lock.
# Cleared automatically on timestamp expiry, on model success/normal runtime,
# or via `queue.py reset`.

model_is_quarantined() {
  local f="$STATE_DIR/cooldown.json"
  [[ -f "$f" ]] || return 1
  CD_FILE="$f" CD_MODEL="$1" python3 -I -c '
import json, os, sys, time
try:
    data = json.loads(open(os.environ["CD_FILE"], encoding="utf-8").read())
except Exception:
    sys.exit(1)
entry = data.get(os.environ["CD_MODEL"], {})
sys.exit(0 if entry.get("until", 0) > time.time() else 1)
'
}

# model_record_fast_fail MODEL -> prints "quarantined LIMIT UNTIL" or "streak COUNT LIMIT"
model_record_fast_fail() {
  mkdir -p "$STATE_DIR"
  CD_STATE="$STATE_DIR" CD_MODEL="$1" \
  CD_LIMIT="$RELAY_MODEL_FAST_FAILS" CD_COOLDOWN="$RELAY_MODEL_COOLDOWN" \
    python3 -I -c '
import fcntl, json, os, time
from pathlib import Path

state = Path(os.environ["CD_STATE"])
model = os.environ["CD_MODEL"]
limit = max(1, int(os.environ["CD_LIMIT"]))
cooldown = max(1, int(os.environ["CD_COOLDOWN"]))
cfile = state / "cooldown.json"
lfile = state / ".cooldown.lock"

with open(lfile, "w", encoding="utf-8") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    try:
        data = json.loads(cfile.read_text(encoding="utf-8")) if cfile.is_file() else {}
    except Exception:
        data = {}
    now = int(time.time())
    # Prune expired quarantine entries that have no active streak.
    data = {
        k: v for k, v in data.items()
        if v.get("until", 0) > now or v.get("fast_fails", 0) > 0
    }
    entry = data.setdefault(model, {"fast_fails": 0, "until": 0})
    if entry.get("until", 0) <= now:
        entry["until"] = 0
    streak = int(entry.get("fast_fails", 0)) + 1
    if streak >= limit:
        until = now + cooldown
        entry["fast_fails"] = 0
        entry["until"] = until
        out = f"quarantined {limit} {until}"
    else:
        entry["fast_fails"] = streak
        out = f"streak {streak} {limit}"
    tmp = cfile.with_suffix(f".{os.getpid()}.tmp")
    tmp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8", newline="\n")
    tmp.replace(cfile)
    print(out)
'
}

model_clear_fast_fails() {
  local f="$STATE_DIR/cooldown.json"
  [[ -f "$f" ]] || return 0
  CD_STATE="$STATE_DIR" CD_MODEL="$1" python3 -I -c '
import fcntl, json, os, time
from pathlib import Path

state = Path(os.environ["CD_STATE"])
model = os.environ["CD_MODEL"]
cfile = state / "cooldown.json"
lfile = state / ".cooldown.lock"

with open(lfile, "w", encoding="utf-8") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    try:
        data = json.loads(cfile.read_text(encoding="utf-8")) if cfile.is_file() else {}
    except Exception:
        data = {}
    now = int(time.time())
    data.pop(model, None)
    data = {
        k: v for k, v in data.items()
        if v.get("until", 0) > now or v.get("fast_fails", 0) > 0
    }
    if data:
        tmp = cfile.with_suffix(f".{os.getpid()}.tmp")
        tmp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8", newline="\n")
        tmp.replace(cfile)
    elif cfile.is_file():
        cfile.unlink()
'
}

# pool_has_healthy_model POOL -> 0 when at least one model in POOL is not quarantined.
pool_has_healthy_model() {
  local m
  while read -r m; do
    [[ -n "$m" ]] || continue
    model_is_quarantined "$m" || return 0
  done < <(models_for "$1")
  return 1
}

# --- Disk space guard -------------------------------------------------------
available_disk_mb() {
  local dir="${1:-$STATE_DIR}"
  mkdir -p "$dir"
  df -Pm "$dir" 2>/dev/null | awk 'NR==2 {print $4}'
}

# check_disk_space -> 0 when free MB in STATE_DIR >= RELAY_MIN_DISK_MB (or guard disabled).
check_disk_space() {
  [[ "$RELAY_MIN_DISK_MB" =~ ^[0-9]+$ ]] || die "RELAY_MIN_DISK_MB must be a non-negative integer (got '$RELAY_MIN_DISK_MB')"
  ((RELAY_MIN_DISK_MB == 0)) && return 0
  local avail
  avail="$(available_disk_mb "$STATE_DIR")"
  [[ "$avail" =~ ^[0-9]+$ ]] || return 0
  if ((avail < RELAY_MIN_DISK_MB)); then
    log "low disk space in $STATE_DIR: ${avail}MB free < ${RELAY_MIN_DISK_MB}MB minimum"
    return 1
  fi
  return 0
}

# --- Bounded verify-error feedback for the next model attempt ---------------
append_err_feedback() {
  local errf="$1" promptf="$2"
  [[ "$RELAY_ERR_FEEDBACK" == "1" && -s "$errf" ]] || return 0
  local max_lines="${RELAY_ERR_FEEDBACK_LINES:-40}"
  [[ "$max_lines" =~ ^[1-9][0-9]*$ ]] || max_lines=40
  {
    printf '\n---\n'
    printf '## Previous verify failure (avoid repeating this error)\n'
    printf 'A previous model attempt failed verification. The git working tree has been reset to a clean commit; use the summary below only as context so you do not repeat the same mistake.\n\n'
    printf '```text\n'
    head -n "$max_lines" "$errf"
    printf '```\n'
  } >>"$promptf"
}

# Refuse to run anywhere except a clone made by bootstrap.sh on a relay/* branch.
guard_clone() {
  [[ -f "$MARKER_FILE" ]] || die "not a relay clone (run bootstrap.sh first; never run in your main checkout)"
  local branch
  branch="$(git -C "$(clone_root)" rev-parse --abbrev-ref HEAD)"
  [[ "$branch" == "$RELAY_BRANCH_PREFIX"* ]] || die "branch '$branch' is not ${RELAY_BRANCH_PREFIX}*"
  if [[ -n "$(git -C "$(clone_root)" status --porcelain)" ]]; then
    die "working tree is not clean; commit or stash before starting"
  fi
}

# sanitize_git ROOT -> drop the code-execution vectors an agent may have planted
# in ROOT's .git: hooks (all of them), and every config key that makes git run a
# command (filters, diff/merge drivers, credential helpers, includes...). Call
# it before host-side git passes over a tree the agent worked in. The env
# overrides above already block hooks/fsmonitor/signing; this covers the keys a
# plain override cannot express and cleans up for anything that reads the
# config without the hardened environment.
sanitize_git() {
  local root="$1" gitdir key
  gitdir="$(git -C "$root" rev-parse --absolute-git-dir 2>/dev/null)" || return 0
  # Reject a symlinked .git/config before reading or rewriting it.
  if [[ -L "$gitdir/config" ]]; then
    rm -f "$gitdir/config" 2>/dev/null || true
    git -C "$root" config --local core.repositoryformatversion 0 2>/dev/null || true
  fi
  # Hooks: the samples are useless to the relay and a planted hook is hostile.
  rm -rf "$gitdir/hooks" 2>/dev/null || true
  mkdir -p "$gitdir/hooks" 2>/dev/null || true
  # include/includeIf first is irrelevant here (one pass removes them all), but
  # they can pull every other key back in from a file the agent chose.
  local pattern='^(alias|filter|diff|merge|pager|interactive|gpg|credential|uploadpack|receivepack|protocol|include|includeIf)\.|^remote\..*\.(uploadpack|receivepack|proxy|proxyAuthMethod|vcs)$|^(core\.hooksPath|core\.fsmonitor|core\.fsmonitorHookVersion|core\.sshCommand|core\.gitProxy|core\.alternateRefsCommand|core\.pager|core\.editor|core\.askPass|core\.attributesFile|commit\.gpgSign|tag\.gpgSign|sequence\.editor|extensions\.worktreeConfig)$'
  while read -r key; do
    [[ -n "$key" ]] || continue
    git -C "$root" config --local --unset-all "$key" 2>/dev/null || true
  done < <(git -C "$root" config --local --list 2>/dev/null | sed -n 's/^\([^=]*\)=.*/\1/p' | grep -iE "$pattern" || true)
  # extensions.worktreeConfig makes git read config.worktree too; the relay
  # clones never need it.
  if [[ -f "$gitdir/config.worktree" || -L "$gitdir/config.worktree" ]]; then rm -f "$gitdir/config.worktree"; fi
  return 0
}

# Label shared by every container this clone (and its parallel workers) starts,
# so leftovers can be found.
sandbox_label() {
  printf 'freeshift.clone=%s' "$(printf '%s' "$(clone_root)" | cksum | cut -d' ' -f1)"
}

# Remove one named container. `timeout` only kills the docker CLI; an agent
# that ignores SIGTERM would keep running (and editing /work) without this.
sandbox_kill() {
  [[ "$SANDBOX" == "1" && -n "${1:-}" ]] || return 0
  timeout --kill-after=10 30 docker rm -f "$1" </dev/null >/dev/null 2>&1 || true
}

# Remove every container this clone left behind (crash, kill -9, reboot).
# Strictly scoped to containers labeled for this freeshift clone; never prunes
# images or touches unrelated host containers/networks.
sandbox_cleanup() {
  [[ "$SANDBOX" == "1" ]] || return 0
  local ids=()
  mapfile -t ids < <(timeout --kill-after=10 30 docker ps -aq --filter "label=$(sandbox_label)" </dev/null 2>/dev/null || true)
  ((${#ids[@]} == 0)) || timeout --kill-after=10 30 docker rm -f "${ids[@]}" </dev/null >/dev/null 2>&1 || true
}

# is_missing_image_error LOG RC -> 0 when `docker run` failed with exit 125
# because SANDBOX_IMAGE does not exist locally (e.g. pruned mid-shift).
is_missing_image_error() {
  local logf="$1" rc="$2"
  [[ "$rc" == "125" && -f "$logf" ]] || return 1
  grep -Eiq -- "$_default_missing_image_re" "$logf"
}

# Resolve the Dockerfile used to build SANDBOX_IMAGE:
# explicit SANDBOX_DOCKERFILE, then <relay>/Dockerfile.worker (installed layout),
# then <clone_root>/docker/Dockerfile.worker (source repo layout).
sandbox_dockerfile() {
  if [[ -n "$SANDBOX_DOCKERFILE" ]]; then
    printf '%s\n' "$SANDBOX_DOCKERFILE"
    return 0
  fi
  if [[ -f "$RELAY_DIR/Dockerfile.worker" ]]; then
    printf '%s\n' "$RELAY_DIR/Dockerfile.worker"
    return 0
  fi
  local root
  root="$(clone_root 2>/dev/null || true)"
  if [[ -n "$root" && -f "$root/docker/Dockerfile.worker" ]]; then
    printf '%s\n' "$root/docker/Dockerfile.worker"
    return 0
  fi
  return 1
}

# ensure_worker_image -> verify SANDBOX_IMAGE exists locally, building it from
# Dockerfile.worker if missing. Serialized with flock in the shared STATE_DIR
# so parallel workers never run concurrent `docker build`s.
ensure_worker_image() {
  [[ "$SANDBOX" == "1" ]] || return 0
  if docker image inspect "$SANDBOX_IMAGE" >/dev/null 2>&1; then
    return 0
  fi
  mkdir -p "$STATE_DIR/logs"
  local lockf="$STATE_DIR/docker-build.lock"
  local build_log="$STATE_DIR/logs/docker-build.log"
  (
    flock -x 8
    # Re-check inside the lock: another parallel worker may have just built it.
    if docker image inspect "$SANDBOX_IMAGE" >/dev/null 2>&1; then
      exit 0
    fi
    local df ctx
    if ! df="$(sandbox_dockerfile)" || [[ ! -f "$df" ]]; then
      log "sandbox image $SANDBOX_IMAGE is missing and Dockerfile.worker was not found"
      exit 1
    fi
    ctx="$(clone_root 2>/dev/null || dirname "$df")"
    log "sandbox image $SANDBOX_IMAGE missing; building from $df (log: $build_log)"
    if docker build -f "$df" -t "$SANDBOX_IMAGE" "$ctx" >>"$build_log" 2>&1; then
      log "sandbox image $SANDBOX_IMAGE built successfully"
      exit 0
    else
      log "docker build failed for $SANDBOX_IMAGE: $(tail -n 5 "$build_log" | tr '\n' ' ')"
      exit 1
    fi
  ) 8>"$lockf"
}

# write_verify_error TID MODEL EXIT_CODE VERIFY_CMD VERIFY_LOG OUT_ERR [FULL_LOG]
# Writes a root-cause failure summary for verify_cmd into OUT_ERR.
# Short logs (<= 90 lines) are written once without duplication.
# Large logs (> 90 lines) include up to 50 lines of error headers with context
# (1 line before, up to 3 lines after each match, merged in order, strictly
# before the tail) followed by the last 40 lines of the verify output.
write_verify_error() {
  WVE_TID="$1" WVE_MODEL="$2" WVE_RC="$3" WVE_CMD="$4" \
  WVE_VLOG="$5" WVE_OUT="$6" WVE_FULL_LOG="${7:-}" \
    python3 -I -c '
import os, re
from pathlib import Path

tid = os.environ["WVE_TID"]
model = os.environ["WVE_MODEL"]
rc = os.environ["WVE_RC"]
vcmd = os.environ["WVE_CMD"]
vlog = Path(os.environ["WVE_VLOG"])
out = Path(os.environ["WVE_OUT"])
full_log = os.environ.get("WVE_FULL_LOG", "")

text = vlog.read_text(encoding="utf-8", errors="replace") if vlog.is_file() else ""
lines = text.splitlines()
total = len(lines)

header = [
    f"Task: {tid}",
    f"Model: {model}",
    f"Exit code: {rc}",
    f"Verify cmd: {vcmd}",
]
if full_log:
    header.append(f"Full log: {full_log}")
header.append("")

body = []
if total <= 90:
    body.append(f"--- Verify output (full, {total} lines) ---")
    body.extend(lines)
else:
    tail_start = total - 40
    pat = re.compile(
        r"\b(FAIL|FAILED|ERROR)\b|Traceback|AssertionError|\w*Error:|\w*Exception:|^E\s+"
    )
    ranges = []
    for i in range(tail_start):
        if pat.search(lines[i]):
            s = max(0, i - 1)
            e = min(tail_start, i + 4)
            if ranges and s <= ranges[-1][1]:
                ranges[-1] = (ranges[-1][0], max(ranges[-1][1], e))
            else:
                ranges.append((s, e))

    err_lines = []
    truncated = False
    for s, e in ranges:
        for idx in range(s, e):
            if len(err_lines) >= 50:
                truncated = True
                break
            err_lines.append(lines[idx])
        if truncated:
            break

    if err_lines:
        body.append(f"--- First error lines ({len(err_lines)} lines, before tail) ---")
        body.extend(err_lines)
        if truncated:
            body.append("... (truncated to first 50 error context lines)")
        body.append("")

    body.append(f"--- Last 40 lines (lines {tail_start + 1}..{total}) ---")
    body.extend(lines[tail_start:])

out.parent.mkdir(parents=True, exist_ok=True)
tmp = out.with_suffix(out.suffix + f".{os.getpid()}.tmp")
tmp.write_text("\n".join(header + body) + "\n", encoding="utf-8", newline="\n")
tmp.replace(out)
'
}

# Build the docker (or host) command that runs one agent attempt or one verify.
#   sandbox_wrap COMMAND [PROMPT_FILE] [CONTAINER_NAME]
# Prints a bash command string. The relay state dir is hidden from the container.
sandbox_wrap() {
  local inner="$1" prompt_file="${2:-}" cname="${3:-}" root rel_state
  root="$(repo_root)"
  if [[ "$SANDBOX" != "1" ]]; then
    printf 'cd %q && %s' "$root" "$inner"
    return
  fi
  rel_state="${STATE_DIR#"$root"/}"
  local args=(docker run --rm --init
    --label "$(sandbox_label)"
    --network "$SANDBOX_NETWORK"
    --cpus "$SANDBOX_CPUS" --memory "$SANDBOX_MEMORY"
    --security-opt no-new-privileges
    --cap-drop ALL
    --user "$(id -u):$(id -g)"
    -e HOME=/home/agent
    -v "$root:/work" -w /work)
  if [[ -n "$cname" ]]; then args+=(--name "$cname"); fi
  if [[ -n "$prompt_file" ]]; then args+=(-v "$prompt_file:/relay/prompt.md:ro"); fi
  # Hide the queue state from the agent (it must not mark its own work done).
  if [[ "$rel_state" != "$STATE_DIR" ]]; then
    args+=(--tmpfs "/work/$rel_state")
  fi
  local m name
  local -a _mounts=() _envs=()
  if [[ -n "$SANDBOX_MOUNTS" ]]; then read -r -a _mounts <<<"$SANDBOX_MOUNTS"; fi
  if [[ -n "$SANDBOX_PASS_ENV" ]]; then read -r -a _envs <<<"$SANDBOX_PASS_ENV"; fi
  for m in "${_mounts[@]}"; do
    [[ -n "$m" ]] || continue
    if [[ "$m" == *docker.sock* ]]; then die "refusing to mount docker.sock into the sandbox"; fi
    args+=(-v "$m")
  done
  for name in "${_envs[@]}"; do
    [[ -n "$name" ]] || continue
    args+=(-e "$name")
  done
  args+=("$SANDBOX_IMAGE" bash -lc "$inner")
  printf '%q ' "${args[@]}"
}
