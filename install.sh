#!/usr/bin/env bash
# freeshift installer: adds freeshift to the git project you run it in.
#
#   cd ~/projects/myapp
#   curl -fsSL https://raw.githubusercontent.com/danielherrodri/freeshift/v0.3.0/install.sh | bash -s -- --version v0.3.0
#
# Options (after `bash -s --` when piped):
#   --version vX.Y.Z   install that release instead of main
#   --sha256 HEX       require the downloaded archive to match this SHA-256
#   --dir PATH         where to put it, relative to the repo root (default ops/relay)
#   --update           refresh the code in an existing install; your models.conf,
#                      relay.env, queue, specs and state are never touched
#   --no-examples      skip the example queue and specs
#
# It only writes inside the current git repo. No sudo, nothing global, no commit.
# shellcheck shell=bash
set -o errexit -o nounset -o pipefail

_FREESHIFT_TMP=""
_cleanup_tmp() {
  [[ -z "${_FREESHIFT_TMP:-}" ]] || rm -rf "$_FREESHIFT_TMP"
}

sha256_file() {
  local path="$1"
  if command -v sha256sum >/dev/null; then
    sha256sum "$path" | awk '{print tolower($1)}'
  elif command -v shasum >/dev/null; then
    shasum -a 256 "$path" | awk '{print tolower($1)}'
  elif command -v python3 >/dev/null; then
    python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$path"
  else
    echo "freeshift: sha256sum, shasum, or python3 is required for --sha256" >&2
    return 1
  fi
}

# Everything runs from main(), so a download cut short runs nothing.
main() {
  local repo="danielherrodri/freeshift"
  local version="main" dir="ops/relay" expected_sha="" update=0 examples=1

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --version) version="${2:?--version needs a value}"; shift 2 ;;
      --sha256) expected_sha="${2:?--sha256 needs a value}"; shift 2 ;;
      --dir) dir="${2:?--dir needs a value}"; shift 2 ;;
      --update) update=1; shift ;;
      --no-examples) examples=0; shift ;;
      -h|--help) sed -n '2,15p' "${BASH_SOURCE[0]:-/dev/null}" 2>/dev/null || true; return 0 ;;
      *) echo "freeshift: unknown option $1" >&2; return 1 ;;
    esac
  done

  if ! [[ "$version" =~ ^[A-Za-z0-9._-]+$ ]] || [[ "$version" == "." || "$version" == ".." ]]; then
    echo "freeshift: invalid --version '$version'" >&2
    return 1
  fi
  if [[ -n "$expected_sha" ]]; then
    expected_sha="$(printf '%s' "$expected_sha" | tr '[:upper:]' '[:lower:]')"
    if ! [[ "$expected_sha" =~ ^[0-9a-f]{64}$ ]]; then
      echo "freeshift: --sha256 must be a 64-character hex digest" >&2
      return 1
    fi
  fi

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

  # Source: a local checkout (FREESHIFT_SRC, used by the tests) or the GitHub archive.
  local src archive="" actual_sha=""
  _FREESHIFT_TMP="$(mktemp -d)"
  trap _cleanup_tmp EXIT
  if [[ -n "${FREESHIFT_SRC:-}" ]]; then
    if [[ -n "$expected_sha" ]]; then
      if [[ -f "$FREESHIFT_SRC" ]]; then
        actual_sha="$(sha256_file "$FREESHIFT_SRC")"
        if [[ "$actual_sha" != "$expected_sha" ]]; then
          echo "freeshift: SHA-256 mismatch (expected $expected_sha, got $actual_sha)" >&2
          return 1
        fi
        tar -xzf "$FREESHIFT_SRC" -C "$_FREESHIFT_TMP"
        src="$(find "$_FREESHIFT_TMP" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
      else
        echo "freeshift: --sha256 requires a tarball archive when FREESHIFT_SRC is set" >&2
        return 1
      fi
    elif [[ -f "$FREESHIFT_SRC" ]]; then
      tar -xzf "$FREESHIFT_SRC" -C "$_FREESHIFT_TMP"
      src="$(find "$_FREESHIFT_TMP" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
    else
      src="$FREESHIFT_SRC"
    fi
  else
    command -v curl >/dev/null || { echo "freeshift: curl is required" >&2; return 1; }
    command -v tar >/dev/null || { echo "freeshift: tar is required" >&2; return 1; }
    archive="$_FREESHIFT_TMP/freeshift.tar.gz"
    echo "freeshift: downloading $repo@$version"
    if [[ "$version" == "main" ]]; then
      curl -fsSL "https://github.com/$repo/archive/refs/heads/main.tar.gz" -o "$archive"
    else
      local bundle_url="https://github.com/$repo/releases/download/$version/freeshift-$version-bundle.tar.gz"
      local tag_url="https://github.com/$repo/archive/refs/tags/$version.tar.gz"
      if ! curl -fsSL "$bundle_url" -o "$archive" 2>/dev/null; then
        if [[ -n "$expected_sha" ]]; then
          echo "freeshift: failed to download immutable release bundle $bundle_url" >&2
          return 1
        fi
        curl -fsSL "$tag_url" -o "$archive"
      fi
    fi
    if [[ -n "$expected_sha" ]]; then
      actual_sha="$(sha256_file "$archive")"
      if [[ "$actual_sha" != "$expected_sha" ]]; then
        echo "freeshift: SHA-256 mismatch (expected $expected_sha, got $actual_sha)" >&2
        return 1
      fi
    fi
    tar -xzf "$archive" -C "$_FREESHIFT_TMP"
    src="$(find "$_FREESHIFT_TMP" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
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
