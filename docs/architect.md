# Architect a reviewable task

Start with one behavior that can be tested independently. Record the following in the review before generating JSON.

| Field | Example |
| --- | --- |
| Goal | A skipped human review must keep downstream work pending. |
| Context | Read the queue implementation at an exact Git revision. |
| Limits | Local inference, no network, no credentials, no shell supplied by the model. |
| Edge cases | Missing state, skipped ancestor, failed sibling, empty queue. |
| Acceptance | A downstream job waits until the human review is done. A skipped ordinary job follows legacy rules. |
| Escalation | On repeated failure, retain the last passing patch and provide a new reviewed plan. |

Use the [three-task example](../examples/plan/three.json) for v1. Validate it with [the compiler](plan.md). Use [F19](../examples/f19.json) for v2. Pick a repository commit that contains the source files. Declare every existing file needed by the regression suite under `sources`. Give each part a unique name, one relative path and an operation. Use `add` for a new definition or `replace` for a single undecorated function. Include at least two JSON input cases per production function and a separate unittest class. Use explicit public examples in prompts. Keep independent cases out of prompts. End with a review depending on every preceding task.

The v2 worker handles Python functions and unittest classes under relay and tests. Integrating entry points, editing documentation and reviewing generated code remain architect tasks. Never paste code from an untrusted worker into the supervisor without review. No external planner API is required.
