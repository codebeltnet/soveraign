# Security Model and Threat Boundaries

## 1. Core Security Posture

Soveraign applies defense in depth based on real infrastructure and OS boundaries:

- **Prompt-based restrictions are not security boundaries.** Behavioral instructions and personality prompts guide collaboration; they never replace operating system permissions, container isolation, network policy, or service-level authorization.
- **Deny by default:** The container does not mount the supervisor's home directory, personal SSH keys, cloud credentials, Docker socket, or unrelated host files.
- **Non-root execution:** The container executes exclusively as `agent` (UID `1000`, GID `1000`), with `privileged: false`, `no-new-privileges:true`, and `cap_drop: [ALL]` in `docker/compose.yaml`.
- **No exposed services:** No SSH daemon, HTTP server, or agent port is published from the container by default.
- **No embedded secrets:** Images and Git history contain zero credentials, API keys, OAuth tokens, SSH private keys, or personal agent metadata.
- **Human authority:** Agents cannot self-elevate Linux privileges, expand GitHub/cloud grants, or trigger production promotions.

## 2. Container Development and Docker Daemon Access

Soveraign includes `docker`, `docker buildx`, and `docker compose` CLIs so agents can natively build and test container images when authorized.

### Why the Host Rootful Docker Socket Is Forbidden by Default

Mounting `/var/run/docker.sock` from a conventional rootful Docker daemon is **functionally equivalent to granting unrestricted root access on the execution host**. Any process that can talk to a rootful Docker daemon can mount `/` from the host into a privileged container and read or modify any file on the host.

Therefore:

- `docker/compose.yaml` **never** enables `privileged: true`.
- `docker/compose.yaml` **never** mounts `/var/run/docker.sock`.
- Docker daemon access is treated as an explicit, elevated privilege boundary rather than a default convenience.

### Recommended Patterns for Authorized Container Builds

When an agent genuinely requires container build/test capability:

1. **Dedicated Rootless Docker Engine (preferred):** Run an isolated rootless Docker daemon under a dedicated, unprivileged host account (or inside a dedicated VM) and connect the Soveraign container to it explicitly via `DOCKER_HOST` (see [examples/compose.docker-remote.yaml](../examples/compose.docker-remote.yaml)).
2. **Isolated Remote Docker Engine with Mutual TLS:** Provision a dedicated remote build host/VM running Docker over TLS with client certificate authentication (`DOCKER_HOST=tcp://...`, `DOCKER_TLS_VERIFY=1`, `DOCKER_CERT_PATH=...` mounted read-only).
3. **Scoped network and storage:** Isolate the build engine's network from internal management interfaces and host secrets.

## 3. Least-Privilege Resource Sharing

Apply least privilege across every resource shared with an agent:

- **Source control:** Grant repository access explicitly to the agent's dedicated machine user or GitHub App with branch protection and PR-only rules on `main`.
- **Credentials:** Scope API keys, PATs, and service principals to the minimum required repositories, namespaces, and expiration windows.
- **Filesystem mounts:** Mount only the directories explicitly intended for that instance; use `:ro` for shared declarative identity/personality files and reference materials.
- **Network access:** Restrict outbound and lateral host/LAN access at the host firewall or Docker network level so agents cannot reach unrelated internal services.

## 4. Residual Risks

Supervisors must explicitly account for the following residual risks:

1. **Container vs. Virtual Machine isolation:** Ordinary Linux containers share the host Linux kernel. While non-root execution, dropped capabilities, and `no-new-privileges` substantially reduce attack surface, a Linux container is **not equivalent to a dedicated virtual machine boundary**. For untrusted code or strict multi-tenant isolation, run Soveraign containers inside dedicated VMs (or VM-backed container runtimes).
2. **Self-hosted execution != local inference or data residency:** Self-hosting the Soveraign container ensures you own execution state, files, and configuration, **but whenever an agent invokes an external AI provider (OpenAI, Anthropic, Google, GitHub Copilot, Freebuff, etc.), prompts, code snippets, and context leave your infrastructure** according to that provider's data-handling terms. True local data residency requires configuring a locally hosted model endpoint (where supported by the runtime).
3. **Revocation vs. retained memory:** Revoking an agent's access token or repository membership stops future access, but copies of code, notes, or secrets previously written to `/workspace` or `/home/agent` remain until explicitly audited and purged.
4. **Post-deployment installer trust:** Running `soveraign-install-runtime` fetches proprietary upstream installers/packages over HTTPS directly from Anthropic/npm or Google. Run it only when you accept the respective vendor's terms and supply-chain trust model.
