Changes on `main` since v0.1.0, not in a release yet. Rename this file to the
version when you tag it.

## 24/7 resilience guards

- **Worker Docker image auto-rebuild (`exit 125` / `exit 76`):** `ensure_worker_image`
  in `relay/lib.sh` (serialized with `flock` in `state/docker-build.lock`, logs in
  `state/logs/docker-build.log`) checks and builds `Dockerfile.worker` on startup and
  recovers mid-shift from Docker `exit 125` (`Unable to find image` / `No such image`)
  without spending an attempt or tripping the circuit breaker. Build failures exit
  cleanly with code `76`, leaving tasks `pending`. Optional `SANDBOX_DOCKERFILE`.
- **Clean `queue.py unblock <ID...|--all>` & `reset`:** `unblock` accepts multiple
  IDs, validates unknown IDs, clears `attempts`, `model_failures` (recorded via
  `mark --fail-model`), legacy failure keys, `last_model`, and `state/<ID>*.err`
  files while preserving `state/partial/`. `queue.py reset` also clears model
  cooldowns (`state/cooldown.json`).
- **Root-cause verify summaries (`state/<TID>.err`) & prompt feedback:** failing
  `verify_cmd` writes `state/<TID>.err` (full output once if `<= 90` lines; otherwise
  up to 50 error-header context lines before the tail plus the last 40 lines). With
  `RELAY_ERR_FEEDBACK=1` (default), up to `RELAY_ERR_FEEDBACK_LINES` (40) lines are
  appended to the next model's prompt without touching repo files.
- **Continuous quota wait (`RELAY_WAIT_QUOTA=1`):** waits with capped exponential
  backoff (`RELAY_QUOTA_BACKOFF` up to `RELAY_QUOTA_MAX_BACKOFF`, default 1800 s) in
  serial and parallel modes while respecting `RELAY_MAX_HOURS`. Default `0` keeps
  existing `exit 75` behavior.
- **Per-model fast-fail quarantine:** models exiting non-zero in `< RELAY_MIN_RUNTIME`
  for `RELAY_MODEL_FAST_FAILS` (2) consecutive runs enter cooldown for
  `RELAY_MODEL_COOLDOWN` (1800 s) in shared `state/cooldown.json`. Global circuit
  breaker (`exit 2`) triggers only when every model in the pool is quarantined.
- **Disk space guard (`exit 77`), anti-hang Docker, and `systemd` unit:** checks free
  space in `state/` against `RELAY_MIN_DISK_MB` (1024 MB; `0` disables) in `doctor.sh`
  and `watchdog.sh`; closes stdin and FD 9 (`</dev/null 9>&-`) on `timeout` calls,
  bounds `sandbox_kill`/`sandbox_cleanup` with `timeout`, sweeps clone containers
  between tasks, and adds `examples/freeshift.service` (`RestartPreventExitStatus=0 2 76 77`)
  plus `.gitattributes` enforcing LF line endings.

## Parallel mode, optional

- `RELAY_PARALLEL=N` (default 1, serial as before) runs up to N tasks whose
  dependencies are done at the same time, each in its own throwaway clone under
  `state/workers/`, and merges each verified commit into the relay branch one at a
  time: a fast-forward when nothing landed meanwhile, otherwise a cherry-pick and
  `verify_cmd` again on top. A conflict or a failing re-verify re-runs the task on
  the new commits; after `RELAY_MERGE_RETRIES` (1) re-runs it is blocked.
- `RELAY_POOL_PARALLEL="code=2 docs=1"` caps each pool; a model found out of quota
  by one worker is skipped by the others until `RELAY_QUOTA_BACKOFF` passes.
- `queue.py ready` lists every runnable task with its pool; `doctor.sh` checks the
  parallel settings; `tests/e2e-parallel.sh` covers it.

## Out of quota is not a failure

- A failed attempt whose log ends with a quota message (`429`, `rate limit`,
  `quota exceeded`, `RESOURCE_EXHAUSTED`...) no longer spends an attempt or counts
  toward the circuit breaker. The next model in the pool gets the task.
- What the agent had written is saved as a patch in `state/partial/`; every retry
  starts from the last clean commit.
- When the whole pool is out of quota, the relay waits `RELAY_QUOTA_BACKOFF`
  seconds (900 by default) and tries the same task again.
- After `RELAY_QUOTA_MAX_WAITS` waits (4 by default), or when the next wait would
  pass `RELAY_MAX_HOURS`, the task stays `pending`, not `blocked`, and the run
  stops with exit code 75 so the next run resumes it.
- CLIs that print the quota error and exit 0 without a change are caught too.
  A timeout still counts as a real failure.
- New settings: `RELAY_QUOTA_RE`, `RELAY_QUOTA_TAIL`, `RELAY_QUOTA_BACKOFF`,
  `RELAY_QUOTA_MAX_WAITS`.

## Antigravity CLI (agy), optional

- `USE_AGY=1` puts the `agy MODEL` lines of `models.conf` first in every pool,
  as `agy:MODEL`, run through `RELAY_AGY_RUNNER`
  (`agy -p {prompt} --model {model} --dangerously-skip-permissions`).
- agy runs on the host by default (`AGY_SANDBOX=0`), since the worker image has
  no agy; `AGY_SANDBOX=1` runs it in the sandbox if your image has it.
  `verify_cmd` stays in the sandbox either way.
- `doctor.sh` checks the agy lines, the template and the binary.
