#!/usr/bin/env bash
# Checks install.sh without the network: FREESHIFT_SRC points it at this checkout.
# shellcheck shell=bash
set -o errexit -o nounset -o pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export FREESHIFT_SRC="$ROOT"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

new_project() {
  local dir="$WORK/$1"
  mkdir -p "$dir"
  git -C "$dir" init --quiet
  echo "$dir"
}

# 1. Fresh install from a subfolder lands in <repo root>/ops/relay.
P1="$(new_project p1)"
mkdir -p "$P1/src"
(cd "$P1/src" && bash "$ROOT/install.sh" >"$WORK/out1.txt")
for f in watchdog.sh lib.sh queue.py freeshift offline.py plan.py bootstrap.sh doctor.sh publish.sh notify.sh \
         models.conf relay.env TASKS_QUEUE.json specs/SPEC-01.md Dockerfile.worker; do
  [[ -e "$P1/ops/relay/$f" ]] || fail "missing ops/relay/$f"
done
[[ -x "$P1/ops/relay/freeshift" ]] || fail "freeshift is not executable"
[[ -x "$P1/ops/relay/watchdog.sh" ]] || fail "watchdog.sh is not executable"
[[ ! -e "$P1/src/ops" ]] || fail "installed under the subfolder, not the repo root"
grep -q "bootstrap.sh" "$WORK/out1.txt" || fail "next steps not printed"
# relay/.gitignore keeps relay.env and state/ out of the user's commits.
[[ -f "$P1/ops/relay/.gitignore" ]] || fail "missing ops/relay/.gitignore"
(cd "$P1" && git check-ignore -q ops/relay/relay.env) || fail "relay.env is not git-ignored"
(cd "$P1" && python3 ops/relay/queue.py validate >/dev/null) || fail "example queue does not validate"
pass "fresh install"

# 2. A second plain run refuses and changes nothing.
echo "RELAY_MAX_HOURS=2" >>"$P1/ops/relay/relay.env"
if (cd "$P1" && bash "$ROOT/install.sh" >/dev/null 2>&1); then
  fail "second install did not refuse"
fi
grep -q "RELAY_MAX_HOURS=2" "$P1/ops/relay/relay.env" || fail "second install touched relay.env"
pass "refuses to overwrite"

# 3. --update refreshes the code and keeps config, queue, specs and state.
echo "# my models" >>"$P1/ops/relay/models.conf"
echo "edited spec" >"$P1/ops/relay/specs/SPEC-01.md"
echo "stale" >"$P1/ops/relay/lib.sh"
echo "RUN apt-get install -y make" >>"$P1/ops/relay/Dockerfile.worker"
mkdir -p "$P1/ops/relay/state" && echo "{}" >"$P1/ops/relay/state/status.json"
(cd "$P1" && bash "$ROOT/install.sh" --update >/dev/null)
cmp -s "$P1/ops/relay/lib.sh" "$ROOT/relay/lib.sh" || fail "--update did not refresh lib.sh"
grep -q "RELAY_MAX_HOURS=2" "$P1/ops/relay/relay.env" || fail "--update lost relay.env"
grep -q "# my models" "$P1/ops/relay/models.conf" || fail "--update lost models.conf"
grep -q "edited spec" "$P1/ops/relay/specs/SPEC-01.md" || fail "--update lost a spec"
grep -q "install -y make" "$P1/ops/relay/Dockerfile.worker" || fail "--update lost Dockerfile.worker edits"
[[ -f "$P1/ops/relay/state/status.json" ]] || fail "--update lost state/"
pass "--update keeps your files"

# 4. --dir and --no-examples.
P2="$(new_project p2)"
(cd "$P2" && bash "$ROOT/install.sh" --dir tools/fs --no-examples >/dev/null)
[[ -f "$P2/tools/fs/watchdog.sh" ]] || fail "--dir ignored"
[[ ! -e "$P2/tools/fs/TASKS_QUEUE.json" ]] || fail "--no-examples copied the queue"
pass "--dir and --no-examples"

# 5. Outside a git repo it stops and writes nothing.
mkdir -p "$WORK/plain"
if (cd "$WORK/plain" && bash "$ROOT/install.sh" >/dev/null 2>&1); then
  fail "installed outside a git repo"
fi
[[ ! -e "$WORK/plain/ops" ]] || fail "wrote files outside a git repo"
pass "needs a git repo"

# 6. A --dir that leaves the repo is refused.
P3="$(new_project p3)"
if (cd "$P3" && bash "$ROOT/install.sh" --dir ../escape >/dev/null 2>&1); then
  fail "accepted a --dir outside the repo"
fi
[[ ! -e "$WORK/escape" ]] || fail "wrote outside the repo"
pass "--dir stays inside the repo"

# 7. Piped through bash, the way the README shows it.
P4="$(new_project p4)"
(cd "$P4" && bash <"$ROOT/install.sh" >/dev/null)
[[ -f "$P4/ops/relay/watchdog.sh" ]] || fail "piped install failed"
pass "curl | bash form"

# 8. Earlier releases predate the offline CLI.
P5="$(new_project p5)"
mkdir -p "$WORK/legacy/relay"
cp "$ROOT"/relay/{watchdog.sh,models.conf.example,relay.env.example} "$WORK/legacy/relay/"
cp -R "$ROOT/docker" "$WORK/legacy/"
(cd "$P5" && FREESHIFT_SRC="$WORK/legacy" bash "$ROOT/install.sh" --no-examples >/dev/null)
[[ -x "$P5/ops/relay/watchdog.sh" ]] || fail "legacy release failed"
pass "install without offline CLI"

# 9. --sha256 verifies a local release archive and rejects mismatches.
mkdir -p "$WORK/bundle-src/freeshift-test"
cp -R "$ROOT/relay" "$ROOT/docker" "$ROOT/examples" "$WORK/bundle-src/freeshift-test/"
tar -czf "$WORK/bundle.tar.gz" -C "$WORK/bundle-src" freeshift-test
GOOD_SHA="$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$WORK/bundle.tar.gz")"
BAD_SHA="$(printf '0%.0s' {1..64})"

P6="$(new_project p6)"
(cd "$P6" && FREESHIFT_SRC="$WORK/bundle.tar.gz" bash "$ROOT/install.sh" --sha256 "$GOOD_SHA" >/dev/null)
[[ -f "$P6/ops/relay/watchdog.sh" ]] || fail "--sha256 valid archive failed"
pass "--sha256 accepts matching archive"

P7="$(new_project p7)"
if (cd "$P7" && FREESHIFT_SRC="$WORK/bundle.tar.gz" bash "$ROOT/install.sh" --sha256 "$BAD_SHA" >/dev/null 2>&1); then
  fail "--sha256 accepted mismatched archive"
fi
[[ ! -e "$P7/ops/relay" ]] || fail "--sha256 wrote files on mismatch"
pass "--sha256 rejects mismatched archive"

# 10. Unsafe --version values are refused.
P8="$(new_project p8)"
if (cd "$P8" && bash "$ROOT/install.sh" --version "../bad" >/dev/null 2>&1); then
  fail "accepted unsafe --version"
fi
pass "rejects unsafe --version"

echo "all install checks passed"
