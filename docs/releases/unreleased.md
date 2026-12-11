Changes on `main` since v0.1.0, not in a release yet. Rename this file to the
version when you tag it.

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
