# Public Compatibility Surface and Versioning Contract

Soveraign adheres to [Semantic Versioning 2.0.0](https://semver.org/spec/v2.0.0.html). Semantic Versioning is treated as an explicit compatibility contract for operators running Soveraign deployments, not merely a numbering convention.

## 1. Version Calculation

- **Tooling:** Standalone `minver-cli` pinned in `.config/dotnet-tools.json` (no placeholder `.csproj` files).
- **Source of truth:** Annotated or lightweight Git tags with the `v` prefix (for example, `v0.1.0`, `v1.0.0`). Release tags must equal `v` plus the MinVer-calculated version (enforced by `release.yml`).
- **Command:** `pwsh -NoProfile -File ./scripts/Get-SoveraignVersion.ps1`
- **CI requirement:** Workflows check out full Git history and tags (`fetch-depth: 0`, `fetch-tags: true`) so version calculation is deterministic.

## 2. Public Compatibility Surface

The following interfaces constitute Soveraign's public compatibility surface. Incompatible changes to any item below require a **Major** release (or documented pre-`1.0.0` migration notes while in `0.x`) and explicit migration instructions in [CHANGELOG.md](../CHANGELOG.md).

### 2.1 Container Identity, Autonomy, and User Contract

| Surface | Contract |
|---|---|
| Base OS family | Ubuntu 26.04 LTS (`glibc`), native `linux/amd64` and `linux/arm64` |
| Runtime user | Dedicated non-root user `agent`, UID `1000`, GID `1000` |
| In-container elevation | Passwordless `sudo` configured via `/etc/sudoers.d/agent` (`privileged: false`, standard Docker confinement) |
| Home directory | `/home/agent` |
| Default workspace | `/workspace` |
| Init / Entrypoint | `/usr/bin/tini -- /usr/local/bin/soveraign-entrypoint` (single PID 1 init strategy; `docker/compose.yaml` omits redundant `init: true`) |
| Default command | `sleep infinity` |
| Locale & terminal | `LANG=en_US.UTF-8`, `LC_ALL=en_US.UTF-8`, `TERM=xterm-256color`, `COLORTERM=truecolor` |

### 2.2 Persistent-State Layout

| Path | Ownership | Purpose | Persistence Scope |
|---|---|---|---|
| `/home/agent` | `1000:1000` | Agent home directory, runtime auth, runtime attribution configs & global instruction files, conversation history, skills, MCP config, shell customizations | Instance-scoped persistent volume (`<instance>_soveraign_home`) |
| `/home/agent/.local/bin` | `1000:1000` | User-installed native binaries (including `claude`, `agy`, `copilot`) | Persists across container replacement |
| `/home/agent/.local/npm-global` | `1000:1000` | User-level global npm packages (`NPM_CONFIG_PREFIX`, including `codex`, `opencode`, `freebuff`) | Persists across container replacement |
| `/home/agent/.agent/skills` | `1000:1000` | Operator-managed Agent Skills directory | Persists across container replacement |
| `/home/agent/.agents/skills` | `1000:1000` | Canonical global `skills` CLI directory (Codebelt Agentic maintained skills + operator global skills) | Persists across container replacement |
| `/home/agent/.agent/mcp` | `1000:1000` | MCP configuration directory | Persists across container replacement |
| `/home/agent/.config/soveraign/` | `1000:1000` | Entrypoint-managed `identity.env`, `git-identity.env` (managed Git identity reconciliation state), `skills-state.json`, and optional `ssh/host_keys/` (`0600 root:root` private keys, `0644` public keys) | Persists across container replacement (`identity.env` and `~/.gitconfig` identity/alias reconciled on startup) |
| `/home/agent/.cache` | `1000:1000` | Package and build caches | Instance-scoped persistent cache volume (`<instance>_soveraign_cache`) |
| `/workspace` | `1000:1000` | Repositories, Git worktrees, and active development workspaces | Instance-scoped persistent volume (`<instance>_soveraign_workspace`) |
| `/etc/soveraign/identity` | Read-only mount | Optional shared declarative identity/personality configuration | Operator-managed read-only mount |
| System paths outside volumes (`/etc`, `/usr`, `/var`) | `root:root` | OS packages and system configuration modified via `sudo` | Survives ordinary restarts; **non-persistent** across container replacement |

Skeleton defaults in `/etc/soveraign/skel` (`.bashrc`, `.bash_profile`, `.tmux.conf`, `.config/starship.toml`, `.config/powershell/Microsoft.PowerShell_profile.ps1`) are seeded **only when absent** and never overwrite operator or agent customizations.

### 2.3 Documented Environment Variables

| Variable | Default | Description |
|---|---|---|
| `SOVERAIGN_INSTANCE_NAME` | `soveraign-agent` | Unique lowercase instance identifier (`[a-z0-9][a-z0-9_-]*`); scopes the Compose project name (unless `COMPOSE_PROJECT_NAME` is set), container name, hostname, network, and named volumes. |
| `COMPOSE_PROJECT_NAME` | Value of `SOVERAIGN_INSTANCE_NAME` | Optional explicit Docker Compose project name override for scoping named volumes and networks. |
| `SOVERAIGN_CONTAINER_NAME` | Value of `SOVERAIGN_INSTANCE_NAME` | Optional explicit Docker container name override. |
| `SOVERAIGN_AGENT_NAME` | `agent` | Logical identifier for the agent (exported and displayed in prompt/`tmux`). |
| `SOVERAIGN_AGENT_DISPLAY_NAME` | Value of `SOVERAIGN_AGENT_NAME` | Human-readable display name for the agent. |
| `SOVERAIGN_GIT_USER_NAME` | *(unset)* | Digital colleague Git `user.name` (must be paired with `SOVERAIGN_GIT_USER_EMAIL`). Reconciles global `user.name`, `user.email`, and `alias.bot` (`git bot commit`) directly in `~/.gitconfig`, preserves unrelated settings, and fails fast on conflicts. |
| `SOVERAIGN_GIT_USER_EMAIL` | *(unset)* | Digital colleague Git `user.email` (must be paired with `SOVERAIGN_GIT_USER_NAME`). Never set to the human operator's identity automatically. |
| `SOVERAIGN_WORKSPACE_DIR` | `/workspace` | Working directory path initialized by entrypoint. |
| `SOVERAIGN_PERSONALITY_DIR` | `/etc/soveraign/identity` | Path to optional read-only shared declarative identity/personality files. |
| `DOCKER_HOST` | *(unset)* | Optional explicit endpoint for an isolated external rootless or remote Docker engine. |
| `SOVERAIGN_SSH_ENABLED` | `false` | Optional native OpenSSH Server toggle (`true` / `false`). Disabled by default. |
| `SOVERAIGN_SSH_PORT` | `2222` | Listen port for optional OpenSSH Server inside the container when enabled (`1`-`65535`). |
| `SOVERAIGN_SSH_LISTEN_ADDRESS` | `127.0.0.1` | Listen address for optional OpenSSH Server inside the container (defaults to loopback; set explicitly to `0.0.0.0` only for private Kubernetes Services or host-bound Docker Compose SSH). |
| `SOVERAIGN_SSH_BIND_ADDRESS` | `127.0.0.1` | Docker Compose (`compose.ssh.yml`) host interface IP to bind published SSH on (loopback default; configurable to a private LAN or host VPN IP). |
| `SOVERAIGN_SSH_HOST_PORT` | Value of `SOVERAIGN_SSH_PORT` (`2222`) | Docker Compose (`compose.ssh.yml`) published host TCP port for SSH (enables multiple instances on distinct host ports). |
| `SOVERAIGN_SSH_AUTHORIZED_KEYS` | *(unset)* | Optional newline-separated OpenSSH public keys merged safely into `~/.ssh/authorized_keys` inside managed markers. Never supply private keys. |
| `SOVERAIGN_SSH_AUTHORIZED_KEYS_FILE` | *(unset)* | Optional path to a readable file of OpenSSH public keys merged safely into `~/.ssh/authorized_keys`. |
| `SOVERAIGN_SSH_HOST_KEY_DIR` | `/home/agent/.config/soveraign/ssh/host_keys` | Persistent directory storing instance SSH host keys (`0600 root:root` private keys, `0644` public keys). |
| `SOVERAIGN_CODEBELT_SKILLS_ENABLED` | `true` | Enables default Codebelt Agentic skills provisioning and reconciliation; set `false` to opt out. |
| `SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS` | `86400` | Automatic Codebelt skills refresh interval in seconds (default 24 hours; `0` disables automatic interval refresh). |
| `SOVERAIGN_SKILLS_REPO` | `https://github.com/codebeltnet/agentic` | Authoritative upstream Git repository URL for Codebelt Agentic skills. |
| `SOVERAIGN_SKILLS_REF` | `main` | Upstream Git branch/ref tracked by `soveraign-sync-skills`. |
| `TZ` | `UTC` | Container timezone. |

### 2.4 Operational Commands

- `/usr/local/bin/soveraign-entrypoint` — Non-root startup initializer invoked by `tini` (zero vendor runtime downloads; reconciles existing skills offline without contacting GitHub; optionally launches OpenSSH Server in foreground when `SOVERAIGN_SSH_ENABLED=true`).
- `/usr/local/bin/soveraign-install-runtime <list|codex|claude|antigravity|opencode|copilot|freebuff|update|all>` — Official post-deployment installer and updater for supported agent runtimes into persistent `~/.local`, also applying and reconciling identity-first attribution settings, global instructions, and Codebelt skills links safely and idempotently under persistent `/home/agent`.
- `/usr/local/bin/soveraign-sync-skills <status|sync|refresh|reconcile|verify>` — Deterministic provisioning, offline runtime reconciliation, complete tree integrity verification, and bounded refresh for maintained Codebelt Agentic skills.
- `docker/compose.yaml` (and version-aligned standalone GitHub Release assets `compose.yml`, `compose.ssh.yml`, `agent.env.example`) — Reference instance-scoped Compose deployment definition (`privileged: false`, named volumes by default for Linux-native filesystem semantics including Docker Desktop on Windows, zero exposed ports by default), with optional configurable private SSH override `examples/compose.ssh.yml`.
- `kubernetes/` (`configmap.yml`, `local-storage.yml`, `soveraign.yml`, `ssh-service.yml`, `ssh-service-tailscale.yml`, `render-manifests.ps1`, `render-manifests.sh`) — Ordinary declarative Kubernetes deployment manifests, optional private SSH Services, and validation/rendering helpers published as version-aligned GitHub Release assets.

## 3. OCI Image Tagging Policy

Following Codebelt container conventions (full lifecycle in [docs/release.md](release.md)):

- **Registry:** Published publicly to Docker Hub only: `docker.io/codebeltnet/soveraign`.
- **Semantic version tags:** Every stable release publishes `MAJOR`, `MAJOR.MINOR`, and `MAJOR.MINOR.PATCH` (for example, `v0.1.0` → `0`, `0.1`, `0.1.0`). All three reference the same verified multi-architecture OCI index (`linux/amd64` + `linux/arm64`).
- **Immutability and floating tags:** Exact version tags are immutable. `MAJOR.MINOR` and `MAJOR` float forward within their range and are never regressed by recovering an older release.
- **Prerelease isolation:** Prerelease versions (for example, `0.2.0-rc.1`) publish only their complete version and **never** update floating tags.
- **No `:latest` tag:** Soveraign never generates or publishes `:latest`, and never uses commit hashes, run identifiers, timestamps, or digests as version tags.
- **Deliberate upgrades:** Pin deployments to an exact version (`0.1.0`) or an immutable digest (`0.1.0@sha256:...`). Floating tags are a convenience for discovery. Compose never replaces a running container unless the operator explicitly pulls and recreates it.

## 4. Breaking Changes and Migrations

- **Patch releases (`x.y.Z`):** Security updates, bug fixes, and non-breaking patch/minor tool updates that preserve all documented interfaces and SDK major channels.
- **Minor releases (`x.Y.0`):** Backward-compatible additions such as new tools, optional environment variables, additional supported runtimes in `soveraign-install-runtime`, or additional SDK channels.
- **Major releases (`X.0.0`):** Incompatible changes to UID/GID, persistent directory layout, documented environment variables, base OS LTS major upgrades, or removal of deprecated SDK channels or commands. Always accompanied by explicit migration steps in `CHANGELOG.md`.
