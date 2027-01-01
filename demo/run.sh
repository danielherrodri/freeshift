#!/usr/bin/env bash
# A short, offline demo of one freeshift night (about 10 seconds).
#   bash demo/run.sh
# It builds a throwaway project in a temp folder and runs the real watchdog
# with tests/fake-agent.sh as a stand-in agent: no model, no API key, no
# Docker, no network. The three "models" behave like real ones can:
#   fake/quota-once  answers 429 (out of quota) the first time
#   fake/wrong       writes code that fails your tests
#   fake/good        writes code that passes
# What you see: the 429 passes the task on without spending an attempt, the
# failing change is thrown away, and each passing task becomes one commit.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
P="$WORK/myapp"

mkdir -p "$P/ops"
git -C "$P" init -q -b main
cp -R "$SRC/relay" "$P/ops/relay"
rm -rf "$P/ops/relay/state"
printf 'def add(a, b):\n    raise NotImplementedError\n' > "$P/calc.py"
cat > "$P/test_calc.py" <<'PY'
import calc
assert calc.add(2, 3) == 5
if hasattr(calc, "sub"):
    assert calc.sub(5, 3) == 2
PY
cat > "$P/ops/relay/TASKS_QUEUE.json" <<'JSON'
{"defaults": {"verify_cmd": "python3 test_calc.py", "max_attempts": 3},
 "tasks": [
  {"id": "T01", "title": "Implement add", "prompt": "Make add() work."},
  {"id": "T02", "title": "Add sub", "prompt": "Add sub(a, b).", "depends_on": ["T01"],
   "verify_cmd": "python3 test_calc.py && grep -q 'def sub' calc.py"}
 ]}
JSON
printf 'code fake/quota-once\ncode fake/wrong\ncode fake/good\n' > "$P/ops/relay/models.conf"
cat > "$P/ops/relay/relay.env" <<ENV
RELAY_RUNNER='bash $SRC/tests/fake-agent.sh {model} {prompt_file}'
SANDBOX=0
RELAY_SLEEP=0
RELAY_MIN_RUNTIME=0
export FAKE_MARKS='$WORK/marks'
ENV
git -C "$P" add -A
git -C "$P" -c user.name=demo -c user.email=demo@example.com commit -qm init

echo "\$ cat ops/relay/TASKS_QUEUE.json   # the queue you write in the evening"
python3 -c 'import json,sys
for t in json.load(open(sys.argv[1]))["tasks"]:
    print("  " + t["id"] + "  " + t["title"])' "$P/ops/relay/TASKS_QUEUE.json"
echo
echo "\$ bash ops/relay/bootstrap.sh && bash ops/relay/watchdog.sh"
(cd "$P" && bash ops/relay/bootstrap.sh --dest "$WORK/myapp-relay" >/dev/null)
(cd "$WORK/myapp-relay" && GIT_AUTHOR_NAME=demo GIT_AUTHOR_EMAIL=demo@example.com \
  GIT_COMMITTER_NAME=demo GIT_COMMITTER_EMAIL=demo@example.com bash ops/relay/watchdog.sh 2>&1) \
  | sed -E 's/^[0-9T:-]+Z //; s#'"$WORK"'#~/projects#g'
echo
echo "\$ git log --oneline main..relay/v1   # what you review in the morning"
git -C "$WORK/myapp-relay" log --format='%h %s' main..relay/v1
