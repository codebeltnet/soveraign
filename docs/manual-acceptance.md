# Manual Acceptance Test Suite

Automated CI smoke tests (`scripts/Test-SoveraignContainer.ps1`) deliberately run without consumer subscription credentials or billable model inference. This document defines the manual acceptance procedures performed by a human operator to validate interactive provider authentication, live agent tasks, administrative autonomy, independent instance isolation, host-controlled kill switches, and external Docker engine authorization — especially on a native `linux/arm64` execution host.

## Acceptance Environments (`v0.1.1`)

Soveraign `v0.1.1` maintains one common operating contract across three practical acceptance environments:

1. **Native ARM64 Kubernetes with CRI-O on Oracle Cloud** (deployed with version-aligned Kubernetes `.yml` release assets).
2. **Native AMD64 Kubernetes in a homelab** (deployed with version-aligned Kubernetes `.yml` release assets and private LAN/LoadBalancer, WireGuard, or optional Tailscale Kubernetes Operator Service connectivity).
3. **AMD64 Linux containers through Docker Desktop on Windows** (deployed with standalone version-aligned `compose.yml`, `compose.ssh.yml`, and `agent.env.example` release assets using Docker named volumes for Linux-native filesystem semantics). Native Windows agent execution remains outside `v0.1.1` scope.

## Prerequisites

- One or more of the three acceptance environments above.
- A verified Soveraign image tag or immutable digest (e.g., `docker.io/codebeltnet/soveraign:0.1.1`).
- Authorized provider accounts/subscriptions (or dedicated scoped API keys) complying with the applicable provider terms in [docs/runtimes.md](runtimes.md), plus the digital colleague's authorized GitHub account for GitHub CLI verification.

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

## Test 7: Kubernetes / CRI-O Deployment (ARM64 Oracle Cloud & AMD64 Homelab), Durable Private SSH Service, Git Identity, Codebelt Skills, and Orca Interoperability

Perform this acceptance test on both Kubernetes acceptance environments (Oracle Cloud ARM64/CRI-O and homelab AMD64) using the version-aligned `v0.1.1` GitHub Release assets (without imperative patches or manual package installs):

1. **Declarative deployment, Git identity, & DNS (`ndots: 1`):** Download `configmap.yml`, `local-storage.yml`, `soveraign.yml`, `ssh-service.yml`, `ssh-service-tailscale.yml`, and `render-manifests.ps1`/`.sh` for `v0.1.1`. Render with `--target-arch arm64` on the Oracle Cloud ARM64 cluster and `--target-arch amd64` on the homelab AMD64 cluster (the renderers default to `arm64` and pin `kubernetes.io/arch`, so omitting it leaves the AMD64 Pod unschedulable), `--namespace <namespace>`, `--git-user-name`, `--git-user-email`, `--enable-ssh`, `--ssh-authorized-keys-file ~/.ssh/<operator-key>.pub`, persistent storage (`--include-local-storage --node-name <node> --host-data-root <path>` on a fresh cluster, or `--home-pvc <name> --workspace-pvc <name>` for pre-provisioned PVCs), and either `--ssh-listen-address 0.0.0.0 --include-ssh-service --ssh-service-type LoadBalancer` (private LAN LoadBalancer; keep the default `ClusterIP` only when a routed WireGuard/VPN path reaches cluster Service IPs) or `--ssh-listen-address 0.0.0.0 --include-tailscale-ssh-service` (optional Tailscale Operator). The PowerShell 7 renderer takes the equivalent `-TargetArch`, `-Namespace`, `-GitUserName`, `-GitUserEmail`, `-EnableSsh`, `-SshAuthorizedKeysFile`, `-IncludeLocalStorage`, `-NodeName`, `-HostDataRoot`, `-HomePvcName`, `-WorkspacePvcName`, `-SshListenAddress`, `-IncludeSshService`, `-SshServiceType`, and `-IncludeTailscaleSshService` parameters. Inspect and apply. Run every `kubectl` command in this test with `-n <namespace>` (the renderer defaults to `soveraign`). Confirm the Pod starts cleanly with `dnsConfig.options[ndots=1]` and `SYS_CHROOT` + `AUDIT_WRITE`.
2. **Declarative Git identity & `git-visual-commits` compatibility:** Without running any manual `git config` commands inside the Pod, confirm `git config --global --get user.name`, `git config --global --get user.email`, and `git config --global --get alias.bot` are populated for the digital colleague. In a disposable local repository, verify both `git commit` and `git bot commit` record the expected author and committer identity, confirm unrelated `~/.gitconfig` settings/aliases remain preserved, and confirm `git-visual-commits` accepts `git bot commit` immediately.
3. **Durable private SSH Service & Pod replacement:** Verify the SHA256 host key fingerprint from `kubectl -n <namespace> logs deployment/<instance>`, configure `~/.ssh/config` once pointing to the Kubernetes Service private endpoint (retaining `kubectl port-forward` as fallback/diagnostics), and verify interactive PTY shell, non-interactive command execution (`PATH`, `dotnet`, `pwsh`), SFTP, and SSH TCP forwarding through the actual Kubernetes Service. Run `kubectl -n <namespace> rollout restart deployment/<instance>` (existing SSH sessions close as expected) and confirm new SSH connections succeed immediately through the same Service endpoint with the identical host key fingerprint and zero manual SSH setup.
4. **Provider auth, live inference, and Codebelt skills discovery:** Provision `codex`, `claude`, and `antigravity` via `soveraign-install-runtime`, complete native headless login for each, confirm `soveraign-sync-skills verify` passes and `agent-smith` is discovered in live sessions, and run live inference through each provider.
5. **GitHub CLI authentication & persistence:** Run `gh auth login --hostname github.com --git-protocol https --web`, `gh auth setup-git --hostname github.com`, and `gh auth status --hostname github.com` using the digital colleague's authorized account (kept separate from Git commit attribution). Verify authenticated clone into `/workspace/<org>/<repo>` (without performing unauthorized remote mutations) and confirm `gh auth status` survives Pod replacement.
6. **Orca interoperability & real engineering task:** Connect Orca over SSH using the durable `~/.ssh/config` alias, allow Orca's managed remote server to provision, open `/workspace/<org>/<repo>` (verifying a Git-backed workspace rather than plain `/workspace`), check remote `hostname`/`uname -m`/available runtimes, and execute a real engineering task involving file operations, dependency restore, compilation, tests, and functional execution. Verify disconnection and reconnection.
7. **Upgrade from existing `v0.1.0` pilot instance:** Back up the pilot's `/home/agent`, `/workspace`, and pre-migration Kubernetes manifests, then follow Section 12 of [kubernetes/README.md](../kubernetes/README.md) (using the non-destructive migration procedure when transitioning from a single retained `subPath` PVC and/or a legacy Deployment selector such as `app: <instance>`, or the in-place upgrade when already using separate PVC roots and the standard `app.kubernetes.io/*` selector). Render `v0.1.1` manifests for the cluster's architecture (`--target-arch`/`-TargetArch`), apply, and verify all existing runtimes, provider auth, GitHub auth, SSH host identity (including legacy `sshd_host_*_key` filenames) and `authorized_keys`, global Git identity + `alias.bot` + credential helpers, repositories, task history, and adopted Codebelt skills (`soveraign-sync-skills verify`, preserving third-party skills) work without reauthentication or data loss.
8. **Durable Kubernetes kill switch:** Confirm `kubectl -n <namespace> scale deployment/<instance> --replicas=0` stops the instance durably (unlike deleting a Pod alone) and `kubectl -n <namespace> scale deployment/<instance> --replicas=1` resumes with persistent state intact.

## Test 8: Docker Desktop on Windows (AMD64 Linux Containers) Deployment Parity

Perform this acceptance test on Windows running Docker Desktop (Linux containers mode, `linux/amd64`):

1. **Standalone release assets & named volumes:** Download `compose.yml`, `compose.ssh.yml`, and `agent.env.example` for `v0.1.1` (no repository clone required). Copy `agent.env.example` to `.env`, set a unique `SOVERAIGN_INSTANCE_NAME`, set both `SOVERAIGN_GIT_USER_NAME` and `SOVERAIGN_GIT_USER_EMAIL`, add your workstation SSH public key (`*.pub`) to `SOVERAIGN_SSH_AUTHORIZED_KEYS`, and keep `SOVERAIGN_SSH_BIND_ADDRESS=127.0.0.1` (or a private LAN / host Tailscale IP). Start with `docker compose -f compose.yml -f compose.ssh.yml --env-file .env up -d`.
2. **Linux-native semantics & parity checks:** Confirm Docker named volumes (`<instance>_soveraign_home`, `<instance>_soveraign_workspace`, `<instance>_soveraign_cache`) are attached, `uname -m` is `x86_64`, `~/.config/soveraign/ssh/host_keys` private key is `0600 root:root`, `soveraign-sync-skills verify` passes with working runtime symlinks, and both `git commit` and `git bot commit` attribute commits cleanly without manual Git configuration.
3. **Authenticated SSH & remote IDE from Windows:** Using Windows `ssh`, `sftp`, and Orca via `%USERPROFILE%\.ssh\config`, verify host fingerprint matching, non-interactive command execution (`PATH`, `dotnet`, `pwsh`), interactive PTY terminal, SFTP round-trip, and TCP port forwarding.
4. **Container replacement & recovery:** Run `docker compose -f compose.yml -f compose.ssh.yml --env-file .env up -d --force-recreate`. Confirm active SSH sessions close cleanly, new SSH connections succeed immediately with the identical host key fingerprint, and installed runtimes, auth state, Git identity + `alias.bot`, Codebelt skills, and `/workspace` repositories all survive replacement.
