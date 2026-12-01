# Agent Runtimes, Provider Authentication, and Delegation

Soveraign separates the distribution of the reusable engineering environment from the distribution of official AI agent runtimes. No AI agent CLI is baked into the OCI image; every supported runtime is provisioned explicitly post-deployment from its official upstream distribution channel into persistent user-controlled directories under `/home/agent/.local`.

## 1. Supported Official Runtimes

All six supported runtimes are verified for native `linux/amd64` and `linux/arm64` support and installed independently via `soveraign-install-runtime`:

| Runtime | Command | Official Upstream Channel | License / Redistribution Notes | Persistent Install Location | Native `amd64` & `arm64` |
|---|---|---|---|---|---|
| **OpenAI Codex CLI** | `codex` | `npm:@openai/codex` ([github.com/openai/codex](https://github.com/openai/codex)) | Apache-2.0 (CLI source); model usage governed by OpenAI terms | `~/.local/npm-global/bin/codex` | Yes |
| **Anthropic Claude Code** | `claude` | Official native installer (`https://claude.ai/install.sh`); npm package `@anthropic-ai/claude-code` is deprecated upstream | Proprietary (All Rights Reserved; Anthropic Consumer / Commercial Terms) | `~/.local/bin/claude` | Yes |
| **Google Antigravity CLI** | `agy` | Official native installer (`https://antigravity.google/cli/install.sh`) | Proprietary closed-source (Google Antigravity Terms) | `~/.local/bin/agy` | Yes |
| **OpenCode** | `opencode` | `npm:@opencode/cli` ([github.com/anomalyco/opencode](https://github.com/anomalyco/opencode)) | MIT | `~/.local/npm-global/bin/opencode` | Yes |
| **GitHub Copilot CLI** | `copilot` | Official native installer (`https://gh.io/copilot-install`, SHA-256 verified release tarball) | Proprietary (GitHub Copilot CLI License; requires entitled GitHub Copilot subscription) | `~/.local/bin/copilot` | Yes |
| **Freebuff** | `freebuff` | `npm:freebuff` | MIT (launcher downloads checksum-verified native platform binary on first run) | `~/.local/npm-global/bin/freebuff` | Yes |

### Why All Agent Runtimes Are Provisioned Post-Deployment

Soveraign intentionally excludes all AI agent runtimes from `docker/Dockerfile` — including open-source and permissively licensed CLIs:

- **Clean legal and licensing boundary:** Avoids bundling proprietary or conditional-redistribution binaries inside distributable OCI images.
- **Independent lifecycle:** Agent CLIs ship updates far more frequently than base OS and SDK images. Post-deployment installation lets operators install only the runtimes they choose and update each runtime independently without rebuilding or redeploying the OCI image.
- **Zero startup network dependency:** Ordinary container startup never contacts vendor registries or download endpoints.
- **Persistence across container replacement:** All runtimes install under `/home/agent/.local`, which resides on the instance's persistent home volume (`<instance>_soveraign_home`).

## 2. Installing and Updating Runtimes

Run `soveraign-install-runtime` inside the container as the `agent` user (never with `sudo`):

```bash
# Inspect supported runtimes, official channels, and installation status
soveraign-install-runtime list

# Install one or more selected runtimes independently
soveraign-install-runtime codex
soveraign-install-runtime claude antigravity

# Update a specific runtime, all currently installed runtimes, or all supported runtimes
soveraign-install-runtime update codex
soveraign-install-runtime update installed
soveraign-install-runtime all
```

Operational guarantees:

- **Native architecture verification:** Rejects unsupported architectures rather than falling back to emulation.
- **Explicit failure reporting:** Fails with a non-zero exit code and clear diagnostics if an upstream download or package installation fails.
- **Executable resolution verification:** Verifies that each installed binary resolves on `PATH`, is executable, and resides under persistent `${HOME}` (`/home/agent`).
- **No mandatory installation:** Installing one runtime never forces installation of others.
- **No unofficial binaries or wrappers:** Every command invokes the unmodified official upstream distribution channel.

## 3. Provider Authentication, Subscription Ownership, and Delegation

An agent's **operational identity** and its **AI subscription owner** are separate concepts:

- **Operational identity** belongs to the digital colleague: container user (`agent`), Git author/committer identity, mailbox, scoped GitHub machine user or App, SSH keys, and explicitly granted external resources.
- **AI subscription ownership** belongs to the authorized human operator (or organization) paying for inference under the applicable provider agreement.

Where permitted by applicable provider terms, an operator may authenticate supported official AI runtimes inside a Soveraign instance using their own authorized subscription — or use explicitly configured API keys when commercial/metered billing is preferred or required.

Our intended personal deployment profile is modest: roughly **two to five concurrent engineering jobs**, assigned manually by the operator or delegated by another agent acting on behalf of the operator. This is an operational target, not a provider-guaranteed concurrency allowance.

### Review of Current Official Provider Documentation

The following analysis summarizes current official provider documentation as reviewed for v0.1.0:

- Google Antigravity Terms: <https://antigravity.google/terms/>
- Anthropic Claude Code Legal & Compliance: <https://code.claude.com/docs/en/legal-and-compliance>
- Anthropic Claude Code Headless / Programmatic Usage: <https://code.claude.com/docs/en/headless>
- Anthropic Consumer Terms: <https://www.anthropic.com/legal/consumer-terms>
- OpenAI Codex CLI: <https://github.com/openai/codex>

#### A. Documented Permissions

- **Google Antigravity (`agy`):** Official updated terms explicitly permit running the unmodified Antigravity harness through supported interfaces, including headless CLI invocation (`agy -p`) and invoking the official unmodified Antigravity harness as a tool or subagent from another harness, as well as extending it via MCP servers, skills, rules, hooks, and plugins. Policy violations are scoped to Antigravity/Gemini CLI access rather than terminating the broader Google Account.
- **Anthropic Claude Code (`claude`):** Official documentation supports headless/programmatic execution (`claude -p` / `--print` and the Claude Agent SDK) using the unmodified official Claude Code binary, and documents authenticating via individual Claude subscriptions (Pro, Max, Team, Enterprise) or explicit API / Bedrock / Vertex credentials. Anthropic's legal and compliance rules explicitly require unmodified binaries, intact built-in authentication, and direct user billing without reselling or intermediation.
- **OpenAI Codex (`codex`):** Official documentation supports authenticating the unmodified `codex` CLI either via interactive ChatGPT account OAuth sign-in (for eligible Plus, Pro, or Team plans) or via explicit OpenAI API keys.
- **GitHub Copilot CLI (`copilot`):** Official documentation supports authenticating the unmodified `copilot` CLI against an entitled GitHub Copilot subscription (Free, Pro, Business, or Enterprise).

#### B. Reasonable Interpretations (Personal Operator Deployment)

- Running unmodified official CLIs inside self-hosted, operator-owned Soveraign containers for the operator's own engineering work — typically 2–5 concurrent jobs initiated manually or delegated on the operator's behalf — aligns with documented official harness usage when each instance uses native login and stays within published rate limits.
- Invoking `agy` or `claude -p` as a tool/subagent from another official harness acting on behalf of the same authorized operator respects unmodified-harness rules when no OAuth credentials are extracted, proxied, or repurposed outside the official binary.
- Keeping authentication state strictly per-instance (isolated `/home/agent` volumes) prevents corrupted refresh tokens and makes usage attributable per workspace.

#### C. Unresolved Questions and Compliance Caveats

Operators must evaluate the following unresolved or jurisdiction-dependent questions before relying on consumer subscriptions:

1. **Regional consumer terms and commercial use:** Under Anthropic's Consumer Terms (and similar consumer agreements), users in certain jurisdictions — notably the **EU, EEA, and Switzerland** — may face explicit restrictions against using consumer plans for commercial or business purposes, whereas Commercial Terms (Team, Enterprise, or Console API) are intended for business work and provide different data-handling and legal protections.
2. **Personal vs. unattended/commercial automation:** Providers distinguish interactive or light personal programmatic usage from high-volume, always-on, or commercial backend automation. Workloads that grow beyond modest personal usage should transition to explicit commercial or metered API credentials under Commercial Terms.
3. **Concurrency and anti-abuse heuristics:** Consumer plans do not publish guaranteed multi-instance concurrency quotas. Running parallel sessions across multiple containers or accounts can trigger automated rate-limiting or anti-abuse detection (for example, Google Antigravity anti-abuse enforcement against multi-account pooling/rotation on the same host). Treat 2–5 concurrent jobs as a modest target and reduce concurrency if provider rate limits are encountered.
4. **Policy evolution:** Provider subscription terms, headless allowances, and metering policies change over time. Operators remain responsible for reviewing current terms for their jurisdiction and account tier.

### Non-Negotiable Authentication Boundaries

Soveraign enforces and documents the following strict boundaries:

- **Native provider authentication only:** Authenticate each runtime through its supported official mechanism inside the persistent instance.
- **Official, unmodified harnesses:** Never modify runtime binaries or interpose custom inference proxies/shims.
- **Independent authentication state per instance:** Each instance has its own isolated `/home/agent` volume; never share writable auth state across running containers.
- **No OAuth extraction or repurposing:** Never extract consumer OAuth tokens for use in unofficial inference clients or external harnesses.
- **No unauthorized subscription sharing:** Never share, pool, or resell individual subscriptions across unauthorized users.
- **No quota circumvention:** Never implement account rotation, multi-account pooling, or rate-limit bypasses.
- **No unexpected metered fallback or automatic paid overages:** Do not silently inject metered API keys (such as `OPENAI_API_KEY` or `ANTHROPIC_API_KEY`) into instances intended to operate strictly on fixed subscription limits unless you explicitly intend metered API billing.
- **No authentication brokers or cross-provider orchestration in v0.1.0:** Keep authentication direct and per-runtime.

## 4. Standards Compatibility (`AGENTS.md`, Agent Skills, MCP)

Soveraign preserves unmodified native behavior for open and runtime-specific standards:

- **`AGENTS.md` / `CLAUDE.md`:** Read directly from repositories in `/workspace` and optional user configuration in `/home/agent`.
- **Agent Skills:** Persistent `/home/agent/.agent/skills` plus each runtime's native skill discovery paths (e.g., `~/.agents/skills`, `~/.codex/skills`, `~/.claude/skills`, `~/.gemini/skills`, repository `.agents/skills`).
- **Model Context Protocol (MCP):** Persistent `/home/agent/.agent/mcp` plus runtime-native MCP configuration stored in `/home/agent`.
- **Runtime configuration & conversation history:** Stored inside the instance's persistent `/home/agent` volume, surviving container replacement without touching the immutable OCI image.

## 5. Runtime-Specific Notes

- **Headless OAuth login:** Because the image intentionally omits a graphical desktop and browser, interactive OAuth flows use device codes, terminal login URLs, or SSH local port forwarding from the operator's workstation (for example, `ssh -L 1455:localhost:1455 operator@host` for loopback OAuth callbacks).
- **Freebuff first launch:** The `freebuff` npm package is a lightweight MIT launcher that downloads and SHA-256-verifies its native `linux-x64` or `linux-arm64` binary on first interactive run; outbound HTTPS access is required on first execution, and the downloaded binary persists under `/home/agent`.
- **Automated vs. manual testing:** Automated CI tests verify runtime exclusion from the base image, `soveraign-install-runtime` behavior, and executable resolution/persistence without requiring consumer credentials or billable inference. Interactive authentication and live tasks are verified via [docs/manual-acceptance.md](manual-acceptance.md).
