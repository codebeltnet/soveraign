# Architecture and Foundational Principles

## 1. Foundational Principles

Every architectural, operational, and implementation decision in Soveraign is governed by twelve foundational principles:

1. **Sovereignty:** Execution infrastructure, configuration, and persistent state are controlled by the human supervisor.
2. **Independent identity:** Every agent is independently identifiable and operates with its own appropriately provisioned accounts.
3. **Identity continuity:** An agent's identity survives changes in models, runtimes, infrastructure, and underlying implementations.
4. **Explicit sharing:** Resources are deliberately shared with agents using standard authorization mechanisms, analogous to sharing resources with human colleagues.
5. **Deny by default:** Agents do not implicitly inherit the supervisor's permissions, credentials, files, or connected services.
6. **Transparency:** Supervisors can inspect agent activity, accessible resources, configuration, and persistent state directly.
7. **Segregation of duties:** Responsibilities, privileges, implementation, verification, and approval are separated where appropriate.
8. **Human authority:** Agents cannot independently elevate privileges, expand authorization, or bypass human approval requirements.
9. **Provider independence:** No mandatory AI provider, subscription, model, agent runtime, or commercial orchestration platform.
10. **Portability:** Support heterogeneous execution environments while preserving identity and working state.
11. **Engineering discipline:** Semantic versioning, backward compatibility, reproducibility, automated verification, and controlled releases are first-class requirements.
12. **Pragmatism:** Prefer established technologies and straightforward implementations over speculative abstractions and premature complexity.

## 2. Ubiquitous Language

Soveraign establishes the following conceptual vocabulary for documentation, configuration, and operational reasoning:

| Concept | Definition |
|---|---|
| **Supervisor** | Human accountable for an agent's lifecycle, responsibilities, and authorization. |
| **Agent** | Independently identifiable, persistent digital colleague. |
| **Personality** | An agent's behavioral instructions, values, communication style, and preferences. |
| **Instance** | An execution environment associated with an agent. |
| **Runtime** | Software through which an agent reasons and performs work, such as Codex or Claude Code. |
| **Workspace** | Files, repositories, and other working resources associated with an instance. |
| **Grant** | Explicit authorization to access a resource or perform an operation. |
| **Task** | A unit of work assigned to an agent. |
| **Activity** | An attributable record of an agent's actions. |

Key conceptual invariants:

- An **Agent** may operate across multiple **Instances** on heterogeneous machines.
- Multiple **Agents** may coexist within the same host infrastructure while maintaining independent identities and authorization boundaries.
- **A model is not an agent's identity.** Changing models, providers, or runtimes does not change who the agent is.
- In the initial release, these concepts remain architectural vocabulary and directory/configuration conventions. Soveraign deliberately avoids introducing a domain model, database, or application layer solely to represent them.

## 3. Independent Agent Identity Model

Agents are onboarded analogously to independent human colleagues. Where supported and permitted by each service's terms and licensing, each agent should have its own:

- Operating system account (`agent` inside its dedicated container instance, or a dedicated OS user on future native hosts).
- Email address and mailbox.
- Source control identity (dedicated machine user, GitHub App, or scoped service account with clear bot/agent attribution).
- Calendar, document storage, and application accounts where explicitly required.
- Dedicated authentication credentials and SSH keys (stored only in the agent's persistent state, never committed to Git or baked into images).
- Dedicated workspace and persistent memory.

Identity governance rules:

- **Appropriate identity mechanisms:** Use dedicated user accounts, machine users, GitHub Apps, service principals, managed identities, or workload identities as appropriate for each platform.
- **Provider compliance:** Never assume consumer accounts or subscriptions permit autonomous automation; respect each provider's licensing and terms of service.
- **Transparent identification:** Agent identities should be transparently identifiable as agents where appropriate and must never falsely impersonate human beings.
- **Real security boundaries:** Prompt-based restrictions are not security boundaries. Access restrictions are enforced via OS permissions, container isolation, service-level grants, and least-privilege credentials.
- **Revocation vs. deletion:** Revoking an agent's access grant to an external resource prevents future access, but is distinct from deleting information already retained inside the agent's persistent workspace, conversation history, or memory. Supervisors must handle retention and purge explicitly when offboarding or revoking sensitive access.
- **Product independence:** Specific agent deployments (such as Aicia, the first real-world deployment of Soveraign) keep their personal identity files, topology, and sharing grants completely outside this reusable repository.

## 4. Architectural Decision Records (ADRs)

### ADR-001: Single Curated Ubuntu 26.04 LTS Image

- **Decision:** Base Soveraign on the official `ubuntu:26.04` (Resolute) OCI image and maintain one curated development image supporting native `linux/amd64` and `linux/arm64`.
- **Rationale:** Interactive development and agent CLIs depend on glibc, full ICU globalization, standard terminal libraries, and native package availability. Alpine and chiseled runtime images introduce friction and compatibility gaps for developer workflows. Maintaining one curated image avoids combinatorial matrix bloat during initial development.
- **Consequences:** Image size is larger than a minimal runtime container, trading footprint for broad native compatibility and predictable behavior.

### ADR-002: Dual Supported .NET SDKs (10 LTS and 11 STS) via Official Resolute Stages

- **Decision:** Copy `/usr/share/dotnet` from official `mcr.microsoft.com/dotnet/sdk:10.0-resolute` and `mcr.microsoft.com/dotnet/sdk:11.0-resolute` multi-arch images onto `ubuntu:26.04` with native Ubuntu ICU (`libicu78`) and TLS libraries.
- **Rationale:** Both upstream images target Ubuntu 26.04 (`resolute`) glibc natively on `amd64` and `arm64`, ensuring exact ABI alignment without obsolete SDK versions or third-party scripts.
- **Consequences:** Both `net10.0` (LTS) and `net11.0` (STS) compile and execute natively with full globalization support.

### ADR-003: License-Aware Agent Runtime Packaging

- **Decision:** Pre-install official agent runtimes whose licenses explicitly permit redistribution (`@openai/codex` Apache-2.0, `opencode-ai` MIT, `@github/copilot` GitHub Copilot CLI License, `freebuff` MIT). Provide an explicit post-deployment installer (`soveraign-install-runtime`) for proprietary, redistribution-restricted runtimes (`@anthropic-ai/claude-code` and Google Antigravity CLI `agy`), installing them into the agent's persistent `~/.local` directory.
- **Rationale:** Bundling All-Rights-Reserved proprietary binaries in a distributable OCI image violates vendor redistribution terms. Installing them into persistent `~/.local` preserves legal compliance while surviving container upgrades.
- **Consequences:** Automated CI tests verify pre-installed CLIs and the post-deployment installer interface without redistributing proprietary binaries or requiring credentials.

### ADR-004: Non-Root Runtime Execution and Dynamic Identity Injection

- **Decision:** Remove Ubuntu's default `ubuntu` user, create dedicated non-root user `agent` (`1000:1000`), run `tini` as PID 1, and apply agent identity configuration (`SOVERAIGN_AGENT_NAME`, `SOVERAIGN_GIT_USER_NAME`, `SOVERAIGN_GIT_USER_EMAIL`, optional read-only `/etc/soveraign/identity`) at container startup via `docker/entrypoint.sh`.
- **Rationale:** Eliminates root runtime privilege and allows one immutable image to serve any number of distinct agents without rebuilding or leaking personal data into image layers.
- **Consequences:** Host bind mounts must align with UID/GID `1000:1000`, while Docker named volumes automatically inherit `1000:1000` ownership from the image.

### ADR-005: SSH + Docker + `tmux` Access Model Without Container Ports

- **Decision:** Expose no network ports from the container by default. Supervisors SSH to the host, enter the container with `docker exec`, and attach to persistent `tmux` sessions.
- **Rationale:** Reuses established host authentication and firewall controls, avoids running an extra SSH daemon inside the container, and keeps the initial surface minimal.
- **Consequences:** Live processes survive workstation disconnects via `tmux`, while container replacement or host reboot cleanly restarts the container without claiming live-process migration.

### ADR-006: Standalone MinVer and Build-Once Native Multi-Arch Promotion

- **Decision:** Version the repository using standalone `minver-cli` in `.config/dotnet-tools.json` (`--tag-prefix v`) with zero placeholder `.csproj`. Build and smoke-test `linux/amd64` (`ubuntu-26.04`) and `linux/arm64` (`ubuntu-26.04-arm`) on native GitHub runners, assemble the multi-arch OCI index strictly from verified immutable digests, publish privately to GHCR, attest provenance and SBOMs, and gate production promotion on explicit human approval.
- **Rationale:** Eliminates QEMU verification blind spots, prevents drift between tested and published artifacts, and establishes a strict SemVer compatibility contract.
