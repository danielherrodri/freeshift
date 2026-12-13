# freeshift

[![ci](https://github.com/danielherrodri/freeshift/actions/workflows/ci.yml/badge.svg)](https://github.com/danielherrodri/freeshift/actions/workflows/ci.yml)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

**A night shift for coding agents.** Write a queue of small, specified tasks.
freeshift works through them overnight on a VPS, one commit per task, rotating
through a pool of (free) models, and only keeps a change when your own tests
pass. In the morning you review one branch and merge what you like.

[Español](README.es.md)

![How freeshift works: you write a queue in the evening; overnight an agent in a Docker sandbox codes each task and your tests decide; a pass becomes one commit on relay/v1, a fail is discarded and the next model tries; in the morning you review and merge.](docs/freeshift-flow.svg)

## Why another agent runner?

There are good tools for running agents unattended: Ralph-style loops,
[tsk](https://github.com/dtormoen/tsk), [Open SWE](https://github.com/langchain-ai/open-swe)
and others. freeshift is deliberately smaller and stricter:

- **Plain bash + one Python file.** No server, no database, no account. Read it in 15 minutes.
- **Model pools with fallback.** A task that one model can't finish goes to the next one.
  Built for the free models in OpenCode, but any CLI works (Claude Code, Codex, Aider).
- **Your tests decide.** A change is committed only if `verify_cmd` passes. Otherwise it is thrown away.
  The tests run in the sandbox too, because the agent may have written them.
- **Out of quota is not a failure.** A 429 or "quota exceeded" passes the task to the next
  model without spending an attempt. If the whole pool is out, the relay waits and tries
  again; if the quota does not come back, the task stays pending for the next run.
- **Circuit breaker.** If models start dying in one second (a broken setup, an expired login),
  the run stops instead of marking your whole queue as failed.
- **Agents can't grade themselves.** The queue is frozen at start, the status file is hidden
  from the container, and any change to the relay folder is discarded.
- **You merge. Always.** It works in a separate clone, on `relay/*` branches only,
  never pushes your base branch and never uses `--force`.

## Quickstart

Requirements on the VPS: `git`, `python3`, `tmux`, `docker`, `curl`, and an agent CLI
(OpenCode by default). Optional: `gh`, to open the draft PR for you.
freeshift lives inside your project, in `ops/relay/`; your project is `myapp` below.

```bash
# 1. Add it to your project (writes ops/relay/ only; read install.sh first if you like)
cd ~/projects/myapp
curl -fsSL https://raw.githubusercontent.com/danielherrodri/freeshift/main/install.sh | bash
#    Put real model ids in ops/relay/models.conf (OpenCode: run `opencode models`).
#    If your agent CLI needs a login, log in once on the host: SANDBOX_MOUNTS
#    in relay.env shares that login data with the sandbox.

# 2. Write your queue (the installer copied the examples; make them yours)
python3 ops/relay/queue.py validate

# 3. Build the sandbox image (add what your verify_cmd needs: it runs in there too)
docker build -f ops/relay/Dockerfile.worker -t freeshift-worker:latest .
#    (or start yours from the prebuilt one: FROM ghcr.io/danielherrodri/freeshift-worker:latest)

# 4. Commit, then make the isolated clone on relay/v1
git add ops/relay && git commit -m "Add freeshift"
bash ops/relay/bootstrap.sh --base main          # creates ../myapp-relay

# 5. Check, then start it in tmux and walk away
cd ../myapp-relay
bash ops/relay/doctor.sh
tmux new -s myapp-relay
bash ops/relay/watchdog.sh                         # Ctrl+B, then D to detach
```

Installer options: `| bash -s -- --version v0.1.0` pins a release, `--update` refreshes
the code later and keeps your config, queue and specs, `--dir` picks another folder.
Without curl: `git clone https://github.com/danielherrodri/freeshift` and run
`bash ../freeshift/install.sh` (or wherever you cloned it) from your project.

Watch the first 30 seconds. When the first task keeps running past the first
second, the agent is really working. You can close SSH.

## The queue

`TASKS_QUEUE.json` is reviewed and committed like code. It does not change during a run.

```json
{
  "defaults": { "pool": "code", "verify_cmd": "npm test --silent", "max_attempts": 3 },
  "tasks": [
    { "id": "T01", "title": "Add a health check endpoint", "spec": "SPEC-01" },
    { "id": "T02", "title": "Validate signup", "spec": "SPEC-02", "depends_on": ["T01"] },
    { "id": "T03", "title": "Create the prod database", "host": true }
  ]
}
```

| Field | Meaning |
|---|---|
| `id`, `title` | Required. The id is used in commits and logs. |
| `prompt` / `spec` | What to do. `spec` points to `specs/<SPEC>.md`. At least one is required; with both, the agent gets the prompt, then the spec. |
| `verify_cmd` | Shell command that must pass for the change to be kept. |
| `depends_on` | Task ids that must be `done` first. Cycles are rejected. |
| `pool` | Which model pool from `models.conf` to use. |
| `max_attempts` | Models tried before the task is `blocked`. |
| `host` | `true` = a human does it; the relay skips it and its dependents wait. |

Small tasks win. A good task fits in one spec of under 80 lines and one test command.

## Commands

```bash
python3 ops/relay/queue.py validate        # check the queue
python3 ops/relay/queue.py summary         # counts and blocked tasks
python3 ops/relay/queue.py ready           # tasks that could start now, with their pool
python3 ops/relay/queue.py prompt T01      # see exactly what the agent gets
python3 ops/relay/queue.py unblock T07 [T08...] # or: unblock --all (clears failure counters and state/*.err; keeps state/partial/)
tail -f ops/relay/state/watchdog.log            # follow the run
ls ops/relay/state/logs/                        # one log per task attempt (verify summaries in state/<task>.err)
bash ops/relay/publish.sh                  # push relay/* and open a draft PR
```

## Configuration

Everything is in `relay.env` (git-ignored, no secrets). The important ones:

| Variable | Default | |
|---|---|---|
| `RELAY_RUNNER` | `opencode run -m {model} {prompt}` | How to call your agent. `{model}`, `{prompt}`, `{prompt_file}` are shell-quoted for you. |
| `RELAY_TASK_TIMEOUT` / `VERIFY_TIMEOUT` | 1800 / 900 s | Per attempt. |
| `RELAY_MAX_HOURS` / `RELAY_MAX_TASKS` | 10 / 0 | Budget for one run. |
| `RELAY_MIN_RUNTIME` / `RELAY_MODEL_FAST_FAILS` / `RELAY_MODEL_COOLDOWN` | 5 s / 2 / 1800 s | Per-model quarantine after consecutive fast failures; global circuit breaker (`exit 2`) only when every model in the pool is quarantined. |
| `RELAY_QUOTA_BACKOFF` / `RELAY_QUOTA_MAX_WAITS` | 900 s / 4 | Wait when the whole pool is out of quota, and waits before `exit 75` (when `RELAY_WAIT_QUOTA=0`). |
| `RELAY_WAIT_QUOTA` / `RELAY_QUOTA_MAX_BACKOFF` | 0 / 1800 s | 1 = wait continuously with capped exponential backoff (still respecting `RELAY_MAX_HOURS`). |
| `RELAY_ERR_FEEDBACK` / `RELAY_ERR_FEEDBACK_LINES` | 1 / 40 | Append a bounded summary of `state/<task>.err` to the next model's prompt after a verify failure. |
| `RELAY_MIN_DISK_MB` | 1024 | Minimum free MB in `state/` before starting tasks (`0` disables; stops with `exit 77`). |
| `RELAY_QUOTA_RE` | 429, rate limit, quota... | Extended regex (case-insensitive) searched in the last `RELAY_QUOTA_TAIL` (40) lines of a failed attempt. |
| `USE_AGY` / `AGY_SANDBOX` | 0 / 0 | 1 = Antigravity's `agy` goes first in every pool (see below). |
| `RELAY_PARALLEL` / `RELAY_POOL_PARALLEL` | 1 / empty | Tasks at once, in total and per pool (`code=2 docs=1`). 1 = serial (see below). |
| `SANDBOX` | 1 | 0 runs the agent on the host. Not recommended. |
| `SANDBOX_MOUNTS` / `SANDBOX_PASS_ENV` | empty | Agent login data and the env var **names** the agent may see. |
| `RELAY_AUTO_PR` / `RELAY_PR_BASE` | 0 / main | Push and open a draft PR when the run ends. |

Runner examples:

```bash
RELAY_RUNNER='opencode run -m {model} {prompt}'
RELAY_RUNNER='claude -p {prompt} --model {model}'
RELAY_RUNNER='codex exec -m {model} {prompt}'
RELAY_RUNNER='aider --model {model} --message-file {prompt_file} --yes-always'
```

## Out of quota

Free models run out of quota, often in the middle of the night. When an attempt fails
and its log ends with a quota message (`429`, `rate limit`, `quota exceeded`,
`RESOURCE_EXHAUSTED`... see `RELAY_QUOTA_RE`), freeshift:

1. Does not count it as a failure: no attempt is spent and the circuit breaker is not touched.
2. Saves what the agent had written as a patch in `state/partial/`, puts the clone back
   on the last clean commit and gives the task to the next model in the pool.
3. When every model in the pool is out of quota, waits `RELAY_QUOTA_BACKOFF` seconds and
   tries the same task again from that clean commit.
4. After `RELAY_QUOTA_MAX_WAITS` waits (or when the next wait would go past
   `RELAY_MAX_HOURS`), leaves the task `pending`, not `blocked`, and stops the run with
   exit code 75. Start the watchdog again later and it picks the task up.

A timeout is not a quota error: that model did run, so the attempt counts.
Some CLIs print the quota error and exit 0 without a change; that counts as out of quota too.

## Antigravity CLI (agy), optional

Put your `agy` models in `models.conf` and turn it on in `relay.env`:

```bash
# models.conf
agy   gemini-4-neon-medium
# relay.env
USE_AGY=1
```

Every pool then starts with `agy:<model>`, and the rest of the pool takes over when agy
fails, refuses or is out of quota. agy runs through its own template:

```bash
RELAY_AGY_RUNNER='agy -p {prompt} --model {model} --dangerously-skip-permissions'
```

The sandbox image has no agy, so by default agy runs **on the host**, in the relay
clone, with your user's permissions (`AGY_SANDBOX=0`): the same trust as `SANDBOX=0`.
`verify_cmd` still runs in the sandbox. If you build an image with agy and mount its
login, set `AGY_SANDBOX=1`. `doctor.sh` checks the agy lines, the template and the binary.

## Parallel mode (optional)

By default freeshift runs one task at a time. To run independent tasks at the
same time, in `relay.env`:

```bash
RELAY_PARALLEL=3                    # at most 3 tasks at once
RELAY_POOL_PARALLEL="code=2 docs=1" # and at most this many per pool
```

- **Only ready tasks start.** A task starts once everything in its `depends_on` is
  done *and merged*, so it always sees the code it depends on.
- **One clone per task.** Each task runs in its own throwaway local clone under
  `state/workers/`, with its own container, the same attempts, model fallback and
  `verify_cmd` as in serial mode. Your relay clone is only touched by the merge.
- **One merge at a time.** The watchdog merges each verified commit into `relay/*`
  in the order they finish. If nothing landed meanwhile it is a fast-forward;
  otherwise it is cherry-picked and `verify_cmd` runs again on top of what landed,
  so two changes that only pass alone don't both reach the branch.
- **Conflicts re-run the task.** A merge conflict, or a `verify_cmd` that fails after
  the merge, sends the task back to pending, to run again on the new commits.
  After `RELAY_MERGE_RETRIES` re-runs (1 by default) it is blocked.
- **Quota is shared.** The models of a pool share one quota, so keep each pool's
  cap at or below its number of models (`doctor.sh` warns otherwise). A model
  that one worker finds out of quota is skipped by the others for
  `RELAY_QUOTA_BACKOFF` seconds; a pool whose models are all resting starts no
  new task until one is back.
- **Stopping.** The time and task budgets stop new tasks and let running ones
  finish. Ctrl+C stops every worker and its container; their tasks go back to
  pending. Out of quota and the circuit breaker stop the run as in serial mode
  (exit 75 and 2) once the running tasks are done.

Commits land in the order tasks finish, not in queue order. Tasks that edit the
same lines will conflict and run again, so parallel mode pays off for tasks that
touch different files. Each worker has its own circuit breaker.

## Alerts (optional)

```bash
export RELAY_TELEGRAM_TOKEN=...   # from @BotFather
export RELAY_TELEGRAM_CHAT=...
```

They live only in the host shell. They are never written to the repo and never
passed into the container (`doctor.sh` fails if you try).

## Safety model

| Risk | What freeshift does |
|---|---|
| Agent breaks your working copy | Works in a separate clone made by `bootstrap.sh`; refuses to run anywhere else. |
| Agent pushes or force-pushes | The relay pushes only `relay/*`, never `--force`, never the base branch. |
| Agent marks its own work done | Queue frozen at start; status hidden from the container; relay-folder edits discarded. |
| Agent reads your secrets | Docker with dropped capabilities, no host env except names you list. `verify_cmd` runs in the same sandbox. |
| A stuck agent keeps running | Every container is named and removed after its attempt; leftovers from a crash are removed at start. |
| Bad change slips in | Kept only if `verify_cmd` passes; one commit per task, easy to revert. |
| A broken setup burns the queue | Circuit breaker stops the run and blames no task. |
| Quota runs out at 3 a.m. | Next model, then a wait; in the end the task stays pending, never blocked. |
| Parallel tasks break each other | Merged one at a time; `verify_cmd` runs again after a cherry-pick; a conflict re-runs the task. |

Docker is isolation, not a security boundary against a determined attacker.
Run it on a VPS that holds nothing you can't lose, with a model you trust with your code.

## Limits

- No cap on how many files one task may change, and no token or cost budget:
  the only budgets are time (`RELAY_MAX_HOURS`, the timeouts) and task count.
- One queue and one relay clone. Several tasks at once only with `RELAY_PARALLEL`
  (off by default), and they share each pool's quota.
- Your `verify_cmd` is the only judge. A weak test lets a weak change in.

## Troubleshooting

**Every model fails in 1 second with `Invalid model reference: {model`.**
Your runner template got cut. See [docs/the-brace-bug.md](docs/the-brace-bug.md):
two bash behaviours that freeshift avoids, and that `doctor.sh` checks for.

**A task is `blocked`.** Read `state/<task>.err` (root-cause error summary with context and tail) and `state/logs/<task>-*.log`, fix the spec or the test, then run `queue.py unblock <task>` (or `unblock --all`) to reset failure counters and remove `.err` files (`state/partial/` patches are preserved), and start the watchdog again.

**The sandbox image was pruned or missing (`exit 125`).** `watchdog.sh` checks for `SANDBOX_IMAGE` at startup and on Docker `exit 125` mid-run, rebuilding it automatically from `Dockerfile.worker` under a shared `flock` (`state/docker-build.lock`) without spending an attempt or tripping the circuit breaker. If `docker build` fails, the run stops cleanly with exit code 76 and leaves the task `pending` (see `state/logs/docker-build.log`).

**The run stopped with "circuit breaker".** Something outside the tasks is broken:
the agent login expired, the image lacks the CLI, the model list changed.
Run `doctor.sh`, then start again. No task was marked as failed.

**The run stopped with "out of quota" (`exit 75`).** Every model in a pool kept answering with a quota error (with `RELAY_WAIT_QUOTA=0`). The task is still `pending`; start the watchdog again when the quota is back, add models to that pool, or set `RELAY_WAIT_QUOTA=1` to keep waiting with capped exponential backoff. What the agent had written is in `state/partial/`.

**Low disk space (`exit 77`).** Free space in `state/` dropped below `RELAY_MIN_DISK_MB` (default `1024` MB). The run stops cleanly leaving tasks `pending` so logs or Docker layers don't fill the VPS disk.

**Running 24/7 with `systemd`.** Copy [examples/freeshift.service](examples/freeshift.service) to `/etc/systemd/system/`, set `User` and `WorkingDirectory` to your relay clone, and enable it. It sets `RELAY_WAIT_QUOTA=1` and `RestartPreventExitStatus=0 2 76 77` so crashes restart automatically while terminal stops (`0` finished, `2` all models quarantined, `76` image build failed, `77` low disk) do not loop.

## Tests

```bash
bash tests/test_runner.sh                 # placeholder substitution
python3 -m unittest discover -s tests     # queue logic
bash tests/e2e.sh                         # full run with a fake agent, no Docker
bash tests/e2e-docker.sh                  # the same in Docker mode (build the worker image first)
bash tests/e2e-parallel.sh                # parallel mode with a fake agent, no Docker
```

## License

MIT. See [LICENSE](LICENSE).
