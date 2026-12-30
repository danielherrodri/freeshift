# Security Policy

freeshift runs AI agents that write and execute code. Treat its host as disposable:
a VPS with no production credentials, no SSH keys to other servers, and backups elsewhere.

## Supported versions

| Version | Security support |
| :---: | --- |
| `0.3.x` | Actively supported |
| `< 0.3.0` | End of life (upgrade to `0.3.x`) |

## Threat model and built-in controls

- **Separate clone & branch guard:** The overnight supervisor refuses to run outside a clone created by `bootstrap.sh` on a `relay/*` branch and never pushes the base branch or uses `--force`.
- **Host-side Git hardening (`sanitize_git`):** Host Git calls disable hooks, `fsmonitor`, GPG signing, and `protocol.ext`. After every agent or verify execution, `sanitize_git` removes `.git/hooks`, deletes symlinked `.git/config`, and strips `filter.*`, `diff.*`, `merge.*`, `credential.*`, `include*`, `remote.*.uploadpack`/`receivepack`/`proxy`, `core.gitProxy`, `core.alternateRefsCommand`, and related execution vectors.
- **Container isolation:** Docker runs with `--cap-drop ALL`, `--security-opt no-new-privileges`, `--init`, host `uid:gid`, and `state/` masked via `tmpfs`. `sandbox_wrap` refuses to mount `docker.sock`, and `doctor.sh` rejects `TELEGRAM` env vars or `docker.sock` mounts.
- **Offline mode (`--offline`):** Runs pinned `llama.cpp` and worker images by digest with `--network none`, `--read-only`, `--pull never`, AST-restricted edits, and an external verification oracle.

Docker is process isolation, not a hard boundary against a determined attacker with host-kernel exploits.

## Reporting a vulnerability

**Please do not open a public issue for security vulnerabilities** (for example: host-side Git command execution, container escape vectors, installer tampering, secret leaks, or sandbox bypasses).

Report privately through GitHub's **Private Vulnerability Reporting** form:

- **Report privately:** <https://github.com/danielherrodri/freeshift/security/advisories/new>

### What to include

1. Affected version (`freeshift --version` or commit SHA) and host OS / Python / Git / Docker versions.
2. Minimal reproducible proof of concept using **synthetic data only** (never real tokens or credentials).
3. Impact summary and optional remediation notes.

Target acknowledgment is within **48 hours**. Fixes and Security Advisories are coordinated before public disclosure.

## Verifying release integrity

Starting with `v0.3.0`, every release attaches `SHA256SUMS.txt` and GitHub Actions **SLSA Build Provenance** attestations (and PyPI distributions use OIDC Trusted Publishing with PEP 740 attestations):

```bash
# 1. Verify SHA-256 checksum
grep "  freeshift-v0.3.0-bundle.tar.gz$" SHA256SUMS.txt | sha256sum -c -

# 2. Verify SLSA Build Provenance with GitHub CLI
gh attestation verify freeshift-v0.3.0-bundle.tar.gz --owner danielherrodri

# 3. Install with pinned SHA-256 verification
curl -fsSL https://raw.githubusercontent.com/danielherrodri/freeshift/v0.3.0/install.sh \
  | bash -s -- --version v0.3.0 --sha256 <SHA256_FROM_SHA256SUMS>
```
