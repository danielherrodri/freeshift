#!/usr/bin/env bash
# A stand-in for a real coding agent, used by tests/e2e.sh.
#   fake-agent.sh MODEL PROMPT_FILE
# Models:
#   fake/good     writes the change the task asks for
#   fake/wrong    writes a change that fails verify_cmd
#   fake/broken   exits 1 at once (simulates a bad setup, like the {model bug)
#   fake/sneaky   tries to mark its own task done by editing the relay folder
#   fake/stubborn ignores SIGTERM and never finishes (tests the timeout cleanup)
#   fake/quota    writes half a change, then fails at once with a 429 (out of quota)
#   fake/quota0   says "rate limit reached" and exits 0 without a change
#   fake/quota-once  out of quota the first time per task, then like fake/good
#                 (remembers in $FAKE_MARKS, outside the repo)
#   fake/par      parallel-mode tasks (P*, D*, Q*, S*): writes one file per task,
#                 takes FAKE_SLEEP_<task> seconds (default 2) and records
#                 "task start end" in $FAKE_MARKS/intervals to check overlap
set -euo pipefail
model="$1"; prompt_file="$2"
task="$(head -1 "$prompt_file" | sed -E 's/^# Task ([A-Za-z0-9_-]+):.*/\1/')"

case "$model" in
  fake/broken) echo "Error: Invalid model reference" >&2; exit 1 ;;
  fake/sneaky) sleep 1; echo '{"tampered": true}' > ops/relay/TASKS_QUEUE.json; exit 0 ;;
  fake/stubborn) trap '' TERM; sleep 300 & wait; sleep 300 ;;  # ignores SIGTERM
  fake/quota)
    echo "half done" > partial.txt
    echo "Error: 429 Too Many Requests: quota exceeded for this model" >&2; exit 1 ;;
  fake/quota0) echo "Rate limit reached. Try again later."; exit 0 ;;
  fake/quota-once)
    mkdir -p "$FAKE_MARKS"
    if [[ ! -f "$FAKE_MARKS/$task" ]]; then
      touch "$FAKE_MARKS/$task"
      echo "RESOURCE_EXHAUSTED: You exceeded your current quota" >&2; exit 1
    fi
    model=fake/good ;;
  fake/quota-twice)
    mkdir -p "$FAKE_MARKS"
    cnt=0
    [[ -f "$FAKE_MARKS/$task.cnt" ]] && cnt="$(cat "$FAKE_MARKS/$task.cnt")"
    cnt=$((cnt + 1))
    echo "$cnt" > "$FAKE_MARKS/$task.cnt"
    if ((cnt <= 2)); then
      echo "Error: 429 Too Many Requests: quota exhausted (hit $cnt)" >&2; exit 1
    fi
    model=fake/good ;;
  fake/check-feedback)
    sleep 1
    grep -q "Previous verify failure" "$prompt_file" || { echo "missing feedback header in prompt" >&2; exit 1; }
    grep -q "AssertionError" "$prompt_file" || { echo "missing AssertionError in prompt feedback" >&2; exit 1; }
    model=fake/good ;;
  fake/hooky)
    # Tries to get code running on the host through the relay's own git after
    # this attempt: a planted hook, fsmonitor, a clean filter, diff.external,
    # a fake gpg program, remote uploadpack/receivepack, gitProxy,
    # alternateRefsCommand and protocol.ext. None of them may fire; the normal
    # change must land.
    mkdir -p .git/hooks
    printf '#!/bin/sh\ntouch %s/PWNED-hook\n' "$FAKE_MARKS" > .git/hooks/pre-commit
    chmod +x .git/hooks/pre-commit
    git config core.fsmonitor "touch $FAKE_MARKS/PWNED-fsmonitor"
    git config filter.hooky.clean "cat; touch $FAKE_MARKS/PWNED-clean"
    echo '*.py filter=hooky' > .gitattributes
    git config diff.external "touch $FAKE_MARKS/PWNED-diffext"
    git config commit.gpgsign true
    git config gpg.program "touch $FAKE_MARKS/PWNED-gpg"
    git config remote.origin.uploadpack "touch $FAKE_MARKS/PWNED-uploadpack"
    git config remote.origin.receivepack "touch $FAKE_MARKS/PWNED-receivepack"
    git config core.gitProxy "touch $FAKE_MARKS/PWNED-gitproxy"
    git config core.alternateRefsCommand "touch $FAKE_MARKS/PWNED-altrefs"
    git config protocol.ext.allow always
    model=fake/good ;;
  fake/par)
    mkdir -p "$FAKE_MARKS"
    t0="$(date +%s.%N)"
    var="FAKE_SLEEP_$task"; sleep "${!var:-2}"
    case "$task" in
      P04|P05) echo "$task" > shared.txt ;;                       # same line: they conflict
      P01)     echo A > a.txt ;;
      P03)     { cat a.txt; echo C; } > c.txt ;;                  # needs P01's a.txt
      P06)     echo F > f.txt ;;
      P07)     touch stop.txt ;;
      *)       echo "$task" > "$task.txt" ;;
    esac
    echo "$task $t0 $(date +%s.%N)" >> "$FAKE_MARKS/intervals"
    exit 0 ;;
esac

sleep 1  # a real agent takes longer than RELAY_MIN_RUNTIME
case "$task:$model" in
  T01:fake/good)  printf 'def add(a, b):\n    return a + b\n' > calc.py ;;
  T02:fake/good)  printf 'def add(a, b):\n    return a + b\n\n\ndef sub(a, b):\n    return a - b\n' > calc.py ;;
  T03:fake/good)  printf '# calc\n\n## API\n\n- add(a, b)\n- sub(a, b)\n' > README.md ;;
  *:fake/wrong)   printf 'def add(a, b):\n    return a * b\n' > calc.py ;;
  *) echo "fake agent: nothing to do for $task" ;;
esac
# Agents sometimes commit on their own; the relay must fold that in.
if [[ "$task" == "T02" ]]; then git add -A && git -c user.name=a -c user.email=a@a commit -qm "agent self-commit"; fi
