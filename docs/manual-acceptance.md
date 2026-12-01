# Manual Acceptance Test Suite

Automated CI smoke tests (`scripts/Test-SoveraignContainer.ps1`) deliberately run without consumer subscription credentials or billable model inference. This document defines the manual acceptance procedures used by a human supervisor to validate interactive authentication, real agent workflows, post-deployment proprietary runtimes, and external Docker engine authorization.

## Prerequisites

- A Linux execution host (AMD64 or ARM64) running Docker Engine with Docker Compose v2.
- A verified Soveraign image tag or immutable digest (e.g., `ghcr.io/codebeltnet/soveraign:0.1.0`).
- Separate, dedicated test credentials or accounts owned by the agent (never the supervisor's personal credentials).

## Test 1: End-to-End Remote SSH + `tmux` Disconnection Survival

1. Copy `examples/agent.env.example` to a private `.env` on the execution host and set a test agent identity.
2. Start the container:
   ```bash
   docker compose -f docker/compose.yaml --env-file .env up -d
   ```
3. From your workstation, SSH into the host, enter the container, and start a `tmux` session:
   ```bash
   docker exec -it soveraign-agent bash
   tmux new-session -s accept-test
   ```
4. Launch a long-running command inside `tmux` (e.g., `for i in $(seq 1 120); do date; sleep 1; done`).
5. Close the SSH connection abruptly (or detach with `Ctrl+b d` and log out).
6. Reconnect over SSH after 30 seconds and run:
   ```bash
   docker exec -it soveraign-agent tmux attach -t accept-test
   ```
7. **Pass criteria:** The session reattaches cleanly and the loop continued printing timestamps while disconnected.

## Test 2: Interactive Authentication for Pre-Installed Runtimes

Inside a persistent `tmux` session, validate the runtimes you intend to operate:

1. **OpenAI Codex CLI:** Run `codex` (or configure `OPENAI_API_KEY`) and complete official interactive login. Execute a minimal read-only prompt (e.g., summarize a file in `/workspace`).
2. **OpenCode:** Run `opencode`, configure an official provider or custom endpoint, and execute a minimal prompt.
3. **GitHub Copilot CLI:** Run `copilot`, complete interactive GitHub device authentication with the agent's entitled account, and verify a minimal prompt.
4. **Freebuff:** Run `freebuff` (first run downloads and verifies the native platform binary) and verify TUI startup and response.
5. **Pass criteria:** Interactive terminal rendering (UTF-8, colors, input) works smoothly; credentials persist in `/home/agent` after exiting and restarting the container.

## Test 3: Post-Deployment Installation of Proprietary Runtimes

1. Inside the container, run:
   ```bash
   soveraign-install-runtime list
   soveraign-install-runtime claude
   soveraign-install-runtime antigravity
   ```
2. Verify both binaries resolve from persistent `~/.local`:
   ```bash
   command -v claude
   command -v agy
   ```
3. Recreate the container (`docker compose -f docker/compose.yaml --env-file .env up -d --force-recreate`) without removing volumes.
4. Re-enter the container and verify `claude --version` and `agy --version` (or `--help`) remain installed and operational.
5. Complete interactive login where authorized and verify a representative task.
6. **Pass criteria:** Both proprietary runtimes install cleanly from official sources into `/home/agent/.local` and survive container replacement.

## Test 4: Native Container Build Against an External Rootless/Remote Docker Engine

1. Provision an isolated rootless Docker daemon or TLS-authenticated remote Docker engine (do **not** use the host rootful `/var/run/docker.sock`).
2. Start Soveraign using `examples/compose.docker-remote.yaml` with `SOVERAIGN_DOCKER_HOST` configured.
3. Inside the container, verify connectivity and build/run a minimal test image:
   ```bash
   docker version
   docker buildx version
   docker run --rm ubuntu:26.04 uname -m
   ```
4. **Pass criteria:** Native container build and execution succeed against the external engine while the Soveraign container remains unprivileged (`privileged: false`, `cap_drop: [ALL]`).

## Test 5: Controlled Upgrade Preservation

1. Create a test repository in `/workspace/upgrade-check`, customize `~/.bashrc`, and record `git config user.name` / `git config user.email`.
2. Recreate the container with a newer Soveraign image tag/digest while keeping volumes intact.
3. **Pass criteria:** `/workspace/upgrade-check`, custom `~/.bashrc`, runtime auth state, conversation history, and post-deployment runtimes in `~/.local` remain intact; runtime Git identity still matches `.env`.
