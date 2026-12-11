# Contributing

Issues and pull requests are welcome. Keep freeshift small: bash plus one Python file,
no new runtime dependencies.

Before you open a PR:

```bash
shellcheck -x -S warning install.sh relay/*.sh tests/*.sh
bash tests/test_install.sh
bash tests/test_runner.sh
python3 -m unittest discover -s tests
bash tests/e2e.sh
# Docker mode, if you touched the sandbox (needs the worker image):
docker build -f docker/Dockerfile.worker -t freeshift-worker:latest .
bash tests/e2e-docker.sh
```

New behaviour needs a check in `tests/e2e.sh` (use `tests/fake-agent.sh`, no network).
CI runs all of these on every push and pull request.
Never add code that reads tokens from files in the repo or passes them into the sandbox.
