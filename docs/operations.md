# Operations, Lifecycles, and Persistent State

## 1. Four Distinct Lifecycles

Soveraign explicitly separates four operational lifecycles so operators know what persists, what restarts, and when inference tokens are consumed:

| Lifecycle | Scope | Duration & Behavior | Token Consumption |
|---|---|---|---|
| **Agent identity lifecycle** | Logical agent identity (operational name, personality instructions, external grants, Git identity) | Long-lived across machines, container replacements, models, and runtimes | None |
| **Execution environment lifecycle** | Docker container (`tini` + `sleep infinity`) + instance-scoped persistent volumes | Long-lived idle workspace (`restart: unless-stopped`); replaced cleanly during image upgrades | **Zero** while idle |
| **Individual AI process lifecycle** | An official runtime invocation (`codex`, `claude`, `agy`, `opencode`, `copilot`, `freebuff`) | Ephemeral; invoked on demand inside `tmux` or a script, exits when its work finishes | Only while actively reasoning |
| **Task lifecycle** | A bounded unit of engineering work | Survives terminal disconnect (`tmux`) and produces durable file/Git state that outlives both AI processes and container replacements | Only during active AI process steps |

*An agent is never done. A task is done.*

### Modest Concurrency Target

The expected personal workload is modest: roughly **two to five concurrent engineering jobs**, rather than an indefinitely active autonomous fleet. This is an operational target — not a provider-guaranteed concurrency allowance.

### Staged Operational Progression

Soveraign follows a deliberate four-stage progression — **only Stage 1 is implemented in v0.1.0**:

1. **Stage 1 (v0.1.0 — Implemented):** Manual task execution via SSH to the execution host, `docker exec`, and `tmux`.
2. **Stage 2 (Deferred):** Scheduled execution through simple deterministic scripts (PowerShell 7 / .NET) and host-level timers (`systemd` timers / cron).
3. **Stage 3 (Deferred):** Event-driven execution using durable file-based task state.
4. **Stage 4 (Deferred):** Distributed delegation and orchestration only when demonstrated practical requirements justify it.

Stages 2–4 are intentionally not implemented prematurely.

## 2. Remote Access and Terminal Disconnection Survival

The v0.1.0 operational workflow relies solely on SSH, Docker, and `tmux` with zero exposed container ports:

1. Connect to the Linux execution host over SSH:
   ```bash
   ssh operator@execution-host
   ```
2. Enter the target instance container as the non-root `agent` user:
   ```bash
   docker exec -it <instance-name> bash
   ```
3. Start or reattach to a persistent `tmux` session:
   ```bash
   tmux new-session -A -s work
   ```
4. Invoke an installed official agent runtime (`codex`, `claude`, `agy`, `opencode`, `copilot`, or `freebuff`) inside `tmux`.
5. Detach cleanly (`Ctrl+b d`) and disconnect SSH. The running task continues inside the container independently of your workstation.

Reconnecting later:

```bash
ssh operator@execution-host
docker exec -it <instance-name> tmux attach -t work
```

### Optional Native SSH Connectivity (Docker Compose & Kubernetes)

OpenSSH Server is included in the image and **disabled by default** (`SOVERAIGN_SSH_ENABLED=false`). Docker Compose and Kubernetes share the exact same Soveraign SSH operating contract (public-key auth only, persistent host keys in `/home/agent/.config/soveraign/ssh/host_keys` with `0600 root:root` private keys and `0644 root:root` `*.pub` public keys, full PAM environment, SFTP, and forwarding).

To enable native SSH on a Docker Compose deployment (including Linux AMD64 containers through Docker Desktop on Windows):

1. Download the version-aligned standalone release assets (`compose.yml`, `compose.ssh.yml`, `agent.env.example`) from the GitHub Release — or use `docker/compose.yaml`, `examples/compose.ssh.yml`, and `examples/agent.env.example` from a repository checkout.
2. Copy `agent.env.example` to a private `.env` file, set a unique `SOVERAIGN_INSTANCE_NAME`, set both `SOVERAIGN_GIT_USER_NAME` and `SOVERAIGN_GIT_USER_EMAIL` to the digital colleague's identity (reconciling global Git identity and `alias.bot` automatically), and add your operator SSH **public** key (`*.pub`, never a private key) to `SOVERAIGN_SSH_AUTHORIZED_KEYS`.
3. Choose your host interface binding (never exposed publicly by default):
   - **Localhost only (default):** keep `SOVERAIGN_SSH_BIND_ADDRESS=127.0.0.1` and `SOVERAIGN_SSH_HOST_PORT=2222`.
   - **Direct private LAN access:** set `SOVERAIGN_SSH_BIND_ADDRESS=<host-private-lan-ip>` and restrict TCP `2222` in your host firewall to trusted LAN workstations.
   - **Optional host-level VPN (WireGuard / Tailscale):** run the VPN client on the host (never inside the Soveraign image) and set `SOVERAIGN_SSH_BIND_ADDRESS=<host-vpn-ip>` (for example `100.x.y.z` from `tailscale ip -4`).
4. Start with the SSH override:
   ```bash
   # From standalone GitHub Release assets:
   docker compose -f compose.yml -f compose.ssh.yml --env-file .env up -d

   # Or from a repository checkout (backward-compatible path):
   docker compose -f docker/compose.yaml -f examples/compose.ssh.yml --env-file .env up -d
   ```
5. Verify the persistent host key fingerprint (`docker logs <instance-name> | grep SHA256:`), configure `~/.ssh/config`, and connect as user `agent`.

For complete private LAN, LoadBalancer, WireGuard, Tailscale, firewall, and remote IDE (Orca) guidance across both Docker Compose and Kubernetes, see [docs/remote-connectivity.md](remote-connectivity.md) and [kubernetes/README.md](../kubernetes/README.md).

### Docker Desktop on Windows (Linux AMD64 Containers)

Docker Compose is a **first-class** Soveraign deployment option alongside native ARM64 and AMD64 Kubernetes clusters, including **AMD64 Linux containers running through Docker Desktop on Windows** (WSL 2 / LinuxKit backend):

- **Linux containers vs. native Windows execution:** Running Soveraign through Docker Desktop executes the exact same `linux/amd64` Ubuntu 26.04 LTS OCI image, entrypoint, runtimes, skills, and SSH contract as a Linux Docker host. Native Windows agent environments (Windows containers or host-Windows provisioning) remain outside `v0.1.1` scope.
- **Named volumes by default:** Always keep the default Docker named volumes (`soveraign_home`, `soveraign_workspace`, `soveraign_cache`) rather than binding Windows NTFS paths (`C:\...`) into `/home/agent` or `/workspace`. Named volumes reside on Docker Desktop's Linux ext4 filesystem, preserving POSIX permissions (`0600` SSH host keys, `0700` `~/.ssh`), symbolic links (used by `soveraign-sync-skills` runtime discovery), SQLite file locking, and fast Git status performance.
- **Declarative Git identity & `git-visual-commits`:** Setting both `SOVERAIGN_GIT_USER_NAME` and `SOVERAIGN_GIT_USER_EMAIL` in `.env` automatically configures global `user.name`, `user.email`, and the `git bot` alias (`alias.bot`) in `~/.gitconfig` on startup, detects conflicting identity config, preserves unrelated Git settings, and persists across container replacement.
- **Remote IDE access from Windows:** With `compose.ssh.yml` bound to `127.0.0.1:2222` (or a private LAN / host Tailscale IP), Windows `ssh`, `sftp`, and Orca connect directly to the Linux container using standard `%USERPROFILE%\.ssh\config`.

### Optional GitHub CLI Authentication and Workspace Layout

Clone Git repositories into independent per-repository directories under `/workspace/<organization>/<repository>` rather than initializing `/workspace` itself as a Git repository. Keep GitHub account authentication strictly separate from Git commit attribution (`SOVERAIGN_GIT_USER_NAME` / `SOVERAIGN_GIT_USER_EMAIL`). If the digital colleague requires authenticated GitHub operations using its authorized GitHub account:

```bash
gh auth login --hostname github.com --git-protocol https --web
gh auth setup-git --hostname github.com
gh auth status --hostname github.com
```

### Codebelt Agentic Skills Maintenance

By default (`SOVERAIGN_CODEBELT_SKILLS_ENABLED=true`), maintained [Codebelt Agentic](https://github.com/codebeltnet/agentic) skills are installed into persistent `/home/agent/.agents/skills` and reconciled across installed runtimes without contacting GitHub during ordinary startup when valid skills already exist. Use `soveraign-sync-skills status`, `soveraign-sync-skills verify`, `soveraign-sync-skills reconcile`, and `soveraign-sync-skills refresh` to inspect or refresh them, or set `SOVERAIGN_CODEBELT_SKILLS_ENABLED=false` to opt out.

### What Survives Disconnects, Restarts, and Replacements

| Event | Live `tmux` Sessions & Processes | Container Writable Layer (e.g., `sudo apt-get` packages) | Persistent Volumes (`/home/agent`, `/workspace`, `/home/agent/.cache`) |
|---|---|---|---|
| Workstation sleeps / SSH drops / `tmux` detaches | **Survive** — tasks keep running inside the container | **Preserved** | **Preserved** |
| Ordinary restart (`docker compose ... restart` or host reboot) | **Terminate** — processes do not survive restart | **Preserved** | **Preserved** |
| Container replacement (`up -d --force-recreate` / image upgrade) | **Terminate** | **Discarded** (rebuilt from OCI image) | **Preserved** |

**Important:** Persistent files never automatically preserve live in-memory process execution. After a container restart, container replacement, or host reboot, recover work by re-entering the container, inspecting durable files and Git status in `/workspace`, and resuming the runtime's persisted conversation history or task notes in `/home/agent`.

## 3. Instance-Scoped Persistent Storage

`docker/compose.yaml` scopes the Compose project name, container name, hostname, default network, and named volumes to `SOVERAIGN_INSTANCE_NAME` (or `COMPOSE_PROJECT_NAME` when explicitly set):

- **Project name:** `${COMPOSE_PROJECT_NAME:-${SOVERAIGN_INSTANCE_NAME:-soveraign-agent}}`
- **Container name and hostname:** `${SOVERAIGN_CONTAINER_NAME:-${SOVERAIGN_INSTANCE_NAME:-${COMPOSE_PROJECT_NAME:-soveraign-agent}}}` (hostname omits the `SOVERAIGN_CONTAINER_NAME` override), so setting only `COMPOSE_PROJECT_NAME` still yields a unique container name
- **Named volumes created per instance:**
  - `<instance>_soveraign_home` -> `/home/agent` (authentication state, runtime configs, conversation history, `.agent/skills`, `.agent/mcp`, SSH keys, shell/editor customizations, and post-deployment runtimes in `~/.local`)
  - `<instance>_soveraign_workspace` -> `/workspace` (Git repositories, worktrees, task artifacts, and active code)
  - `<instance>_soveraign_cache` -> `/home/agent/.cache` (disposable package and build caches)

### Guarantees and Rules

- **Naming convention:** Use lowercase letters, digits, hyphens, or underscores for `SOVERAIGN_INSTANCE_NAME` (e.g., `colleague-arm64-01`) and keep it stable across upgrades so Docker Compose reattaches the same named volumes.
- **No accidental shared writable state:** Two independently configured instances — even when belonging to the same logical `SOVERAIGN_AGENT_NAME` — receive separate Compose project names and separate named volumes. Never mount the same writable `/home/agent` volume into two concurrently running containers.
- **Shared declarative identity separation:** Optional read-only identity/personality files may be mounted at `/etc/soveraign/identity:ro` across multiple instances while keeping every instance's writable `/home/agent` and `/workspace` strictly isolated.
- **System-level changes outside persistent volumes:** Because the agent has passwordless in-container `sudo`, it can install OS packages (`sudo apt-get install ...`) or adjust `/etc` files as needed. Those changes survive ordinary container restarts, but **do not survive container replacement or image upgrades**. Capture any recurring system-level customizations in a reproducible provisioning script stored in `/home/agent` (or `/etc/soveraign/identity:ro`) so they can be re-applied cleanly after replacement.

### Migration Note for Existing Experimental Deployments

Earlier experimental drafts of `docker/compose.yaml` hardcoded `name: soveraign`, creating volumes named `soveraign_soveraign_home`, `soveraign_soveraign_workspace`, and `soveraign_soveraign_cache`.

If you have an existing experimental deployment and want to adopt instance-scoped naming (for example, `SOVERAIGN_INSTANCE_NAME=dev-01`), either:

1. **Preserve existing volumes temporarily** by setting `COMPOSE_PROJECT_NAME=soveraign` in your private `.env` file, **or**
2. **Migrate cleanly to instance-scoped volumes** by stopping the old container, archiving `soveraign_soveraign_home` and `soveraign_soveraign_workspace` using the backup procedure below, and restoring that archive into the new instance's clean, explicitly emptied volumes using the restore procedure in Section 6 before starting the new instance.

## 4. Ownership and Permissions

The container user is `agent` (`1000:1000`) with passwordless `sudo`:

- **Docker named volumes (recommended):** Automatically initialized with `1000:1000` ownership from the OCI image.
- **Host bind mounts (optional):** Ensure host directories are owned by `1000:1000` before starting:
  ```bash
  sudo install -d -o 1000 -g 1000 /srv/soveraign/<instance>/home /srv/soveraign/<instance>/workspace
  ```
- **SSH directory permissions:** `entrypoint.sh` creates `/home/agent/.ssh` with mode `0700`. Keep private keys `0600`.
- **Avoiding root-owned home files:** Do not run `soveraign-install-runtime` or ordinary development commands under `sudo`; reserve `sudo` for system-level administration inside the container.

## 5. External Lifecycle Control and Kill Switch

Operator sovereignty is enforced from the host using standard Docker and OS controls rather than a custom control plane. The agent has **no authority** to disable host lifecycle controls or expand its own infrastructure grants.

Always pass the instance's `--env-file` (for example, `ENV_FILE=".env.example-agent-01"`) consistently so every Compose command targets the intended project and container:

| Control | Host Command | Effect |
|---|---|---|
| **Pause** (freeze all processes immediately) | `docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" pause` | Freezes CPU execution via cgroups without terminating processes; useful for immediate inspection. |
| **Resume** | `docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" unpause` | Resumes frozen processes. |
| **Graceful stop** | `docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" stop` | Sends `SIGTERM` via PID 1 `tini` so processes flush state and shut down cleanly; marks the container stopped so `restart: unless-stopped` will not restart it. Preserves container layer and volumes. |
| **Emergency kill switch** | `docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" kill` | Sends `SIGKILL` immediately to terminate runaway execution without waiting for cooperation. See restart-policy confirmation below. |
| **Restart** | `docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" restart` | Restarts container; terminates live processes while preserving writable layer and volumes. |
| **Replace / clean reset** | `docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" up -d --force-recreate` | Discards the container writable layer and creates a fresh container attached to the same persistent volumes. |
| **Network isolation (immediate)** | Disconnect **every** attached Docker network (see below) | Cuts container network egress/ingress while leaving the container inspectable. Reconnect explicitly or enforce tighter host firewall (`nftables`/`ufw`) rules. |

### Emergency Termination and `restart: unless-stopped`

`docker/compose.yaml` sets `restart: unless-stopped` so idle instances return cleanly after a host reboot, while relying solely on the image's `/usr/bin/tini` entrypoint as PID 1 (no redundant Compose `init: true`).

- Running `docker compose ... kill` (default `SIGKILL`) terminates all container processes immediately and marks the container manually stopped in Docker Engine so `unless-stopped` does not immediately restart it.
- However, sending a non-default signal (`kill -s ...`), an abnormal in-container process exit, or a host/daemon restart can interact differently with restart policies if the container was not explicitly stopped or removed.
- Always **confirm the instance remains stopped** after an emergency kill:
  ```bash
  CONTAINER="$(docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" ps -aq)"
  docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" ps -a
  docker inspect -f '{{.Name}} status={{.State.Status}} restarting={{.State.Restarting}} exit={{.State.ExitCode}} restarts={{.RestartCount}}' "${CONTAINER}"
  ```
  Verify `status=exited` and `restarting=false`. If you want guaranteed non-restart across host/daemon reboots while preserving all persistent volumes, follow up with `docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" stop` or `docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" down` (without `--volumes`).

### Complete Network Isolation Across All Attached Networks

Disconnecting only `<project>_default` does **not** isolate a container if Compose overrides or manual commands attached additional Docker networks (for example, an external Docker build-engine network or secondary bridge network).

To isolate a container completely, enumerate and disconnect **every** attached network, then verify no networks remain:

```bash
CONTAINER="$(docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" ps -aq)"
for net in $(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "${CONTAINER}"); do
  docker network disconnect "${net}" "${CONTAINER}"
done
# Confirm complete isolation (must print {})
docker inspect -f '{{json .NetworkSettings.Networks}}' "${CONTAINER}"
```

> [!WARNING]
> **External side effects are irreversible by local snapshots:** Pausing, killing, or restoring a local volume snapshot stops further actions and restores local files, but **cannot undo actions already performed against external services** (pushed Git commits, opened PRs, sent emails, API mutations, or cloud infrastructure changes). Enforce least-privilege external grants and branch protection accordingly.

## 6. File-First Persistence and Backup Strategy

Soveraign is deliberately **file first**:

- **Primary storage:** Local persistent Docker volumes (`<project>_soveraign_home`, `<project>_soveraign_workspace`).
- **No mandatory external storage infrastructure:** No database, distributed filesystem, storage abstraction framework, or mandatory synchronization daemon is required.
- **Optional remote backups:** Operators may copy encrypted backup archives to a privately controlled NAS over VPN, inexpensive cloud object storage, or other operator-controlled destinations. Remote backup targets are **strictly optional** — an agent instance must remain fully operational whenever remote backup infrastructure is offline or unreachable.

Always derive the effective Compose project name directly from the instance's `--env-file` so every `docker compose` and `docker run` volume command targets the exact same project (even when `COMPOSE_PROJECT_NAME` overrides `SOVERAIGN_INSTANCE_NAME`). Stop the instance before backing up so SQLite session stores, Git repositories, and runtime state files are filesystem-consistent.

### Backup (Instance-Scoped Named Volumes)

```bash
ENV_FILE=".env"   # Set to the target instance's env file (e.g., .env.example-agent-01)
PROJECT="$(docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" config --format json | jq -r '.name')"

docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" stop
docker run --rm \
  -v "${PROJECT}_soveraign_home:/source/home:ro" \
  -v "${PROJECT}_soveraign_workspace:/source/workspace:ro" \
  -v "$PWD/backups:/backup" \
  ubuntu:26.04 \
  tar --numeric-owner -czpf "/backup/${PROJECT}-$(date -u +%Y%m%dT%H%M%SZ).tar.gz" -C /source home workspace
docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" start
```

> [!CAUTION]
> **Protect backup archives as secrets:** `/home/agent` contains OAuth refresh tokens, API credentials, SSH private keys, and conversation transcripts. Encrypt archives at rest (for example with `age`, `gpg`, or encrypted backup tooling such as `restic`/`borg`) before storing or copying them off-host.

### Restore Into New or Explicitly Emptied Volumes

Never extract a backup archive on top of populated volumes: overlaying files onto existing volumes leaves deleted files, stale lockfiles, old tokens, and orphaned Git refs behind. Always restore into either:

1. **A brand-new instance** (recommended for recovery drills and migrations — point `ENV_FILE` to a new `.env` with an unused `SOVERAIGN_INSTANCE_NAME`), **or**
2. **Explicitly removed/emptied target volumes** for an existing instance (`down --volumes` removes the instance's current volumes before recreating them cleanly).

```bash
ENV_FILE=".env"   # Target instance env file (new instance or existing instance being replaced)
ARCHIVE="<archive>.tar.gz"
PROJECT="$(docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" config --format json | jq -r '.name')"

# 1. Stop/remove the target container and its existing volumes (DESTRUCTIVE for existing instances)
docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" down --volumes

# 2. Pre-create Compose-managed volumes with exact Compose metadata without starting the container
docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" create

# 3. Explicitly empty target volumes (removing any image-seeded skeleton files) and extract cleanly
docker run --rm \
  -v "${PROJECT}_soveraign_home:/target/home" \
  -v "${PROJECT}_soveraign_workspace:/target/workspace" \
  -v "$PWD/backups:/backup:ro" \
  ubuntu:26.04 \
  sh -eu -c '
    find /target/home -mindepth 1 -delete
    find /target/workspace -mindepth 1 -delete
    tar --numeric-owner -xzpf "/backup/'"${ARCHIVE}"'" -C /target
    chown 1000:1000 /target/home /target/workspace
  '

# 4. Start the restored instance
docker compose -f docker/compose.yaml --env-file "${ENV_FILE}" up -d
```

Periodically verify recoverability by validating archive checksums/listings (`tar -tzf`) and performing a test restore into a scratch instance env file (e.g., `SOVERAIGN_INSTANCE_NAME=test-restore-01`) so you know backups are intact before an incident occurs.

## 7. Controlled Image Upgrades

Soveraign never auto-updates running deployments. Upgrade intentionally:

1. Review [CHANGELOG.md](../CHANGELOG.md) and [docs/compatibility.md](compatibility.md) for breaking changes or migration notes.
2. Back up `<instance>_soveraign_home` and `<instance>_soveraign_workspace` before major or minor upgrades.
3. Update `SOVERAIGN_IMAGE` in your private `.env` file to an exact Docker Hub release or immutable digest (e.g., `docker.io/codebeltnet/soveraign:0.1.1` or `docker.io/codebeltnet/soveraign:0.1.1@sha256:...`). Optionally verify it first with `gh attestation verify oci://docker.io/codebeltnet/soveraign:0.1.1 --repo codebeltnet/soveraign`. Floating tags (`0.1`, `0`) never trigger replacement on their own. A running container changes only when you pull and recreate it.
4. Pull and recreate the container while keeping volumes attached:
   ```bash
   docker compose -f docker/compose.yaml --env-file .env pull
   docker compose -f docker/compose.yaml --env-file .env up -d --force-recreate
   ```
5. Re-run any instance provisioning script if you rely on OS packages installed outside `/home/agent` and `/workspace`.
6. Verify identity, toolchains, persisted workspaces, dotfiles, post-deployment runtimes in `~/.local`, provider and GitHub auth, SSH host keys (if enabled), and Codebelt skills (`soveraign-sync-skills status`). Existing `v0.1.0` volumes upgrade to `v0.1.1` in place without reauthentication or data loss. For Kubernetes upgrades and durable `kubectl scale --replicas=0` kill switches, see [kubernetes/README.md](../kubernetes/README.md).
