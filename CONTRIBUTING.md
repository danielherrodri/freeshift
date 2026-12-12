# Contributing

Thanks for helping. Issues and pull requests are welcome, in English or Spanish.
Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).

freeshift stays small on purpose: bash plus one Python file (`relay/queue.py`), no
server, no database and no new runtime dependencies. A change that makes it bigger
needs a good reason in the PR.

## Good first contributions

- A clearer error message, or a `doctor.sh` check for a mistake you made yourself.
- A runner example for another agent CLI in the README (with the exact `RELAY_RUNNER`).
- A missing test for behaviour that already exists.

For anything larger (a new option, a new file, a change to the queue format),
open an issue first so we agree on the shape before you write it.

## Set up

You need `bash` 4+, `git`, `python3`, `shellcheck` and, for the Docker checks, `docker`.
No agent or API key is needed: the tests use `tests/fake-agent.sh`.

```bash
git clone https://github.com/danielherrodri/freeshift
cd freeshift
```

## Run the checks

```bash
shellcheck -x -S warning install.sh relay/*.sh tests/*.sh
bash tests/test_install.sh
bash tests/test_runner.sh
python3 -m unittest discover -s tests
bash tests/e2e.sh
bash tests/e2e-parallel.sh
# Docker mode, if you touched the sandbox (needs the worker image):
docker build -f docker/Dockerfile.worker -t freeshift-worker:latest .
bash tests/e2e-docker.sh
```

CI runs all of these on every push and pull request.

## Pull requests

1. Fork, then make a branch from `main` (`fix/...`, `feat/...` or `docs/...`).
2. Write the test first and watch it fail. New behaviour needs a check in
   `tests/e2e.sh` (use `tests/fake-agent.sh`, no network) or in the unit tests.
3. Keep one change per PR. Update both `README.md` and `README.es.md` when you
   change what a user sees.
4. Use [Conventional Commits](https://www.conventionalcommits.org/) for the title:
   `fix:`, `feat:`, `docs:`, `test:`, `chore:`.
5. Fill in the PR template. A maintainer reviews and merges.

## Style

- Bash: new scripts start with `set -o errexit -o nounset -o pipefail` (or source
  `lib.sh`, which sets it). Quote every variable, use `[[ ]]`, and keep
  `shellcheck -S warning` clean.
- Python: standard library only, and it must run on the `python3` of a current Debian or Ubuntu.
- Messages say what went wrong and what to do next.
- Comments explain why, not what.

## Safety rules

These protect people who run freeshift unattended. PRs that break them are not merged.

- Never add code that reads tokens from files in the repo or passes them into the sandbox.
- Never push to the base branch, never use `--force`, never let the agent change the
  queue, the status file or the relay folder.
- Security problems go through [SECURITY.md](SECURITY.md), not a public issue.
