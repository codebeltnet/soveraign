# Security Policy

## Reporting a Vulnerability

Soveraign is developed in the public repository `codebeltnet/soveraign` and distributed through Docker Hub (`docker.io/codebeltnet/soveraign`). Published images carry GitHub-signed build provenance attestations, and embedded SBOM and SLSA provenance. See [docs/release.md](docs/release.md).

If you discover a security vulnerability, credential leak, or privilege-boundary defect:

1. **Do not** open a public issue or disclose exploit details publicly.
2. Report the finding directly to the repository maintainers via GitHub Security Advisories (Private Vulnerability Reporting) or through the internal Codebelt security channel.
3. Include reproduction steps, affected image digest or commit SHA, and potential impact.

Maintainers will acknowledge reports promptly and coordinate remediation and disclosure.

## Security Boundaries and Scope

Soveraign enforces security boundaries through operating system isolation, container configuration, instance-scoped mounts, host lifecycle controls, and service-level authorization — **never** through prompt instructions or custom command allowlists.

Key boundaries and residual risks are documented in detail in [docs/security.md](docs/security.md):

- **In-container administrative autonomy vs. host authority:** The container runs as dedicated non-root user `agent` (UID `1000`, GID `1000`) with passwordless `sudo` inside the container, while retaining `privileged: false` and Docker's normal capability restrictions and default confinement. Administrative autonomy inside the container does **not** grant administrative authority over the host.
- **Deny by default on host resources:** Operator home directories, personal credentials, SSH keys, host management credentials, and unrelated host files are not mounted or exposed by default.
- **Docker daemon access:** Privileged containers and mounting the host rootful `/var/run/docker.sock` are prohibited by default. Native container builds require an explicitly configured, isolated rootless or remote Docker engine (`DOCKER_HOST`).
- **No embedded secrets or pre-authenticated runtimes:** Images and repository files must never contain credentials, API keys, OAuth tokens, SSH private keys, or personal agent identity data.
- **Residual risks:** Standard Linux containers share the host Linux kernel and are not equivalent to dedicated VM isolation. Local snapshots and backups cannot undo actions already executed against external services. Self-hosted execution does not guarantee local inference or data residency when external AI providers are used.
