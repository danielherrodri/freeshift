#!/usr/bin/env bash
# freeshift installer: adds freeshift to the git project you run it in.
#
#   cd ~/projects/myapp
#   curl -fsSL https://raw.githubusercontent.com/danielherrodri/freeshift/main/install.sh | bash
#
# Options (after `bash -s --` when piped):
#   --version vX.Y.Z   install that release instead of main
#   --dir PATH         where to put it, relative to the repo root (default ops/relay)
#   --update           refresh the code in an existing install; your models.conf,
#                      relay.env, queue, specs and state are never touched
#   --no-examples      skip the example queue and specs
#
# It only writes inside the current git repo. No sudo, nothing global, no commit.
# shellcheck shell=bash
set -o errexit -o nounset -o pipefail

# Everything runs from main(), so a download cut short runs nothing.
main() {
  local repo="danielherrodri/freeshift"
  local version="main" dir="ops/relay" update=0 examples=1

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --version) version="${2:?--version needs a value}"; shift 2 ;;
      --dir) dir="${2:?--dir needs a value}"; shift 2 ;;
      --update) update=1; shift ;;
      --no-examples) examples=0; shift ;;
      -h|--help) sed -n '2,14p' "${BASH_SOURCE[0]:-/dev/null}" 2>/dev/null || true; return 0 ;;
      *) echo "freeshift: unknown option $1" >&2; return 1 ;;
    esac
  done

  command -v git >/dev/null || { echo "freeshift: git is required" >&2; return 1; }
  local root
  root="$(git rev-parse --show-toplevel 2>/dev/null)" ||
    { echo "freeshift: run this inside your project's git repo" >&2; return 1; }

  case "$dir" in
    /*|..|../*|*/..|*/../*) echo "freeshift: --dir must be a path inside the repo, like ops/relay" >&2; return 1 ;;
  esac
  local dest="$root/$dir"

  if [[ -e "$dest" && "$update" -eq 0 ]]; then
    echo "freeshift: $dir already exists. Use --update to refresh the code and keep your files." >&2
    return 1
  fi
  if [[ ! -e "$dest" && "$update" -eq 1 ]]; then
    echo "freeshift: nothing to update at $dir" >&2
    return 1
  fi

  # Source: a local checkout (FREESHIFT_SRC, used by the tests) or the GitHub tarball.
  local tmp src
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  if [[ -n "${FREESHIFT_SRC:-}" ]]; then
    src="$FREESHIFT_SRC"
  else
    command -v curl >/dev/null || { echo "freeshift: curl is required" >&2; return 1; }
    command -v tar >/dev/null || { echo "freeshift: tar is required" >&2; return 1; }
    local ref="refs/heads/main"
    [[ "$version" == main ]] || ref="refs/tags/$version"
    echo "freeshift: downloading $repo@$version"
    curl -fsSL "https://github.com/$repo/archive/$ref.tar.gz" | tar -xzf - -C "$tmp"
    src="$(find "$tmp" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  fi
  [[ -f "$src/relay/watchdog.sh" ]] || { echo "freeshift: download did not contain relay/" >&2; return 1; }

  mkdir -p "$dest"
  # The code: every file in relay/ except local config, refreshed on --update.
  local f name
  for f in "$src"/relay/* "$src"/relay/.gitignore; do
    [[ -f "$f" ]] || continue
    name="$(basename "$f")"
    case "$name" in models.conf|relay.env|.relay-clone) continue ;; esac
    cp "$f" "$dest/$name"
  done
  chmod +x "$dest"/*.sh
  if [[ -f "$src/relay/freeshift" ]]; then chmod +x "$dest/freeshift"; fi

  # Your files: created once, never overwritten.
  [[ -f "$dest/models.conf" ]] || cp "$src/relay/models.conf.example" "$dest/models.conf"
  [[ -f "$dest/relay.env" ]] || cp "$src/relay/relay.env.example" "$dest/relay.env"
  # The sandbox image recipe is yours too: add what your verify_cmd needs.
  [[ -f "$dest/Dockerfile.worker" ]] || cp "$src/docker/Dockerfile.worker" "$dest/Dockerfile.worker"
  if [[ "$examples" -eq 1 ]]; then
    [[ -f "$dest/TASKS_QUEUE.json" ]] || cp "$src/examples/TASKS_QUEUE.json" "$dest/TASKS_QUEUE.json"
    [[ -d "$dest/specs" ]] || cp -R "$src/examples/specs" "$dest/specs"
  fi

  if [[ "$update" -eq 1 ]]; then
    echo "freeshift: updated the code in $dir (your config, queue and specs are unchanged)"
    return 0
  fi

  if ! command -v python3 >/dev/null; then echo "freeshift: note: python3 is needed to run it" >&2; fi
  cat <<EOF
freeshift installed in $dir

Next:
  1. Put real model ids in $dir/models.conf   (OpenCode: opencode models)
  2. Write your queue: $dir/TASKS_QUEUE.json and $dir/specs/
     python3 $dir/queue.py validate
  3. Build the sandbox image (add what your verify_cmd needs to the Dockerfile):
     docker build -f $dir/Dockerfile.worker -t freeshift-worker:latest .
     git add $dir && git commit -m "Add freeshift"
  4. bash $dir/bootstrap.sh --base main
EOF
}

main "$@"
