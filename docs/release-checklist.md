# Candidate checklist

1. Keep the prior supervisor and its lab intact. Start from a fresh full clone. Review the base SHA, patches, model records and generated tests.
2. Run `python3 -m unittest discover -s tests`, ShellCheck and the installer, runner, serial, parallel and Docker suites in [CI](../.github/workflows/ci.yml). Confirm Docker ran without skipping.
3. Repeat a simulated run in two fresh directories. Check update preservation, quota behavior, interrupted commits and resume. Repeat the [local exercise](self-improvement.md) on a disposable project.
4. Revert the exercise by selecting the unchanged previous supervisor and its matching lab. Do not transplant state between supervisors. Check the prior CLI and compare the source revision.
5. Report failures, human time, API and machine costs separately. Require human review before any promotion. This checklist grants no release, deployment or billing permission.
