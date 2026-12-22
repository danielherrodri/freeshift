# Offline data boundary

The protected runner assumes a trusted host, Docker daemon, supervisor, reviewed instructions, model files and private lab. The plan digest detects accidental changes. Anyone with host write access can replace the supervisor or forge a local report.

- `watchdog.sh --offline` bypasses legacy configuration. Private is the default. Public inputs also stay local. The automatic registry rejects remote providers, unresolved aliases, hosted fallback and unknown pricing.
- Files come from explicit blob names at the pinned commit. Symlinks, working-tree edits, ignored files and unlisted credentials are excluded. A named Python blob may itself contain sensitive text. Review it before use.
- Only a read-only prompt and GGUF are mounted for inference. A separate verifier sees selected files and test inputs. Both use Docker with networking disabled, read-only mounts, a temporary filesystem and resource limits. The Docker socket is never mounted. Instructions cannot select a service, command or mount.
- The local plan includes prompts and answers for independent checks. Snapshots and patches contain source code. Restrict access to the lab and retain it only as long as needed. Public review output uses approved fields. Captured worker stderr is not used as retry text, notifications or telemetry.
- A remote legacy agent can receive source and logs under the provider's own conditions. Do not use the legacy path for confidential inputs. Open weights alone give no privacy guarantee.
