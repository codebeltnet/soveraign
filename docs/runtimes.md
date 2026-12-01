# Agent Runtimes

Soveraign supports official AI coding agent CLIs while strictly respecting vendor licensing, redistribution boundaries, and authentication rules.

## 1. Runtime Support Matrix

Every runtime below has been evaluated for official distribution channels, native `linux/amd64` and `linux/arm64` compatibility, and redistribution terms:

| Runtime | Command | Official Distribution | License / Terms | Native `amd64` | Native `arm64` | Packaging in Soveraign |
|---|---|---|---|---|---|---|
| **OpenAI Codex CLI** | `codex` | `@openai/codex` (npm) | Apache-2.0 | Yes | Yes | **Pre-installed** in image |
| **OpenCode** | `opencode` | `opencode-ai` (npm) | MIT | Yes | Yes | **Pre-installed** in image |
| **GitHub Copilot CLI** | `copilot` | `@github/copilot` (npm) | GitHub Copilot CLI License (permits unmodified redistribution with license notice retained) | Yes | Yes | **Pre-installed** in image |
| **Freebuff** | `freebuff` | `freebuff` (npm) | MIT (launcher downloads checksum-verified native platform binary on first run) | Yes | Yes | **Pre-installed** in image |
| **Anthropic Claude Code** | `claude` | `@anthropic-ai/claude-code` (npm) / `claude.ai/install.sh` | Proprietary (All Rights Reserved; Commercial Terms) | Yes | Yes | **Post-deployment** (`soveraign-install-runtime claude`) |
| **Google Antigravity CLI** | `agy` | `https://antigravity.google/cli/install.sh` | Proprietary closed-source | Yes | Yes | **Post-deployment** (`soveraign-install-runtime antigravity`) |

### Why Claude Code and Google Antigravity CLI Are Post-Deployment

Soveraign verifies redistribution rights before bundling any third-party software in a distributable OCI image:

- **Anthropic Claude Code** is licensed as *All Rights Reserved* under Anthropic's Commercial Terms and prohibits unauthorized redistribution of pre-bundled binaries in container registries.
- **Google Antigravity CLI (`agy`)** distributes proprietary closed-source binaries without general redistribution rights for third-party images.

Instead of disguising this with an unofficial wrapper or violating license terms, Soveraign provides `soveraign-install-runtime` inside the image. It invokes each vendor's official installer and installs strictly into the agent's persistent home directory (`~/.local/npm-global` or `~/.local/bin`), so post-deployment runtimes survive container upgrades and replacements.

```bash
# Inspect post-deployment runtime status
soveraign-install-runtime list

# Install Anthropic Claude Code into persistent ~/.local/npm-global
soveraign-install-runtime claude

# Install Google Antigravity CLI (agy) into persistent ~/.local/bin
soveraign-install-runtime antigravity
```

## 2. Authentication and Compliance Rules

Soveraign enforces the following non-negotiable authentication boundaries:

- **Interactive post-deployment authentication:** Agents are authenticated interactively inside their persistent container instance after deployment (or configured with dedicated API credentials scoped to the agent).
- **No credential extraction or proxying:** Soveraign never extracts, proxies, repurposes, or redistributes provider OAuth tokens.
- **No circumvention mechanisms:** Soveraign does not implement account rotation, quota aggregation, or unauthorized wrappers around subscription-backed runtimes.
- **Provider terms:** Supervisors are responsible for ensuring that the account or subscription used by an agent permits the intended workflow under the provider's terms of service.
- **Custom provider endpoints:** Standard environment variables and runtime-native configuration files (for example `OPENAI_BASE_URL`, `ANTHROPIC_BASE_URL`, OpenCode provider config, or Azure/Bedrock/Vertex integrations where officially supported by the runtime) work unmodified.

## 3. Standards Compatibility (`AGENTS.md`, Agent Skills, MCP)

Soveraign preserves unmodified native behavior for open and runtime-specific agent standards:

- **`AGENTS.md` / `CLAUDE.md`:** Read directly from repositories in `/workspace` and optional user-level configuration in `/home/agent`.
- **Agent Skills:** Persistent `/home/agent/.agent/skills` plus each runtime's native skill discovery paths (e.g., `~/.agents/skills`, `~/.codex/skills`, `~/.claude/skills`, `~/.gemini/skills`, repository `.agents/skills`).
- **Model Context Protocol (MCP):** Persistent `/home/agent/.agent/mcp` plus runtime-native MCP configuration files stored in `/home/agent`.
- **Runtime configuration & conversation history:** Stored in `/home/agent` (persistent volume), surviving container replacement without touching the immutable OCI image.

## 4. Runtime-Specific Notes and Limitations

- **Headless OAuth login:** Because the image intentionally omits a graphical desktop environment and browser, interactive OAuth flows use device codes, terminal login URLs, or SSH port forwarding from the supervisor's workstation.
- **Freebuff first launch:** The `freebuff` npm package is a lightweight MIT-licensed launcher that downloads and SHA-256-verifies its native `linux-x64` or `linux-arm64` runtime binary on first interactive execution; outbound HTTPS access is required on first run, and the downloaded binary persists under `/home/agent`.
- **GitHub Copilot CLI attribution:** `@github/copilot` is redistributed unmodified in `/usr/local/lib/node_modules/@github/copilot` with its original `LICENSE.md` and copyright notices intact. Usage requires an active, authorized GitHub Copilot entitlement.
- **Architectural verification:** Automated CI smoke tests verify pre-installed runtime CLI interfaces natively on both `linux/amd64` and `linux/arm64` without real subscription credentials or billable inference. Interactive authentication and live tasks are verified using [docs/manual-acceptance.md](manual-acceptance.md).
