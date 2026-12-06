# Security Model and Threat Boundaries

## 1. Core Security Posture: Constrain the Environment, Not the Agent

Soveraign applies defense in depth at the infrastructure, container, network, and external-grant layers rather than restricting ordinary engineering operations inside the workspace:

- **Prompt-based restrictions are not security boundaries.** Behavioral instructions guide collaboration; real enforcement lives in container isolation, host resource denial, instance-scoped storage, network policy, external least-privilege grants, and host-controlled kill switches.
- **No custom permission engine or command allowlist:** Soveraign deliberately does not implement interactive command approval proxies or custom allowlists inside the container.
- **Administrative autonomy inside the container:** The container runs as dedicated non-root user `agent` (`1000:1000`) with **passwordless `sudo`** (`/etc/sudoers.d/agent`) so the agent can install packages (`sudo apt-get install`), adjust container-local system configuration, and resolve unexpected engineering blockers without interactive prompts.
- **Host-level containment preserved:** `docker/compose.yaml` enforces `privileged: false` and relies on Docker's normal default capability set and default kernel confinement (seccomp and AppArmor/SELinux where active on the host). `no-new-privileges:true` and `cap_drop: [ALL]` are intentionally omitted because they block legitimate in-container `sudo` and package installation.
- **Deny by default on host resources:** The container never mounts the operator's home directory, personal SSH keys, host management credentials, host rootful Docker socket, or unrelated host files.
- **Instance-scoped storage isolation:** Each instance gets its own Compose project and named volumes (`<instance>_soveraign_home`, `<instance>_soveraign_workspace`, `<instance>_soveraign_cache`), preventing accidental cross-instance sharing of credentials or session files.
- **No exposed container ports by default:** OpenSSH Server is disabled by default (`SOVERAIGN_SSH_ENABLED=false`) and no public SSH port, NodePort, Ingress, or LoadBalancer is published. When explicitly enabled, the base image and Kubernetes manifests bind `sshd` to loopback (`127.0.0.1:2222` by default); the Compose SSH override (`compose.ssh.yml`) instead sets the in-container listener to `0.0.0.0` so Docker's port mapping can reach it, while publishing the host port only on `SOVERAIGN_SSH_BIND_ADDRESS` (`127.0.0.1` by default). `sshd` disables root/password/keyboard-interactive logins, enforces public-key auth only, stores persistent private host keys as `0600 root:root` under `/home/agent/.config/soveraign/ssh/host_keys`, and adds only `SYS_CHROOT` and `AUDIT_WRITE` (required under CRI-O for privilege separation and PAM/PTY audit). Network-accessible listener binding (`0.0.0.0`) or private interface publishing (`SOVERAIGN_SSH_BIND_ADDRESS`) is strictly opt-in for private LAN LoadBalancers, operator-controlled VPNs (such as WireGuard), or the external Tailscale Kubernetes Operator (`loadBalancerClass: tailscale`, never Tailscale Funnel) — keeping VPN software outside the Soveraign image and protected by firewall/NetworkPolicy/ACL allowlists (see [docs/remote-connectivity.md](remote-connectivity.md) and [kubernetes/README.md](../kubernetes/README.md)). Note that `allowPrivilegeEscalation: true` (for in-container `sudo`) and optional `SYS_CHROOT`/`AUDIT_WRITE` capabilities do not satisfy Kubernetes `Restricted` Pod Security admission.
- **No embedded secrets or pre-authenticated runtimes:** Images, ConfigMaps, and Git history contain zero credentials, API keys, OAuth tokens, or SSH private keys, and the repository and images contain no personal deployment metadata. Rendered ConfigMaps do carry non-secret instance metadata (instance and agent names, Git identity, SSH listener settings, and authorized SSH public keys); keep rendered manifests in private deployment storage.
- **Headless credential storage awareness:** In headless Linux containers without a desktop keyring daemon, AI runtimes and GitHub CLI (`~/.config/gh/hosts.yml`) store file-backed authentication tokens inside persistent `/home/agent`. Protect persistent volumes and encrypt all backup archives as secrets. The stock deployments pass **no** credential environment variables into the container: `docker/compose.yaml` forwards only the Soveraign variables listed in its `environment:` block (a value in `.env` is used for interpolation and is not injected), and `kubernetes/soveraign.yml` reads only the non-secret ConfigMap through `envFrom`. Native headless login is the supported default. An operator who prefers an environment credential (for example `CLAUDE_CODE_OAUTH_TOKEN` or `ANTHROPIC_API_KEY`) must wire it explicitly: on Compose, use a private override file with an `environment:` entry such as `ANTHROPIC_API_KEY: ${ANTHROPIC_API_KEY}`; on Kubernetes, create a `Secret` out-of-band and add an `env` entry with `valueFrom.secretKeyRef` to the rendered Deployment. Confirm the variable reaches the runtime (`printenv ANTHROPIC_API_KEY >/dev/null && echo set` inside the container) rather than assuming it is active. Such credentials are not stored in `/home/agent` and are not captured by volume backups; manage and back them up separately.
- **No nested bubblewrap privilege relaxation:** Soveraign keeps default container seccomp and omits `CAP_SYS_ADMIN` / `privileged: true` rather than weakening container confinement to run nested `bubblewrap` inside the container.
- **External operator sovereignty:** Only the host operator can pause, stop, kill, network-isolate, recreate, back up, or expand grants for an instance.

## 2. In-Container Autonomy vs. Host Authority

| Capability | Inside the Container | On the Execution Host / External Services |
|---|---|---|
| Ordinary engineering & software installation (`sudo apt-get`, SDK tools, user binaries) | **Allowed** (passwordless `sudo` for `agent`) | **Denied** (scoped strictly to the container filesystem/namespaces) |
| Installing/updating official agent runtimes (`soveraign-install-runtime`) | **Allowed** (as `agent` into persistent `~/.local`) | **Denied** (cannot alter host software or OCI images) |
| Host Docker daemon, host files, operator credentials | **Denied by default** | **Operator-only** |
| Expanding repository, cloud, or network grants | **Denied** | **Operator-only** |
| Pausing, stopping, killing, or isolating the container | **Cannot disable** | **Operator-only** (host kill switch) |

## 3. Container Development and Docker Daemon Access

Soveraign includes `docker`, `docker buildx`, and `docker compose` CLIs so agents can build and test containers when explicitly authorized.

### Why the Host Rootful Docker Socket Is Prohibited by Default

Mounting `/var/run/docker.sock` from a rootful host Docker daemon is **functionally equivalent to granting unrestricted root access on the execution host**. Any process speaking to a rootful Docker daemon can mount host `/` into a privileged container and read or modify any file on the host.

Therefore:

- `docker/compose.yaml` **never** enables `privileged: true`.
- `docker/compose.yaml` **never** mounts `/var/run/docker.sock`.
- Docker daemon access is granted only as an explicit external resource boundary.

### Recommended Patterns for Authorized External Docker Engines

1. **Dedicated Rootless Docker Engine (preferred):** Run an isolated rootless Docker daemon under a dedicated unprivileged account (or inside a dedicated VM) and expose it explicitly via `DOCKER_HOST` (see [examples/compose.docker-remote.yaml](../examples/compose.docker-remote.yaml)).
2. **Isolated Remote Docker Engine with Mutual TLS:** Provision a dedicated remote build VM/host running Docker over TLS with client certificate authentication (`DOCKER_HOST=tcp://...`, `DOCKER_TLS_VERIFY=1`, `DOCKER_CERT_PATH` mounted read-only).
3. **Scoped network and storage:** Isolate the external build engine's network from host management interfaces and unrelated secrets.

## 4. Least-Privilege External Resource Sharing

Apply least privilege across every external resource granted to an agent:

- **Source control:** Grant repository access explicitly to the agent's dedicated machine user or GitHub App, with branch protection and pull-request-only rules on `main`.
- **Credentials:** Scope API keys, PATs, and service principals to minimal repositories, namespaces, and expiration windows; avoid silently injecting metered AI API keys alongside subscription logins.
- **Filesystem mounts:** Mount only the directories explicitly intended for that instance; mount shared declarative identity/personality files read-only (`/etc/soveraign/identity:ro`).
- **Network access:** Restrict lateral LAN and management-network access at the host firewall or Docker network level so agents cannot reach internal host administration services.

## 5. Container Isolation vs. Virtual Machine Isolation

Operators must understand the exact security boundary provided by an ordinary Linux container compared to a dedicated Virtual Machine:

- **Shared host Linux kernel:** Standard Linux containers isolate processes using kernel namespaces, cgroups, default Linux capabilities, and seccomp/AppArmor profiles, **but every container still shares the host Linux kernel**.
- **Effect of passwordless in-container `sudo`:** Granting passwordless `sudo` inside an unprivileged (`privileged: false`) container does **not** grant host root authority, because Docker still confines container root with namespaces, default capability dropping (e.g., no `CAP_SYS_ADMIN`, `CAP_SYS_MODULE`, `CAP_SYS_RAWIO`), seccomp syscall filtering, and AppArmor/SELinux. However, allowing root UID `0` inside the container does enlarge the reachable Linux kernel syscall surface slightly compared to strictly non-root + `no-new-privileges` execution, increasing theoretical exposure to Linux kernel privilege-escalation vulnerabilities (container escapes).
- **When to use dedicated VM isolation:** For untrusted codebases, adversarial inputs, multi-tenant environments, or high-sensitivity host infrastructure, run Soveraign containers **inside a dedicated Linux VM** (or a VM-backed container runtime) so the hypervisor provides a hardware-enforced kernel boundary between the container and the physical host.

## 6. Additional Residual Risks

1. **Self-hosted execution != local inference or data residency:** Self-hosting Soveraign ensures you control execution state, workspaces, and configuration, **but whenever an agent invokes an external AI provider (OpenAI, Anthropic, Google, GitHub Copilot, Freebuff, etc.), prompts, code snippets, and context leave your infrastructure** under that provider's data-handling terms. True local data residency requires configuring a locally hosted model endpoint where supported by the runtime.
2. **External side effects vs. local backups:** Local volume snapshots and backups can restore `/home/agent` and `/workspace`, but **cannot reverse external actions already taken** (pushed commits, sent emails, deleted remote resources, or third-party API calls).
3. **Revocation vs. retained memory:** Revoking an agent's token or repository membership stops future external access, but copies of files, notes, or transcripts already stored in `/workspace` or `/home/agent` remain until explicitly audited and purged.
4. **Post-deployment installer supply chain:** Running `soveraign-install-runtime` fetches official upstream packages or install scripts directly over HTTPS from the selected vendors (npm, Anthropic, Google, GitHub). Run it only for runtimes whose upstream distribution and terms you accept.
