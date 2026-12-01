# Soveraign

*Sovereign by design.*

**Your agents. Your infrastructure. Your rules.**

Soveraign is a sovereign, self-hosted, identity-first foundation for persistent digital colleagues. It provides a disciplined, portable, containerized Linux development environment in which existing and future AI coding agents operate with independent identities, explicitly shared resources, transparent responsibilities, and human supervision.

## What Soveraign Is — and Is Not

Soveraign provides the **operating environment** for persistent digital colleagues:

- **Infrastructure ownership:** Self-hosted execution, declarative configuration, and persistent state controlled by the human supervisor.
- **Independent identity:** Agents are onboarded with their own accounts, credentials, Git identity, and persistent workspaces rather than inheriting the supervisor's accounts.
- **Provider independence:** Works with official agent CLIs and user-managed API keys or subscriptions without mandatory gateways, proxies, or commercial orchestration platforms.
- **Engineering discipline:** Native `linux/amd64` and `linux/arm64` execution on Ubuntu 26.04 LTS, standalone MinVer semantic versioning, build-once OCI promotion, and reproducible verification.

Soveraign is **not** another AI coding agent, LLM gateway, IDE, identity provider, web dashboard, or distributed orchestration framework.

## Initial Release Capabilities

- **Linux foundation:** Single curated Ubuntu 26.04 LTS (`ubuntu:26.04`) image supporting native `linux/amd64` and `linux/arm64`, running as dedicated non-root user `agent` (`1000:1000`) with `tini` signal handling and `en_US.UTF-8` locale.
- **Primary development stack:** .NET 10 LTS SDK, .NET 11 STS SDK, and PowerShell 7.
- **Complementary stacks:** Node.js LTS & npm, Python 3, `uv`, Go, and C/C++ build tooling (`build-essential`, `cmake`, `ninja`).
- **Developer & infrastructure CLI tooling:** `git`, `gh`, `ssh`, `tmux`, `curl`, `wget`, `jq`, `yq`, `rg`, `fd`, `fzf`, `bat`, `eza`, `nvim`, `lazygit`, `btop`, `starship`, `docker` CLI + `buildx` + `compose`, `kubectl`, and `helm`.
- **Official agent runtimes:**
  - Pre-installed (permissively licensed / redistributable): `codex` (OpenAI Codex CLI), `opencode` (OpenCode), `copilot` (GitHub Copilot CLI), and `freebuff` (Freebuff).
  - Post-deployment official installer (`soveraign-install-runtime`): `claude` (Anthropic Claude Code) and `agy` (Google Antigravity CLI), installed into persistent `~/.local` to respect proprietary redistribution terms.
- **Simple remote operations:** Ordinary SSH to the host, `docker exec` into the container, persistent `tmux` sessions, and manual agent execution — no publicly exposed container ports.

## Quick Start

### 1. Configure Agent Identity (Outside Version Control)

Copy [examples/agent.env.example](examples/agent.env.example) to a private `.env` file on your host and customize the agent's identity without rebuilding the image:

```bash
cp examples/agent.env.example .env
# Edit .env with your agent's name, instance label, and Git identity
```

### 2. Start the Container with Persistent Volumes

```bash
docker compose -f docker/compose.yaml --env-file .env up -d
```

### 3. Connect and Launch a Persistent `tmux` Session

```bash
docker exec -it soveraign-agent bash
tmux new-session -A -s work
```

Inside `tmux`, authenticate your chosen official runtime (`codex`, `opencode`, `copilot`, `freebuff`, or install `claude` / `antigravity` via `soveraign-install-runtime`) and start working. Detach with `Ctrl+b d`; work continues independently of your workstation.

### 4. Local Build and Automated Verification

```powershell
# Calculate semantic version via standalone minver-cli
pwsh -NoProfile -File ./scripts/Get-SoveraignVersion.ps1

# Run unit and contract tests
pwsh -NoProfile -Command "Invoke-Pester ./tests/Soveraign.Tests.ps1 -Output Detailed"

# Build natively for the current host architecture and load into Docker
pwsh -NoProfile -File ./scripts/Build-SoveraignImage.ps1 -Load -PassThru

# Run native container smoke tests
pwsh -NoProfile -File ./scripts/Test-SoveraignContainer.ps1 -ImageTag ghcr.io/codebeltnet/soveraign:<version>
```

## Documentation

| Document | Scope |
|---|---|
| [Architecture & Principles](docs/architecture.md) | Foundational principles, ubiquitous language, independent agent identity model, and ADRs |
| [Public Compatibility Contract](docs/compatibility.md) | SemVer compatibility surface, environment variables, persistent layout, and upgrade policy |
| [Agent Runtimes](docs/runtimes.md) | Supported CLIs, licensing/redistribution findings, installation, authentication, and standards |
| [Operations & Persistence](docs/operations.md) | SSH/tmux access, process vs container survival, persistence, backup/restore, and upgrades |
| [Security Model](docs/security.md) | Deny-by-default boundaries, Docker daemon access, residual risks, and provider data residency |
| [Manual Acceptance Tests](docs/manual-acceptance.md) | Interactive authentication, agent task verification, and external Docker engine checks |
| [Roadmap & Non-Goals](docs/roadmap.md) | Native Windows VM strategy, future integrations, and explicitly out-of-scope features |
| [Security Policy](SECURITY.md) | Vulnerability reporting and security boundaries |
| [Changelog](CHANGELOG.md) | Keep a Changelog release history |

## License

MIT License — see [LICENSE](LICENSE). Third-party software and agent runtimes remain governed by their respective upstream licenses; see [docs/runtimes.md](docs/runtimes.md).
