# Agent Runtimes, Provider Authentication, and Delegation

Soveraign separates the distribution of the reusable engineering environment from the distribution of official AI agent runtimes. No AI agent CLI is baked into the OCI image; every supported runtime is provisioned explicitly post-deployment from its official upstream distribution channel into persistent user-controlled directories under `/home/agent/.local`.

## 1. Supported Official Runtimes

All six supported official runtimes install independently via `soveraign-install-runtime` into persistent directories under `/home/agent/.local`. Our primary operational runtimes are **Codex**, **Claude Code**, and **Antigravity**.

| Runtime | Priority | Command | Official Upstream Channel | License / Redistribution Notes | Persistent Install Location | Automated Native CI (`amd64` & `arm64`) | Live Auth & Inference |
|---|---|---|---|---|---|---|---|
| **OpenAI Codex CLI** | Primary | `codex` | `npm:@openai/codex` ([github.com/openai/codex](https://github.com/openai/codex)) | Apache-2.0 (CLI source); model usage governed by OpenAI terms | `~/.local/npm-global/bin/codex` | Install, update, `--version`, `login --help`, post-replacement execution | Manual acceptance |
| **Anthropic Claude Code** | Primary | `claude` | Official native installer (`https://claude.ai/install.sh`); npm package `@anthropic-ai/claude-code` is deprecated upstream | Proprietary (All Rights Reserved; Anthropic Consumer / Commercial Terms) | `~/.local/bin/claude` | Install, update, `--version`, `auth --help`, post-replacement execution | Manual acceptance |
| **Google Antigravity CLI** | Primary | `agy` | Official native installer (`https://antigravity.google/cli/install.sh`) and built-in `agy update` | Proprietary closed-source (Google Antigravity Terms) | `~/.local/bin/agy` | Install, update, `--version`, `--help`, post-replacement execution | Manual acceptance |
| **OpenCode** | Secondary | `opencode` | `npm:@opencode/cli` ([github.com/anomalyco/opencode](https://github.com/anomalyco/opencode)) | MIT | `~/.local/npm-global/bin/opencode` | Install, update, `--version`, post-replacement execution | Manual acceptance |
| **GitHub Copilot CLI** | Secondary | `copilot` | Official native installer (`https://gh.io/copilot-install`, SHA-256 verified release tarball) | Proprietary (GitHub Copilot CLI License; requires entitled GitHub Copilot subscription) | `~/.local/bin/copilot` | Install, update, `--version`, post-replacement execution | Manual acceptance |
| **Freebuff** | Secondary | `freebuff` | `npm:freebuff` | MIT (launcher downloads checksum-verified native platform binary on first run) | `~/.local/npm-global/bin/freebuff` | Install, update, first-run native download + `--version`, post-replacement execution | Manual acceptance |

> [!NOTE]
> **Verification boundary:** Automated native CI (`scripts/Test-SoveraignContainer.ps1` on native `ubuntu-26.04` and `ubuntu-26.04-arm` runners) verifies installation, update, native executable invocation (`--version` and non-authenticated CLI help), and executable functionality after container replacement — **with zero subscription credentials and zero inference tokens**. Live provider authentication, credential persistence, and authenticated inference are verified separately by a human operator during [manual acceptance](manual-acceptance.md).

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
- **Identity-first attribution provisioning:** Applies officially supported native attribution settings and concise global attribution instructions into persistent `/home/agent` on install, and reconciles them safely and idempotently on explicit `update` without overwriting existing user configuration.
- **No mandatory installation:** Installing one runtime never forces installation of others.
- **No unofficial binaries or wrappers:** Every command invokes the unmodified official upstream distribution channel.

## 3. Identity-First Attribution Configuration

In accordance with Soveraign's fifth foundational principle — **Attribute the identity, not the intelligence** — `soveraign-install-runtime` configures each installed runtime inside persistent `/home/agent` so that commits and pull requests attribute the accountable human or persistent digital colleague (**synth**) rather than the underlying AI model, provider, or execution harness.

All provisioned attribution settings and global instruction files reside under `/home/agent`, survive container replacement through the instance's persistent home volume (`<instance>_soveraign_home`), never hard-code specific synth identities, and are reconciled safely and idempotently whenever a runtime is installed or explicitly updated (`soveraign-install-runtime update ...`).

### 3.1 Runtime Attribution Matrix

| Runtime | Native Attribution Setting | Global Attribution Instructions | Merge & Preservation Strategy | Transparent Upstream Limitations |
|---|---|---|---|---|
| **Anthropic Claude Code** (`claude`) | `~/.claude/settings.json`: `"attribution": { "commit": "", "pr": "", "sessionUrl": false }` | `~/.claude/rules/soveraign-attribution.md` (loaded unconditionally at session start across all repositories; no `paths:` frontmatter) | Safely merges missing keys into `~/.claude/settings.json` via `jq` without overwriting existing keys, `"attribution": false`, or explicit user sub-key overrides. Dedicated modular rule file leaves `~/.claude/CLAUDE.md` untouched. Uses the object form rather than boolean `"attribution": false` so both v2.0.62+ and v2.1.281+ parse it cleanly. | Organization-level `managed-settings.json` or repository `.claude/settings.json` can override user settings by upstream precedence. Soveraign intentionally leaves `includeGitInstructions` at its default so Claude keeps its normal git status context unless the operator chooses otherwise. |
| **GitHub Copilot CLI** (`copilot`) | `${COPILOT_HOME:-~/.copilot}/settings.json`: `"includeCoAuthoredBy": false` | Managed delimited block in `${COPILOT_HOME:-~/.copilot}/copilot-instructions.md` | Safely sets `"includeCoAuthoredBy": false` in `settings.json` (never in CLI-managed `config.json`) only when neither `includeCoAuthoredBy` nor legacy `include_coauthor` is already explicitly configured. Managed HTML-comment block preserves all surrounding user text in `copilot-instructions.md`. | Repository `.github/copilot/settings.json` or organization policy can override user settings. Copilot CLI does not expose a separate pull-request footer setting; PR attribution suppression relies on global instructions. |
| **OpenAI Codex CLI** (`codex`) | None in local `config.toml` (verified against `openai/codex` `config.schema.json` and `codex-rs/ext/git-attribution`) | Managed delimited block in `${CODEX_HOME:-~/.codex}/AGENTS.md` | Preserves all user-authored content in `AGENTS.md` and reconciles only the delimited Soveraign block on update. | When authenticated via a ChatGPT/Codex backend account, Codex reads `commit_attribution_enabled` from server-side account settings and — when enabled — injects a developer prompt instructing the model to ignore earlier instructions disabling Codex attribution. Operators authenticating with a ChatGPT account must also disable Codex commit attribution in their ChatGPT/Codex account settings if enabled. Additionally, if the user creates `AGENTS.override.md` in `CODEX_HOME`, Codex loads only `AGENTS.override.md` instead of `AGENTS.md`. |
| **Google Antigravity CLI** (`agy`) | None natively (Antigravity CLI does not inject vendor `Co-Authored-By` trailers by default) | `~/.gemini/config/rules/soveraign-attribution.md` (modular rule with required `trigger: always_on` YAML frontmatter) | Dedicated modular rule file leaves user-authored `~/.gemini/AGENTS.md`, `~/.gemini/GEMINI.md`, and other rules untouched. | Subject to Antigravity's 20,000-token aggregate rules budget (the provisioned rule is concise and well under budget). |
| **OpenCode** (`opencode`) | None natively (verified against `https://opencode.ai/config.json`) | Dedicated file `${XDG_CONFIG_HOME:-~/.config}/opencode/soveraign-attribution.md` registered in `opencode.json` `instructions` array (fallback: managed block in `AGENTS.md` if `opencode.json` is non-strict JSON/JSONC) | Appends the dedicated file path to `opencode.json` `instructions` without duplicating entries, overwriting existing keys, or shadowing OpenCode's `~/.claude/CLAUDE.md` fallback. | OpenCode currently has no native commit/PR attribution configuration flag; suppression relies on global instructions (and optional deterministic workflow validation such as Codebelt Agentic). |
| **Freebuff** (`freebuff`) | None exposed to end-user CLI (verified against `CodebuffAI/freebuff`; internal `suppressCommitAttribution` is restricted to sponsored runs) | Managed delimited block in existing `~/.AGENTS.md` (or existing `~/.CLAUDE.md` if no `~/.AGENTS.md` exists, avoiding shadowing Freebuff's single-file priority lookup; otherwise creates `~/.AGENTS.md`) | Preserves all surrounding user content and reconciles only the delimited Soveraign block on update. | Freebuff's built-in `run_terminal_command` tool prompt explicitly models a `Co-Authored-By` / `Generated with Codebuff` footer and exposes no user toggle to disable it. Global instructions counteract this at the prompt level; operators should verify commits (or use Codebelt Agentic's `git-visual-commits` skill) when committing with Freebuff. |

### 3.2 Safe Merging, Idempotency, and Preservation Guarantees

- **Existing user settings are preserved:** JSON merges never overwrite unrelated keys, explicit user overrides, or invalid/JSONC user files (if a JSON file cannot be parsed cleanly by `jq`, `soveraign-install-runtime` logs a warning, leaves the file untouched, and still applies global instructions).
- **Idempotent updates and reconciliation:** Re-running `soveraign-install-runtime <runtime>` or `soveraign-install-runtime update <runtime>` reconciles Soveraign-owned rule files and delimited Markdown blocks (`<!-- soveraign:identity-first-attribution:start -->` ... `<!-- soveraign:identity-first-attribution:end -->`) without duplicating blocks or array entries.
- **No global Git hook override:** Soveraign deliberately does **not** set `git config --global core.hooksPath` or install a custom Git hook framework. Repository-local hooks (such as Husky, `pre-commit`, or custom `.git/hooks/commit-msg` DCO validators), configured Git author/committer identities, legitimate human/synth co-authorship, licensing notices, and mandatory disclosures remain completely unaffected.

### 3.3 Codebelt Agentic Skills Provisioning and Runtime Discovery

Soveraign and [Codebelt Agentic](https://github.com/codebeltnet/agentic) maintain a clean separation of responsibilities while giving every default instance consistent engineering skills:

- **Soveraign owns:** Persistent synth identity (`entrypoint.sh`), native runtime attribution settings, global attribution instructions, post-deployment runtime provisioning (`soveraign-install-runtime`), and deterministic Codebelt Agentic skills provisioning, reconciliation, and bounded refresh (`soveraign-sync-skills`). Operators can opt out at any time via `SOVERAIGN_CODEBELT_SKILLS_ENABLED=false`, and Soveraign remains fully operational without Codebelt Agentic.
- **Codebelt Agentic owns:** The authoritative maintained skill catalogue (`agent-smith`, `git-visual-commits`, `validate-commit-trailers.ps1`, `git-remote-release`, and complementary skills), excluding deprecated skills such as `skill-creator-agnostic`.

`soveraign-sync-skills` installs maintained skills globally via the official `skills` CLI into persistent `/home/agent/.agents/skills`, verifies complete directory trees (including `references/`, `scripts/`, `assets/`, any `bin/` or `obj/` subtrees, and hidden dot-prefixed files) by SHA-256, commits the verified catalogue as one unit (rolling back to the last known-good installation if any step fails), and reconciles per-skill symlinks into each installed runtime's verified native global skill path:

| Runtime | Verified Global Skill Discovery Path | Reconciliation Mechanism |
|---|---|---|
| **Codex** (`codex`) | `~/.agents/skills/` | Canonical install root (native) |
| **Claude Code** (`claude`) | `${CLAUDE_CONFIG_DIR:-~/.claude}/skills/` | Per-skill symlink to `~/.agents/skills/<name>` |
| **Antigravity** (`agy`) | `~/.gemini/config/skills/` (plus `~/.gemini/antigravity-cli/skills/` if present) | Per-skill symlink to `~/.agents/skills/<name>` |
| **OpenCode** (`opencode`) | `${XDG_CONFIG_HOME:-~/.config}/opencode/skills/` | Per-skill symlink to `~/.agents/skills/<name>` |
| **GitHub Copilot CLI** (`copilot`) | `${COPILOT_HOME:-~/.copilot}/skills/` | Per-skill symlink to `~/.agents/skills/<name>` |
| **Freebuff** (`freebuff`) | `~/.agents/skills/` (and `~/.claude/skills/`) | Canonical install root (native) |

The only paths excluded from tree verification are `.git/` metadata and the Python bytecode caches `__pycache__/` and `__pypackages__/`, which skill scripts regenerate at run time.

Running `soveraign-install-runtime` reconciles Codebelt skills automatically when additional runtimes are installed or updated. Once valid skills are present in persistent `/home/agent`, ordinary container startup reconciles offline and never contacts GitHub.

**First provisioning needs network access.** On a fresh persistent home, the first container start clones the catalogue from GitHub. If that fails (for example, an offline first start), startup continues **without Codebelt skills**, and the failure is recorded in `~/.config/soveraign/skills-state.json` (`soveraign-sync-skills status`). Provisioning is retried on the next container start, on the next `soveraign-install-runtime` run, or immediately with `soveraign-sync-skills sync` once network access is available.

**Automatic refresh.** Every interactive Bash shell (via `/etc/bash.bashrc`, so existing persistent homes with customized `~/.bashrc` files are covered too) starts a background `soveraign-sync-skills sync --if-stale --non-blocking`, with output in `~/.config/soveraign/skills-refresh.log`. The command handles opt-out, interval validation, and gating itself. It contacts GitHub only when `SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS` (default `86400`; `0` disables it) has passed since the last successful check, **failed attempt, or deferral**, so an outage is retried at most once per interval. While an AI runtime process is active, an automatic refresh is deferred (recorded as `deferred-active-runtime`) and the next automatic attempt waits a full interval. Run `soveraign-sync-skills refresh` to refresh or repair immediately.

### 3.4 Empirical Finding on Codex and System `bubblewrap`

During the `v0.1.0` pilot, OpenAI Codex CLI logged a warning that system `bubblewrap` (`bwrap`) was not on `PATH` and fell back to its bundled binary. Empirical testing inside unprivileged Ubuntu 26.04 containers (`privileged: false`, default container seccomp, no `CAP_SYS_ADMIN`) confirmed that even when system `bubblewrap` is installed, invoking `bwrap` fails to create nested Linux namespaces (`Creating new namespace failed: Operation not permitted`). Installing `bubblewrap` into `docker/Dockerfile` would silence the warning without delivering functional nested sandboxing; therefore Soveraign omits `bubblewrap` from the base image and preserves container/host/VM isolation rather than weakening seccomp or granting `CAP_SYS_ADMIN`.

## 4. Provider Authentication, Subscription Ownership, and Delegation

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

## 5. Standards Compatibility (`AGENTS.md`, Agent Skills, MCP)

Soveraign preserves unmodified native behavior for open and runtime-specific standards:

- **`AGENTS.md` / `CLAUDE.md`:** Read directly from repositories in `/workspace` and optional user configuration in `/home/agent`.
- **Agent Skills:** Persistent `/home/agent/.agent/skills` plus each runtime's native skill discovery paths (e.g., `~/.agents/skills`, `~/.codex/skills`, `~/.claude/skills`, `~/.gemini/skills`, repository `.agents/skills`).
- **Model Context Protocol (MCP):** Persistent `/home/agent/.agent/mcp` plus runtime-native MCP configuration stored in `/home/agent`.
- **Runtime configuration & conversation history:** Stored inside the instance's persistent `/home/agent` volume, surviving container replacement without touching the immutable OCI image.

## 6. Headless Provider Authentication in the Soveraign Container Topology

By design, Soveraign omits a graphical desktop and web browser and publishes **no container ports** (`docker/compose.yaml` isolates each container inside its own network namespace).

> [!IMPORTANT]
> **Why naive `ssh -L` port forwarding to the execution host does not work:** Running `ssh -L 1455:localhost:1455 operator@execution-host` forwards port `1455` to the *execution host's* loopback interface — not into the container's network namespace. Furthermore, even publishing a Docker port forwards to the container's bridge interface (`eth0`), which still cannot reach an OAuth callback server bound strictly to `127.0.0.1` inside the container. Always prefer native device-code or hosted-callback authorization flows that require no port forwarding at all.

Perform all initial interactive logins inside the target instance via `docker exec -it <instance> bash` (inside `tmux` as the non-root `agent` user).

### 6.1 OpenAI Codex CLI (`codex`)

- **Preferred (native headless device authorization — no ports required):**
  1. Ensure device-code sign-in is enabled in your ChatGPT account security settings (or allowed by your workspace policy).
  2. Inside the container, run:
     ```bash
     codex login --device-auth
     ```
  3. Open the printed verification URL in a browser on your local workstation, sign in with your authorized OpenAI account, and enter the one-time device code.
  4. Confirm login status with `codex login status`.
- **Optional explicit metered API billing (only when intended):**
  ```bash
  printenv OPENAI_API_KEY | codex login --with-api-key
  ```
- **Minimal loopback callback fallback (only if device-code auth is disabled by workspace policy):**
  Do not install a browser or expose public ports. Instead, keep the container's zero-port boundary intact and relay the single callback request inside the container's own loopback namespace:
  1. In terminal 1 inside the container, start `codex login`. Copy the printed OAuth URL.
  2. Open that URL in your local workstation browser and complete sign-in.
  3. When your browser redirects to `http://localhost:1455/auth/callback?...` and displays a local connection error (expected because nothing listens on your workstation), copy the **complete redirect URL** from the browser address bar.
  4. In terminal 2 on the execution host, deliver that callback directly inside the container's loopback interface:
     ```bash
     docker exec <instance> curl -fsS '<paste-full-localhost-callback-url>'
     ```
  5. Terminal 1 completes login and stores credentials under `/home/agent/.codex/`.

### 6.2 Anthropic Claude Code (`claude`)

- **Preferred (native headless interactive login — no ports required):**
  1. Inside the container, run:
     ```bash
     claude auth login          # defaults to --claudeai (Claude subscription)
     # Optional flags: --sso (SSO), --console (explicit Anthropic Console API billing)
     ```
  2. Copy the printed authorization URL and open it in a browser on your local workstation to sign in with your authorized Anthropic account.
  3. Copy the authorization code displayed by the browser and paste it back into the container terminal prompt.
  4. Confirm login status with `claude auth status --text`.
- **Documented long-lived subscription token option (headless/automation):**
  Run `claude setup-token` on a browser-equipped workstation with your authorized Claude subscription to generate a long-lived OAuth token, then configure `CLAUDE_CODE_OAUTH_TOKEN` privately inside the target instance (never commit it or share it across unauthorized users). The stock Compose and Kubernetes deployments do not forward credential variables; wire it explicitly as described in [docs/security.md](security.md).
- **Optional explicit metered API billing (only when intended):**
  Set `ANTHROPIC_API_KEY` privately in the instance environment through explicit Compose or Kubernetes wiring ([docs/security.md](security.md)), or use `claude auth login --console`.

### 6.3 Google Antigravity CLI (`agy`)

- **Preferred (native headless hosted-callback login — no ports required):**
  1. Inside the container (`tmux`), launch `agy` interactively (do not use `agy -p` before authenticating).
  2. Because no local GUI browser is present, `agy` uses Google's hosted callback (`https://antigravity.google/oauth-callback`), prints the Google OAuth URL, and displays:
     `Or, paste the authorization code here and press Enter:`
  3. Open the printed URL in a browser on your local workstation and sign in with your authorized Google account.
  4. Copy the authorization code shown after consent and paste it directly into the `agy` terminal prompt.
- **Headless credential persistence note (awaiting live verification):**
  Soveraign containers run headless without a desktop keyring daemon (`libsecret`/`dbus`). During manual acceptance on the first native ARM64 deployment, verify that `agy` persists its credentials cleanly under `/home/agent` across both subsequent `agy -p` runs and container replacement (`up -d --force-recreate`).

### 6.4 Secondary Runtimes (`opencode`, `copilot`, `freebuff`)

- **OpenCode (`opencode`):** Configure your chosen authorized provider interactively inside `opencode`.
- **GitHub Copilot CLI (`copilot`):** Run `copilot` interactively and complete GitHub's native device/login flow against an entitled GitHub Copilot subscription.
- **Freebuff (`freebuff`):** The npm launcher downloads and SHA-256-verifies its native `linux-x64` or `linux-arm64` binary on first run (requiring outbound HTTPS on first invocation) and persists it under `/home/agent`; authenticate interactively via `freebuff login`.

### 6.5 Verification Status: Automated vs. Manual Acceptance

| Verification Area | Status | Evidence / Owner |
|---|---|---|
| Base image excludes all vendor runtimes and credentials | **Verified in automated CI** | `scripts/Test-SoveraignContainer.ps1` (native `amd64` & `arm64`) |
| `soveraign-install-runtime` install, update, `--version`, primary auth CLI flags (`codex login --help`, `claude auth --help`, `agy --help`), identity-first attribution settings & global instructions (safe merge, idempotency, reconciliation, and persistence), Git hook coexistence, and post-replacement execution for all six runtimes | **Verified in automated CI** | `scripts/Test-SoveraignContainer.ps1` (native `amd64` & `arm64`, zero credentials / zero inference) |
| `soveraign-sync-skills` initial provisioning, complete tree integrity (including hidden files), deprecated skill exclusion (`skill-creator-agnostic`), runtime reconciliation, offline persistence, upstream refresh/discovery, failure preservation, and operator skill preservation | **Verified in automated CI** | `scripts/Test-SoveraignContainer.ps1` (native `amd64` & `arm64`) |
| Live interactive provider authentication (`codex login --device-auth`, `claude auth login`, `agy` code-paste), credential persistence without desktop keyring, GitHub CLI auth, Orca remote execution, and live engineering tasks | **Manual acceptance** | Demonstrated on `v0.1.0` Oracle ARM64/CRI-O pilot; re-verify for `v0.1.1` per [docs/manual-acceptance.md](manual-acceptance.md) |
