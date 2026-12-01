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
- **Container name:** `${SOVERAIGN_CONTAINER_NAME:-${SOVERAIGN_INSTANCE_NAME:-soveraign-agent}}`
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
2. **Migrate cleanly to instance-scoped volumes** by stopping the old container, archiving `soveraign_soveraign_home` and `soveraign_soveraign_workspace` using the backup command below, starting the new instance once to initialize `<instance>_soveraign_home` / `<instance>_soveraign_workspace`, stopping it, and restoring the archive into the new instance-scoped volumes.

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

Always pass the instance's `--env-file` (or `-p <instance>`) so commands target the intended instance:

| Control | Host Command | Effect |
|---|---|---|
| **Pause** (freeze all processes immediately) | `docker compose -f docker/compose.yaml --env-file .env pause` | Freezes CPU execution via cgroups without terminating processes; useful for immediate inspection. |
| **Resume** | `docker compose -f docker/compose.yaml --env-file .env unpause` | Resumes frozen processes. |
| **Graceful stop** | `docker compose -f docker/compose.yaml --env-file .env stop` | Sends `SIGTERM` via `tini` so processes flush state and shut down cleanly; preserves container layer and volumes. |
| **Emergency kill switch** | `docker compose -f docker/compose.yaml --env-file .env kill` (or `docker kill <instance>`) | Sends `SIGKILL` immediately to terminate runaway execution without waiting for cooperation. |
| **Restart** | `docker compose -f docker/compose.yaml --env-file .env restart` | Restarts container; terminates live processes while preserving writable layer and volumes. |
| **Replace / clean reset** | `docker compose -f docker/compose.yaml --env-file .env up -d --force-recreate` | Discards the container writable layer and creates a fresh container attached to the same persistent volumes. |
| **Network isolation (immediate)** | `docker network disconnect <instance>_default <instance>` | Cuts all container network egress/ingress immediately while leaving the container inspectable. Reconnect with `docker network connect` or enforce tighter host firewall (`nftables`/`ufw`) rules. |

> [!WARNING]
> **External side effects are irreversible by local snapshots:** Pausing, killing, or restoring a local volume snapshot stops further actions and restores local files, but **cannot undo actions already performed against external services** (pushed Git commits, opened PRs, sent emails, API mutations, or cloud infrastructure changes). Enforce least-privilege external grants and branch protection accordingly.

## 6. File-First Persistence and Backup Strategy

Soveraign is deliberately **file first**:

- **Primary storage:** Local persistent Docker volumes (`<instance>_soveraign_home`, `<instance>_soveraign_workspace`).
- **No mandatory external storage infrastructure:** No database, distributed filesystem, storage abstraction framework, or mandatory synchronization daemon is required.
- **Optional remote backups:** Operators may copy encrypted backup archives to a privately controlled NAS over VPN, inexpensive cloud object storage, or other operator-controlled destinations. Remote backup targets are **strictly optional** — an agent instance must remain fully operational whenever remote backup infrastructure is offline or unreachable.

Stop the instance before backing up so SQLite session stores, Git repositories, and runtime state files are filesystem-consistent.

### Backup (Instance-Scoped Named Volumes)

```bash
INSTANCE="example-agent-01"   # Must match SOVERAIGN_INSTANCE_NAME / COMPOSE_PROJECT_NAME

docker compose -f docker/compose.yaml --env-file .env stop
docker run --rm \
  -v "${INSTANCE}_soveraign_home:/source/home:ro" \
  -v "${INSTANCE}_soveraign_workspace:/source/workspace:ro" \
  -v "$PWD/backups:/backup" \
  ubuntu:26.04 \
  tar -czf "/backup/${INSTANCE}-$(date -u +%Y%m%dT%H%M%SZ).tar.gz" -C /source home workspace
docker compose -f docker/compose.yaml --env-file .env start
```

> [!CAUTION]
> **Protect backup archives as secrets:** `/home/agent` contains OAuth refresh tokens, API credentials, SSH private keys, and conversation transcripts. Encrypt archives at rest (for example with `age`, `gpg`, or encrypted backup tooling such as `restic`/`borg`) before storing or copying them off-host.

### Restore and Recoverability Verification

```bash
INSTANCE="example-agent-01"

docker compose -f docker/compose.yaml --env-file .env down
docker volume create "${INSTANCE}_soveraign_home"
docker volume create "${INSTANCE}_soveraign_workspace"
docker run --rm \
  -v "${INSTANCE}_soveraign_home:/target/home" \
  -v "${INSTANCE}_soveraign_workspace:/target/workspace" \
  -v "$PWD/backups:/backup:ro" \
  ubuntu:26.04 \
  tar -xzf "/backup/<archive>.tar.gz" -C /target
docker compose -f docker/compose.yaml --env-file .env up -d
```

Periodically verify recoverability by validating archive checksums/listings (`tar -tzf`) and performing a test restore into a scratch instance name (`test-restore-01`) so you know backups are intact before an incident occurs.

## 7. Controlled Image Upgrades

Soveraign never auto-updates running deployments. Upgrade intentionally:

1. Review [CHANGELOG.md](../CHANGELOG.md) and [docs/compatibility.md](compatibility.md) for breaking changes or migration notes.
2. Back up `<instance>_soveraign_home` and `<instance>_soveraign_workspace` before major or minor upgrades.
3. Update `SOVERAIGN_IMAGE` in your private `.env` file to a verified release tag or immutable digest (e.g., `ghcr.io/codebeltnet/soveraign:0.1.0@sha256:...`).
4. Pull and recreate the container while keeping volumes attached:
   ```bash
   docker compose -f docker/compose.yaml --env-file .env pull
   docker compose -f docker/compose.yaml --env-file .env up -d --force-recreate
   ```
5. Re-run any instance provisioning script if you rely on OS packages installed outside `/home/agent` and `/workspace`.
6. Verify identity, toolchains, persisted workspaces, dotfiles, and post-deployment runtimes in `~/.local`.
