# Manual Acceptance Test Suite

Automated CI smoke tests (`scripts/Test-SoveraignContainer.ps1`) deliberately run without consumer subscription credentials or billable model inference. This document defines the manual acceptance procedures performed by a human operator to validate interactive provider authentication, live agent tasks, administrative autonomy, independent instance isolation, host-controlled kill switches, and external Docker engine authorization — especially on a native `linux/arm64` execution host.

## Prerequisites

- A Linux execution host (native AMD64 or native ARM64) running Docker Engine and Docker Compose v2.
- A verified Soveraign image tag or immutable digest (e.g., `docker.io/codebeltnet/soveraign:0.1.0`).
- Authorized provider accounts/subscriptions (or dedicated scoped API keys) complying with the applicable provider terms in [docs/runtimes.md](runtimes.md).

## Test 1: Independent Instance Isolation and Remote SSH + `tmux` Survival

1. Create two private `.env` files (`.env.inst-a` and `.env.inst-b`) with distinct lowercase `SOVERAIGN_INSTANCE_NAME` values (e.g., `accept-a` and `accept-b`), even if sharing the same `SOVERAIGN_AGENT_NAME`.
2. Start both instances:
   ```bash
   docker compose -f docker/compose.yaml --env-file .env.inst-a up -d
   docker compose -f docker/compose.yaml --env-file .env.inst-b up -d
   ```
3. Verify isolated named volumes exist (`docker volume ls | grep accept-`): `accept-a_soveraign_home` and `accept-b_soveraign_home` are distinct.
4. From your workstation, SSH into the host, enter `accept-a`, and start a `tmux` session:
   ```bash
   docker exec -it accept-a bash
   tmux new-session -s accept-test
   ```
5. Write a marker file inside `accept-a` (`echo only-in-a > ~/.agent/isolation-check.txt`) and launch a long-running loop (`for i in $(seq 1 120); do date; sleep 1; done`).
6. Detach (`Ctrl+b d`) or drop SSH abruptly, wait 30 seconds, reconnect, and run `docker exec -it accept-a tmux attach -t accept-test`.
7. Verify `accept-b` does **not** see `~/.agent/isolation-check.txt`.
8. **Pass criteria:** `tmux` continues uninterrupted across SSH disconnect, and both instances maintain completely isolated home/workspace volumes.

## Test 2: Administrative Autonomy Inside Container vs. Host Isolation

1. Inside `accept-a`, verify passwordless `sudo` and ordinary software installation without interactive prompts:
   ```bash
   sudo -n id
   sudo -n apt-get update && sudo -n apt-get install -y --no-install-recommends sqlite3
   sqlite3 --version
   ```
2. Verify host isolation boundaries:
   - Container is not privileged (`docker inspect -f '{{.HostConfig.Privileged}}' accept-a` returns `false`).
   - `/var/run/docker.sock` is not present inside the container.
   - Host filesystem and operator home directory are not accessible.
3. **Pass criteria:** Ordinary administrative operations succeed inside the container without interactive prompts while host isolation remains intact.

## Test 3: Explicit Post-Deployment Installation, Updates, and Interactive Authentication

1. Inside `accept-a` (as `agent`, **without** `sudo`), inspect and install the official runtimes you intend to operate:
   ```bash
   soveraign-install-runtime list
   soveraign-install-runtime codex
   soveraign-install-runtime claude
   soveraign-install-runtime antigravity
   # Optional: opencode, copilot, freebuff
   ```
2. Verify each installed executable resolves under persistent `/home/agent/.local`:
   ```bash
   soveraign-install-runtime list
   ```
3. Inside a persistent `tmux` session, authenticate each chosen official runtime using the headless container procedures documented in [docs/runtimes.md](runtimes.md) (no exposed container ports, no token extraction, and no unintended metered API keys):
   - **Codex:** `codex login --device-auth` (then verify `codex login status`), or the in-container loopback callback relay if device-code sign-in is disabled by workspace policy.
   - **Claude Code:** `claude auth login` (copy URL -> authorize in workstation browser -> paste authorization code; verify `claude auth status --text`), or `claude setup-token` where preferred.
   - **Antigravity:** Run `agy` interactively (copy URL -> authorize in workstation browser -> paste authorization code at the prompt).
4. Execute a small, real read-only engineering task (for example, summarizing a repository in `/workspace`) for each chosen runtime, and verify identity-first attribution in a scratch repository:
   - Confirm the configured synth Git identity (`git config user.name` / `git config user.email`) is used for commits.
   - Confirm no automatic vendor `Co-Authored-By` trailers, promotional footers (`Generated with ...`), or AI session URLs are appended.
   - When authenticating OpenAI Codex with a ChatGPT account, verify that Codex commit attribution is disabled in your ChatGPT/Codex account settings (see [docs/runtimes.md](runtimes.md)).
5. Verify runtime updates work independently (`soveraign-install-runtime update <runtime>`) and reconcile attribution settings idempotently without overwriting existing user configuration.
6. **Pass criteria:** Each selected official runtime installs and updates cleanly on the native architecture, authenticates natively without exposing container ports, persists credentials and identity-first attribution settings cleanly in the headless container (without requiring a desktop keyring daemon), and completes a representative task with proper terminal rendering (UTF-8, colors, interactive input).

## Test 4: Persistence Across Container Replacement vs. Non-Persistent System Layer

1. Record installed runtimes in `~/.local`, custom `~/.bashrc`, workspace files in `/workspace`, and an OS package installed via `sudo apt-get` in Test 2 (`sqlite3`).
2. Recreate the container without removing volumes:
   ```bash
   docker compose -f docker/compose.yaml --env-file .env.inst-a up -d --force-recreate
   ```
3. Re-enter `accept-a` and check:
   - Installed runtimes (`soveraign-install-runtime list`), provider auth state, conversation history, `~/.bashrc`, and `/workspace` are **preserved**.
   - System-level packages installed outside persistent volumes (`sqlite3`) are **absent** (confirming expected clean image replacement behavior) and can be restored via a provisioning script if desired.
4. **Pass criteria:** Persistent home, workspaces, runtimes, and auth state survive container replacement; container starts immediately with zero automatic vendor downloads.

## Test 5: Host-Controlled Lifecycle Operations and Kill Switch

1. Start a long-running process inside `accept-a` (e.g., `sleep 600` in `tmux`).
2. From the host, test each external operator control:
   - **Pause / Resume:** `docker compose -f docker/compose.yaml --env-file .env.inst-a pause` -> confirm container is frozen -> `unpause`.
   - **Network isolation:** Enumerate all attached networks (`docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' accept-a`), disconnect every attached network, verify `docker inspect -f '{{json .NetworkSettings.Networks}}' accept-a` returns `{}` and outbound requests fail immediately, then reconnect (`docker network connect accept-a_default accept-a`).
   - **Emergency kill switch & restart-policy verification:** Run `docker compose -f docker/compose.yaml --env-file .env.inst-a kill` -> confirm immediate termination and verify the container remains stopped (`docker compose -f docker/compose.yaml --env-file .env.inst-a ps -a` and `docker inspect -f '{{.State.Status}} restarting={{.State.Restarting}}' accept-a` report `exited` and `restarting=false`).
   - **Clean restart:** `docker compose -f docker/compose.yaml --env-file .env.inst-a up -d` -> confirm idle container returns with PID 1 `tini`, persistent volumes intact, and zero idle inference activity.
3. **Pass criteria:** All host-level intervention controls act immediately, cannot be bypassed from inside the container, and confirm complete network isolation and non-restarting stopped state.

## Test 6: Backup, Restore, and Native External Docker Engine (Optional)

1. Follow the project-derived backup and clean-volume restore procedure in [docs/operations.md](operations.md) against `accept-a` into a scratch instance (`accept-restore-check`) and verify files, runtime binaries, and `1000:1000` ownership recover cleanly without overlaying stale state.
2. If container builds inside the workspace are required, connect an isolated external rootless or mTLS remote Docker engine via [examples/compose.docker-remote.yaml](../examples/compose.docker-remote.yaml) and verify:
   ```bash
   docker version
   docker buildx version
   docker run --rm ubuntu:26.04 uname -m
   ```
3. **Pass criteria:** Backup restores cleanly with intact permissions (`1000:1000`), and authorized external Docker builds succeed while the Soveraign container remains `privileged: false` without host `/var/run/docker.sock`.
