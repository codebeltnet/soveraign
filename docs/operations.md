# Operations and Persistent State

## 1. Remote Access Model

The initial operational model is deliberately simple and requires no additional software beyond SSH, Docker, and `tmux`:

1. Connect to the Linux execution host over SSH:
   ```bash
   ssh supervisor@execution-host
   ```
2. Enter the running Soveraign container as the non-root `agent` user:
   ```bash
   docker exec -it soveraign-agent bash
   ```
3. Create or reattach to a persistent `tmux` session:
   ```bash
   tmux new-session -A -s work
   ```
4. Launch an official agent CLI (`codex`, `opencode`, `copilot`, `freebuff`, `claude`, or `agy`) manually inside `tmux`.
5. Detach cleanly (`Ctrl+b d`) and close SSH. Work continues inside the container independently of your workstation.

Reconnecting later:

```bash
ssh supervisor@execution-host
docker exec -it soveraign-agent tmux attach -t work
```

No SSH daemon or agent network service is exposed from the container by default.

## 2. Process Survival vs. Container and Host Restarts

Understand the distinction between surviving client disconnection and surviving container or host lifecycle events:

| Event | Live `tmux` Sessions & Running Processes | Persistent Disk State (`/home/agent`, `/workspace`) |
|---|---|---|
| Supervisor laptop sleeps / SSH disconnects / `tmux` detaches | **Survive** — tasks continue running inside the container | **Preserved** |
| `docker compose restart` / container replacement / image upgrade | **Terminate** — processes do not migrate across container restarts | **Preserved** on persistent volumes |
| Execution host reboot | **Terminate** — Docker restarts the container (`restart: unless-stopped`), starting fresh idle `tini` + `sleep infinity` | **Preserved** on persistent volumes |

Soveraign does **not** claim that live in-memory processes survive container replacement or host reboot. Resume work after a restart by reattaching to the container and resuming the agent's persisted conversation history or workspace.

## 3. Persistent State Separation

Soveraign strictly separates immutable software distribution, optional shared declarative identity configuration, and instance-local mutable state:

- **Immutable OCI image:** Ubuntu 26.04 LTS, primary & complementary SDKs, curated CLI tools, redistributable agent CLIs, and default skeleton files (`/etc/soveraign/skel`).
- **Shared declarative identity (optional, read-only):** Mounted at `/etc/soveraign/identity:ro` for shared personality instructions, values, or policies managed outside the container.
- **Instance-local mutable state (read-write volumes):**
  - `soveraign_home` -> `/home/agent`: authentication tokens, runtime configs, conversation history, `.agent/skills`, `.agent/mcp`, SSH keys, shell/editor customizations, and post-deployment runtimes in `~/.local`.
  - `soveraign_workspace` -> `/workspace`: Git repositories, worktrees, and active working files.
  - `soveraign_cache` -> `/home/agent/.cache`: disposable package and build caches.

### Concurrency Warning

Do **not** mount the same writable `/home/agent` volume into two simultaneously running container instances. Agent runtimes, SQLite session stores, token refresh files, and shell history are not safe for concurrent multi-container writes unless an application explicitly documents support.

If one agent runs across multiple instances, share only read-only declarative identity configuration (`/etc/soveraign/identity:ro`) while keeping each instance's `/home/agent` and `/workspace` volumes isolated.

## 4. Ownership and Permissions

The runtime user is `agent` with predictable UID `1000` and GID `1000`:

- **Docker named volumes (recommended):** Automatically initialized with `1000:1000` ownership from the image's `/home/agent` and `/workspace` directories.
- **Host bind mounts:** Ensure the host directories are owned by `1000:1000` before starting the container:
  ```bash
  sudo install -d -o 1000 -g 1000 /srv/soveraign/agent-a/home /srv/soveraign/agent-a/workspace
  ```
- **SSH directory permissions:** `entrypoint.sh` creates `/home/agent/.ssh` with mode `0700`. Keep private keys `0600`.

## 5. Backup and Restoration

Stop the container before taking filesystem snapshots so SQLite databases, Git repositories, and runtime session files are consistent.

### Backup (Named Volumes)

```bash
docker compose -f docker/compose.yaml stop
docker run --rm \
  -v soveraign_soveraign_home:/source/home:ro \
  -v soveraign_soveraign_workspace:/source/workspace:ro \
  -v "$PWD/backups":/backup \
  ubuntu:26.04 \
  tar -czf "/backup/soveraign-$(date -u +%Y%m%dT%H%M%SZ).tar.gz" -C /source home workspace
docker compose -f docker/compose.yaml start
```

Treat backups as **sensitive secrets**: `/home/agent` contains OAuth refresh tokens, API credentials, SSH private keys, and conversation transcripts. Encrypt backups at rest.

### Restore

```bash
docker compose -f docker/compose.yaml down
docker run --rm \
  -v soveraign_soveraign_home:/target/home \
  -v soveraign_soveraign_workspace:/target/workspace \
  -v "$PWD/backups":/backup:ro \
  ubuntu:26.04 \
  tar -xzf /backup/<archive>.tar.gz -C /target
docker compose -f docker/compose.yaml --env-file .env up -d
```

## 6. Controlled Image Upgrades

Soveraign avoids automatic production updates. Upgrade intentionally:

1. Review [CHANGELOG.md](../CHANGELOG.md) and [docs/compatibility.md](compatibility.md) for any breaking changes or migration notes.
2. Back up `soveraign_home` and `soveraign_workspace` before major or minor upgrades.
3. Update `SOVERAIGN_IMAGE` in your private `.env` file to the verified release tag or immutable digest (e.g., `ghcr.io/codebeltnet/soveraign:0.2.0@sha256:...`).
4. Pull and recreate the container while retaining volumes:
   ```bash
   docker compose -f docker/compose.yaml --env-file .env pull
   docker compose -f docker/compose.yaml --env-file .env up -d --force-recreate
   ```
5. Verify identity, toolchains, and persisted state inside the new container. User dotfiles in `/home/agent` and post-deployment runtimes in `/home/agent/.local` remain intact across replacement.
