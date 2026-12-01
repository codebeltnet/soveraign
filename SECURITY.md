# Security Policy

## Reporting a Vulnerability

Soveraign is currently developed in a private repository (`codebeltnet/soveraign`).

If you discover a security vulnerability, credential leak, or privilege-boundary defect:

1. **Do not** open a public issue or disclose exploit details publicly.
2. Report the finding directly to the repository maintainers via GitHub Security Advisories (Private Vulnerability Reporting) or through the internal Codebelt security channel.
3. Include reproduction steps, affected image digest or commit SHA, and potential impact.

Maintainers will acknowledge reports promptly and coordinate remediation and disclosure before any public release.

## Security Boundaries and Scope

Soveraign enforces security boundaries through operating system isolation, container configuration, least-privilege mounts, and service-level authorization — **never** through prompt instructions.

Key boundaries and residual risks are documented in detail in [docs/security.md](docs/security.md):

- **Non-root execution:** The container runs as dedicated non-root user `agent` (UID `1000`, GID `1000`) without `sudo` or elevated Linux capabilities by default.
- **Deny by default:** Supervisor home directories, personal credentials, SSH keys, and host services are not mounted or exposed by default.
- **Docker daemon access:** Privileged containers and mounting the host rootful `/var/run/docker.sock` are disabled by default. Native container builds require an explicitly configured, isolated rootless or remote Docker engine (`DOCKER_HOST`).
- **No embedded secrets:** Images and repository files must never contain credentials, API keys, OAuth tokens, SSH private keys, or personal agent identity data.
- **Residual risks:** Standard Linux containers share the host kernel and are not equivalent to dedicated VM isolation. Self-hosted execution does not guarantee local inference or data residency when external AI model providers are used.
