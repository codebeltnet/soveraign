# Repository Instructions

## Mission and Foundational Principles

Soveraign is a sovereign, self-hosted, identity-first foundation for persistent digital colleagues.

All architectural, operational, and implementation decisions are governed by five foundational principles:

1. **Maximum autonomy. Absolute sovereignty.** Constrain the environment, not the agent. Inside its container, the agent can perform ordinary engineering work, install software, modify its environment, execute commands, and resolve unforeseen problems without unnecessary interactive permission prompts. The operator retains authority over infrastructure, external resource grants, credentials, lifecycle management, and emergency intervention.
2. **Persistent identity. Ephemeral execution.** An agent is a persistent identity, not a continuously running AI process. Its identity, configuration, memory, credentials, workspaces, and task history must survive container replacement. The execution environment remains available while individual AI processes are invoked on demand. *An agent is never done. A task is done.*
3. **File first. Infrastructure on merit.** Default to ordinary files, directories, and persistent volumes. Do not introduce databases, message brokers, distributed caches, object storage dependencies, or other infrastructure prematurely. Optional remote backups must never become operational dependencies.
4. **Deterministic where possible. Agentic where necessary.** Use deterministic software engineering for operations that do not require intelligence. Prefer PowerShell 7 and modern .NET/C# (including file-based C# applications where appropriate) over Python for automation, provisioning, validation, and future orchestration. Invoke AI agents only when reasoning is necessary; avoid unnecessary token consumption, recursive delegation, unbounded retries, and AI-driven coordination that can be implemented deterministically.
5. **Attribute the identity, not the intelligence.** Soveraign distinguishes independently identifiable contributors — humans and persistent digital colleagues (synths) — from the AI models, providers, tools, and execution harnesses they use. A synth retains its identity regardless of whether its work is performed using Claude Code, Codex, Antigravity, OpenCode, Copilot CLI, Freebuff, or another runtime. Preserve configured Git author/committer identities, legitimate human and synth co-authorship, mandatory disclosures, licensing notices, DCO sign-offs, and repository-specific contribution requirements; suppress automatically generated vendor-specific `Co-Authored-By` trailers, promotional attribution footers, and AI session URLs. Never hard-code specific synth identities into Soveraign.

## Repository Boundaries

- Keep the repository completely independent of any specific agent deployment, personal accounts, credentials, private hostnames, or deployment topology.
- Never commit secrets, OAuth tokens, API keys, SSH private keys, or personal agent configuration.
- Prefer established technologies, minimal coherent implementations, and explicit documentation over speculative abstractions.
- Do not implement out-of-scope components (custom AI harnesses or inference gateways, authentication brokers, distributed orchestration platforms, centralized schedulers, custom REST/gRPC APIs, databases, message brokers, ACP/AG-UI/A2A implementations, custom memory engines, web dashboards, browser automation infrastructure, native Windows provisioning, custom permission engines or command allowlists, or multiple OCI image variants) unless explicitly approved.
- External agent projects (such as OpenBot, OpenClaw, or Hermes Agent) may serve as architectural inspiration, but must never become dependencies.

## Engineering Conventions

- **Primary automation:** PowerShell 7 (`pwsh`) with `Set-StrictMode -Version Latest` and `$ErrorActionPreference = 'Stop'`, complemented by modern .NET/C# (including file-based C# applications where appropriate).
- **YAML file extension:** Use `.yml` for newly introduced Codebelt-authored YAML files unless an external tool mandates another filename. Do not introduce unrelated renames of existing `.yaml` files.
- **Versioning:** Standalone `minver-cli` managed via `.config/dotnet-tools.json` with `--tag-prefix v`. Do not add a placeholder `.csproj` solely for version calculation.
- **Image foundation:** Maintain one curated Ubuntu 26.04 LTS (`ubuntu:26.04`) image supporting native `linux/amd64` and `linux/arm64`. Include `openssh-server` (disabled by default), `iproute2`, and pinned `skills` CLI; do not add `bubblewrap` (empirical testing confirmed nested `bwrap` namespace creation fails under default container seccomp without weakening confinement).
- **Native architecture discipline:** Verify native `amd64` and `arm64` support for every included tool and runtime. Never silently substitute emulation or unofficial builds.
- **Administrative autonomy inside container boundaries:** Retain the dedicated non-root `agent` user (`1000:1000`) with passwordless `sudo` inside the container, `privileged: false`, and Docker's normal capability restrictions and default confinement. Never expose the host Docker socket, host management credentials, or unrelated host files by default.
- **Optional deterministic SSH:** Keep OpenSSH Server disabled by default (`SOVERAIGN_SSH_ENABLED=false`) and loopback-only (`127.0.0.1:2222`) when enabled, with persistent instance host keys (`0600 root:root`), public-key-only auth, and CRI-O capabilities (`SYS_CHROOT`, `AUDIT_WRITE`) applied only to SSH-enabled deployments.
- **Separated runtime provisioning:** Keep official AI agent runtimes out of `docker/Dockerfile`. Provision all supported official runtimes post-deployment from their official upstream channels into persistent `~/.local` via `docker/scripts/soveraign-install-runtime`, and document them in `docs/runtimes.md`. Never trigger vendor downloads during ordinary container startup.
- **Default Codebelt Agentic skills provisioning:** Provision maintained [Codebelt Agentic](https://github.com/codebeltnet/agentic) skills (excluding deprecated skills such as `skill-creator-agnostic`) into persistent `~/.agents/skills` via `docker/scripts/soveraign-sync-skills` using the `skills` CLI, reconcile native runtime discovery links on runtime install/update, verify complete directory trees including hidden files, preserve operator/third-party skills and last known-good state on refresh failure, never contact GitHub on ordinary container startup when valid skills exist, and preserve explicit operator opt-out (`SOVERAIGN_CODEBELT_SKILLS_ENABLED=false`).
- **Declarative Kubernetes deployment:** Maintain ordinary `.yml` manifests (`kubernetes/configmap.yml`, `kubernetes/local-storage.yml`, `kubernetes/soveraign.yml`) and tested render/validation scripts (`render-manifests.ps1`, `render-manifests.sh`) without introducing Helm, Kustomize, operators, or CRDs. Enforce single-instance `strategy.type: Recreate`, `automountServiceAccountToken: false`, and Pod-scoped `dnsConfig.options[ndots=1]`. Publish version-aligned manifests as verified GitHub Release assets alongside the OCI archive assets.
- **Identity-first runtime attribution:** Configure identity-first attribution inside `docker/scripts/soveraign-install-runtime` on install and explicit update by preferring officially supported native runtime settings, establishing global attribution instructions where native configuration is unavailable or insufficient, and merging safely and idempotently into persistent `/home/agent` without overwriting user settings. Do not set a mandatory global Git `core.hooksPath` or duplicate workflow validation provided by optional engineering skills such as Codebelt Agentic (`git-visual-commits`, `git-remote-release`); Soveraign must remain independently operational without Codebelt Agentic.
- **Instance-scoped persistence:** Scope Docker Compose project names and persistent named volumes per instance (`SOVERAIGN_INSTANCE_NAME` / `COMPOSE_PROJECT_NAME`) so independently deployed instances cannot accidentally share writable authentication or session state.
- **Compatibility contract:** Preserve documented environment variables, persistent-state layout, entrypoint behavior, and operational commands described in `docs/compatibility.md`. Breaking changes require a major release and migration notes.

## Git and CI/CD Policy

- **Branch workflow:** All changes must be prepared on a feature branch and merged via pull request. Never push directly to `main`.
- **Runner policy:** Use explicit, fixed GitHub runner versions (`ubuntu-26.04`, `ubuntu-26.04-arm`, `windows-2025`). Never use floating `ubuntu-latest` or `windows-latest` labels.
- **Native verification:** Build and test `linux/amd64` and `linux/arm64` on native runners; do not rely on QEMU for release verification.
- **Build-once promotion:** Assemble multi-architecture OCI manifests from verified architecture-specific digests and promote verified digests without rebuilding.
- **Action pinning:** Pin third-party GitHub Actions by full commit SHA with a trailing version comment. Reference Codebelt-owned GitHub Actions (`codebeltnet/git-checkout@v1`, `codebeltnet/install-dotnet@v3`, `codebeltnet/oci-artifact-verify@v1`) by release tags rather than mandatory SHA pinning.
- **No automatic production updates:** Releases create draft GitHub Releases. Publication requires a human to publish the release and approve the `Production` environment.

## Release Engineering and Distribution

The authoritative reference is [docs/release.md](docs/release.md). These rules are durable. Do not reintroduce alternatives:

- **One methodology:** Follow the Codebelt lifecycle (as in `codebeltnet/docfx` and `codebeltnet/csrun`) with exactly four workflows: `pr.yml`, `container.yml` (reusable), `release.yml` (tag push), and `deploy.yml` (release `published` or recovery dispatch from `main`). Release logic lives in `scripts/SoveraignRelease.psm1`, invoked through `scripts/Invoke-SoveraignRelease.ps1`.
- **Registries:** Docker Hub (`docker.io/codebeltnet/soveraign`) is the sole public registry. Never use GHCR or any intermediate registry. Docker Hub creates the repository on the first authorized push. Do not provision it through the Docker Hub API or with additional credentials. Treat only an explicit `MANIFEST_UNKNOWN`/`NAME_UNKNOWN` (or a resolved first-release denial) as absence. Fail closed on authentication, authorization, transient, and unclassified registry errors. Verify anonymous public pulls after publication, because auto-created repositories inherit the namespace's default visibility.
- **Durable release assets:** GitHub Actions artifacts only carry outputs between jobs of one run. The verified OCI archive is attached to the draft GitHub Release in 1 GiB pieces (below GitHub's per-file limit), together with its checksum, release record, and SPDX SBOMs. Every attachment is verified before temporary artifacts are deleted. Deployment and recovery reconstruct and re-verify the archive from those release assets only.
- **Tags:** MinVer is the only version source. Stable releases publish `MAJOR`, `MAJOR.MINOR`, and `MAJOR.MINOR.PATCH`. Prereleases publish only their complete version. Never publish `latest`, or tags derived from commits, run IDs, timestamps, or digests. Never publish architecture-specific staging tags.
- **Immutability:** Exact version tags are never overwritten. Floating tags never regress to an older release. Do not add retagging or release-overwrite capabilities. (The v0.1.0 re-tag is a documented one-time exception.)
- **Build once:** Never rebuild a verified release. If a durable release asset is missing or altered, fail transparently and ship a new patch release.
- **Credentials:** Docker Hub credentials (`DOCKERHUB_USERNAME`/`DOCKERHUB_TOKEN`, `Production` environment secrets) exist only in the `deploy.yml` publish job. They stay in `~/.docker/config.json` until promotion, the publication `actions/attest` (`push-to-registry: true`, subject `docker.io/codebeltnet/soveraign`), and attestation verification have all finished.
- **Attestations:** Keep BuildKit SBOM and SLSA provenance embedded per platform. GitHub-signed build provenance for the index and each platform manifest is created in `release.yml` (the originating tagged run, no registry credentials) and verified during deployment against signer, tag, commit, and release run. `deploy.yml` records publication evidence (in-toto release predicate) and never re-signs build provenance. Do not restore standalone GitHub-signed SBOM predicates (see the decision record in `docs/release.md`). Do not add Cosign, Notary, or other signing infrastructure without a demonstrated requirement.
- **Coverage:** Keep 100% Pester code coverage of the release tooling (`./tests/Invoke-UnitTests.ps1`).

## Verification

Before submitting a pull request:

1. Run unit and contract tests with the 100% release-tooling coverage gate: `pwsh -NoProfile -File ./tests/Invoke-UnitTests.ps1`
2. Verify version calculation: `pwsh -NoProfile -File ./scripts/Get-SoveraignVersion.ps1`
3. Build and smoke-test the container natively on the current architecture:
   - `pwsh -NoProfile -File ./scripts/Build-SoveraignImage.ps1 -Load`
   - `pwsh -NoProfile -File ./scripts/Test-SoveraignContainer.ps1 -ImageTag <built-tag>`
4. Lint GitHub Actions workflows with `actionlint` where available.
