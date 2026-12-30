#!/usr/bin/env bash
# Unit test for the two placeholder bugs that freeshift exists to avoid.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export RELAY_STATE_DIR="$TMP/state"
unset RELAY_RUNNER
# shellcheck disable=SC1091
source "$HERE/../relay/lib.sh"

check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want: $3"; echo "  got:  $2"; exit 1; fi; }

check "default runner keeps its braces" "$RELAY_RUNNER" 'opencode run -m {model} {prompt}'

out="$(render_runner 'opencode/big-pickle' 'Fix A & B' /relay/prompt.md)"
check "ampersand survives (bash 5.2 patsub_replacement)" "$out" "opencode run -m opencode/big-pickle 'Fix A & B'"

out="$(render_runner 'm' "it's \$HOME and {braces}" /p)"
eval "set -- $out"
check "quotes, dollars and braces reach the agent untouched" "$5" "it's \$HOME and {braces}"

RELAY_RUNNER='aider --model {model} --message-file {prompt_file}'
out="$(render_runner 'x/y' 'unused' '/relay/prompt.md')"
check "prompt_file placeholder" "$out" "aider --model x/y --message-file /relay/prompt.md"

RELAY_RUNNER='opencode run {prompt}'
if render_runner m p f >/dev/null 2>&1; then echo "FAIL template without {model} accepted"; exit 1; fi
echo "ok   template without {model} is rejected"

# --- out of quota and agy -------------------------------------------------
LOGF="$TMP/attempt.log"
printf 'working...\nError: 429 Too Many Requests\n' > "$LOGF"
is_quota_error "$LOGF" 1 || { echo "FAIL 429 not seen as out of quota"; exit 1; }
echo "ok   429 is out of quota"
if is_quota_error "$LOGF" 124; then echo "FAIL a timeout was taken for out of quota"; exit 1; fi
echo "ok   a timeout is a real failure even when the log mentions a 429"
printf 'Traceback (most recent call last):\nSyntaxError: invalid syntax\n' > "$LOGF"
if is_quota_error "$LOGF" 1; then echo "FAIL a crash was taken for out of quota"; exit 1; fi
echo "ok   an ordinary crash is not out of quota"
for msg in "Rate limit reached" "RESOURCE_EXHAUSTED" "You exceeded your current quota" "usage limit"; do
  echo "$msg" > "$LOGF"
  is_quota_error "$LOGF" 1 || { echo "FAIL not seen as out of quota: $msg"; exit 1; }
done
echo "ok   common quota messages are recognised"

RELAY_MODELS="$TMP/models.conf"
printf 'code a/one\ncode a/two\n# agy commented\nagy neon\n' > "$RELAY_MODELS"
USE_AGY=0
check "agy lines ignored without USE_AGY" "$(models_for code | tr '\n' ' ')" "a/one a/two "
# shellcheck disable=SC2034  # read by models_for in lib.sh
USE_AGY=1
check "USE_AGY=1 puts agy first" "$(models_for code | tr '\n' ' ')" "agy:neon a/one a/two "
check "agy runner gets the bare model" "$(render_attempt agy:neon 'Fix A & B' /p)" \
  "agy -p 'Fix A & B' --model neon --dangerously-skip-permissions"
RELAY_RUNNER='opencode run -m {model} {prompt}'
check "other models keep RELAY_RUNNER" "$(render_attempt a/one hi /p)" "opencode run -m a/one hi"
printf 'code a/one\n' > "$RELAY_MODELS"
if (models_for code >/dev/null 2>&1); then echo "FAIL USE_AGY=1 without agy lines accepted"; exit 1; fi
echo "ok   USE_AGY=1 without an agy line is refused"

# --- missing Docker image detection & flocked ensure_worker_image ---------
echo "Unable to find image 'freeshift-worker:latest' locally" > "$LOGF"
is_missing_image_error "$LOGF" 125 || { echo "FAIL exit 125 missing image not detected"; exit 1; }
if is_missing_image_error "$LOGF" 1; then echo "FAIL exit 1 misclassified as missing image"; exit 1; fi
echo "Error response from daemon: No such image: freeshift-worker:latest" > "$LOGF"
is_missing_image_error "$LOGF" 125 || { echo "FAIL No such image not detected"; exit 1; }
echo "permission denied" > "$LOGF"
if is_missing_image_error "$LOGF" 125; then echo "FAIL unrelated 125 treated as missing image"; exit 1; fi
echo "ok   is_missing_image_error distinguishes exit 125 missing image"

mkdir -p "$TMP/mockbin" "$TMP/mockdocker"
printf 'FROM scratch\n' > "$TMP/Dockerfile.worker"
cat > "$TMP/mockbin/docker" <<'DOCKER'
#!/usr/bin/env bash
set -euo pipefail
state="${MOCK_DOCKER_DIR:?}"
case "${1:-}" in
  image)
    [[ "${2:-}" == "inspect" && -f "$state/built" ]] && exit 0
    exit 1 ;;
  build)
    if [[ "${MOCK_DOCKER_FAIL:-0}" == "1" ]]; then
      echo "ERROR: mock build failed" >&2
      exit 1
    fi
    sleep 1
    echo "build" >> "$state/builds.log"
    touch "$state/built"
    echo "Successfully built mock"
    exit 0 ;;
esac
exit 0
DOCKER
chmod +x "$TMP/mockbin/docker"

# Two concurrent callers with different RELAY_WORK_ROOTs share STATE_DIR/docker-build.lock
# and must trigger only one `docker build`.
export MOCK_DOCKER_DIR="$TMP/mockdocker"
(
  export PATH="$TMP/mockbin:$PATH" SANDBOX=1 SANDBOX_IMAGE="test-worker:latest" \
    SANDBOX_DOCKERFILE="$TMP/Dockerfile.worker" RELAY_STATE_DIR="$TMP/shared-state" \
    RELAY_WORK_ROOT="$TMP/worker-a"
  # shellcheck disable=SC1091
  source "$HERE/../relay/lib.sh"
  ensure_worker_image
) &
p1=$!
(
  export PATH="$TMP/mockbin:$PATH" SANDBOX=1 SANDBOX_IMAGE="test-worker:latest" \
    SANDBOX_DOCKERFILE="$TMP/Dockerfile.worker" RELAY_STATE_DIR="$TMP/shared-state" \
    RELAY_WORK_ROOT="$TMP/worker-b"
  # shellcheck disable=SC1091
  source "$HERE/../relay/lib.sh"
  ensure_worker_image
) &
p2=$!
wait "$p1" "$p2"
check "concurrent ensure_worker_image builds once" "$(wc -l < "$TMP/mockdocker/builds.log" | tr -d ' ')" "1"
[[ -f "$TMP/shared-state/docker-build.lock" ]] || { echo "FAIL docker-build.lock not in shared STATE_DIR"; exit 1; }
[[ -f "$TMP/shared-state/logs/docker-build.log" ]] || { echo "FAIL docker-build.log not in shared STATE_DIR"; exit 1; }
echo "ok   ensure_worker_image uses shared flock and logs"

rm -f "$TMP/mockdocker/built"
if (
  export PATH="$TMP/mockbin:$PATH" MOCK_DOCKER_FAIL=1 SANDBOX=1 \
    SANDBOX_IMAGE="test-worker:latest" SANDBOX_DOCKERFILE="$TMP/Dockerfile.worker" \
    RELAY_STATE_DIR="$TMP/shared-state"
  # shellcheck disable=SC1091
  source "$HERE/../relay/lib.sh"
  ensure_worker_image
) 2>/dev/null; then
  echo "FAIL ensure_worker_image succeeded on failed docker build"; exit 1
fi
echo "ok   ensure_worker_image returns non-zero on build failure"

# --- write_verify_error: short log (no dup) and large suite (context + tail)
SHORT_VLOG="$TMP/short.log"
SHORT_ERR="$TMP/short.err"
for i in $(seq 1 30); do echo "short line $i"; done > "$SHORT_VLOG"
write_verify_error T01 m/one 1 "pytest" "$SHORT_VLOG" "$SHORT_ERR" "logs/T01.log"
check "short verify log appears once without duplication" "$(grep -c '^short line 15$' "$SHORT_ERR")" "1"
grep -q "Verify output (full, 30 lines)" "$SHORT_ERR" || { echo "FAIL short log header missing"; exit 1; }
echo "ok   write_verify_error avoids duplication on short logs"

LARGE_VLOG="$TMP/large.log"
LARGE_ERR="$TMP/large.err"
{
  for i in $(seq 1 10); do echo "setup line $i"; done
  echo "PRE_CONTEXT_BEFORE_TRACEBACK"
  echo "Traceback (most recent call last):"
  echo '  File "app.py", line 42, in compute'
  echo "    return 1 / 0"
  echo "ZeroDivisionError: division by zero"
  for i in $(seq 16 30); do echo "mid ok test $i"; done
  echo "SQL_CONTEXT_BEFORE"
  echo "ERROR: syntax error at or near \"FROM\""
  echo "LINE 1: SELECT * FROMM users;"
  for i in $(seq 34 50); do echo "mid ok test $i"; done
  echo "FAILED tests/test_math.py::test_add"
  echo "E       assert 4 == 5"
  echo "E        +  where 4 = add(2, 2)"
  for i in $(seq 54 150); do echo "TAIL_OR_MID_LINE_$i"; done
} > "$LARGE_VLOG"
write_verify_error T02 m/two 1 "pytest" "$LARGE_VLOG" "$LARGE_ERR" "logs/T02.log"
for needle in \
  "PRE_CONTEXT_BEFORE_TRACEBACK" \
  'File "app.py", line 42, in compute' \
  "ZeroDivisionError: division by zero" \
  "SQL_CONTEXT_BEFORE" \
  "LINE 1: SELECT * FROMM users;" \
  "FAILED tests/test_math.py::test_add" \
  "E       assert 4 == 5" \
  "TAIL_OR_MID_LINE_150"; do
  grep -Fq -- "$needle" "$LARGE_ERR" || { echo "FAIL missing in large .err: $needle"; cat "$LARGE_ERR"; exit 1; }
done
check "tail line not duplicated in large .err" "$(grep -c '^TAIL_OR_MID_LINE_150$' "$LARGE_ERR")" "1"
echo "ok   write_verify_error keeps root-cause context and tail on large logs"

HUGE_VLOG="$TMP/huge.log"
HUGE_ERR="$TMP/huge.err"
{
  for i in $(seq 1 100); do echo "FAIL: test_case_$i"; done
  for i in $(seq 101 200); do echo "noise_line_$i"; done
} > "$HUGE_VLOG"
write_verify_error T03 m/three 1 "npm test" "$HUGE_VLOG" "$HUGE_ERR" "logs/T03.log"
grep -q "truncated to first 50 error context lines" "$HUGE_ERR" || { echo "FAIL huge .err was not capped at 50"; exit 1; }
err_count="$(grep -c '^FAIL: test_case_' "$HUGE_ERR")"
[[ "$err_count" -le 50 ]] || { echo "FAIL expected <= 50 error lines, got $err_count"; exit 1; }
grep -Fq "noise_line_200" "$HUGE_ERR" || { echo "FAIL huge .err missing tail"; exit 1; }
echo "ok   write_verify_error caps error context at 50 lines plus last 40 tail lines"

# --- per-model fast-fail quarantine, err feedback and disk space guard ----
export RELAY_MODEL_FAST_FAILS=2
export RELAY_MODEL_COOLDOWN=60
rm -f "$STATE_DIR/cooldown.json"
check "fast-fail 1 records streak" "$(model_record_fast_fail m/flaky)" "streak 1 2"
if model_is_quarantined m/flaky; then echo "FAIL quarantined after 1 fast-fail"; exit 1; fi
out_q="$(model_record_fast_fail m/flaky)"
[[ "$out_q" == "quarantined 2 "* ]] || { echo "FAIL expected quarantine on 2nd fast-fail, got: $out_q"; exit 1; }
model_is_quarantined m/flaky || { echo "FAIL m/flaky not quarantined"; exit 1; }
model_clear_fast_fails m/flaky
if model_is_quarantined m/flaky; then echo "FAIL m/flaky still quarantined after clear"; exit 1; fi
echo "ok   per-model fast-fail quarantine and clear work"

PROMPT_F="$TMP/prompt_fb.md"
ERR_F="$TMP/fb.err"
printf '# Task T01: test\n' > "$PROMPT_F"
for i in $(seq 1 60); do echo "err_line_$i"; done > "$ERR_F"
export RELAY_ERR_FEEDBACK=1
export RELAY_ERR_FEEDBACK_LINES=10
append_err_feedback "$ERR_F" "$PROMPT_F"
grep -q "Previous verify failure" "$PROMPT_F" || { echo "FAIL feedback header missing"; exit 1; }
grep -Fq "err_line_10" "$PROMPT_F" || { echo "FAIL feedback missing line 10"; exit 1; }
if grep -Fq "err_line_11" "$PROMPT_F"; then echo "FAIL feedback exceeded RELAY_ERR_FEEDBACK_LINES"; exit 1; fi
echo "ok   append_err_feedback injects bounded error summary"

export RELAY_MIN_DISK_MB=0
check_disk_space || { echo "FAIL RELAY_MIN_DISK_MB=0 should disable guard"; exit 1; }
export RELAY_MIN_DISK_MB=999999999
if check_disk_space 2>/dev/null; then echo "FAIL check_disk_space did not fail on impossible threshold"; exit 1; fi
export RELAY_MIN_DISK_MB=1
check_disk_space || { echo "FAIL check_disk_space failed on 1MB threshold"; exit 1; }
echo "ok   check_disk_space enforces RELAY_MIN_DISK_MB"

# --- sandbox_wrap refuses docker.sock mounts -------------------------------
if (
  export SANDBOX=1
  export SANDBOX_MOUNTS="/var/run/docker.sock:/var/run/docker.sock"
  sandbox_wrap "true" >/dev/null 2>&1
); then
  echo "FAIL sandbox_wrap allowed docker.sock mount"; exit 1
fi
echo "ok   sandbox_wrap refuses docker.sock mount"
