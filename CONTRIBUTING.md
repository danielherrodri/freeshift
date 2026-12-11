# Contributing

Issues and pull requests are welcome. Keep freeshift small: bash plus one Python file,
no new runtime dependencies.

Before you open a PR:

```bash
shellcheck -x -S warning relay/*.sh tests/*.sh
bash tests/test_runner.sh
python3 -m unittest discover -s tests
bash tests/e2e.sh
```

New behaviour needs a check in `tests/e2e.sh` (use `tests/fake-agent.sh`, no network).
Never add code that reads tokens from files in the repo or passes them into the sandbox.
