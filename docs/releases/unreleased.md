Changes on `main` since v0.2.0, not in a release yet. Rename this file to the
version when you tag it.

## Security

- **The agent can no longer run code on the host through `.git`.** The agent works
  inside the same `.git` the relay later runs `git add`/`diff`/`commit` on, so a
  planted hook, `core.fsmonitor`, `filter.*.clean`, `diff.external` or `gpg.program`
  executed with the host user — and could reach `state/status.json` and mark its own
  task done. Host-side git now runs with hooks/fsmonitor/signing off (env config),
  and `sanitize_git` wipes planted hooks and the config keys that run commands
  (filters, diff/merge drivers, credential helpers, includes) after every agent
  attempt and every verify. Covered by a new e2e scenario (`fake/hooky`).

## Fixed

- **Stopping the watchdog during parallel worker startup no longer loses a task.**
  `start_worker` marked the task `running` before the worker was registered, so a
  Ctrl+C in that window (seconds on a slow box) left the task `running` forever.
  The worker is registered first now, and `on_exit` sweeps anything still `running`
  back to `pending` (`queue recover`).
- `touches_relay` matched the relay folder path as a regex; a path with `.`, `*`…
  could false-positive and discard good work. It matches the literal prefix now.
- A sabotaged `.gitattributes` (required filter with its command removed) can no
  longer kill the run through a failed `git add`; the attempt is treated as "no
  changes" and discarded instead.
