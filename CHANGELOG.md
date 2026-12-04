# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

Pilot consolidation (`v0.1.1`) incorporating empirical findings from the first ARM64 Kubernetes/CRI-O deployment to deliver declarative Kubernetes manifests, optional deterministic native OpenSSH connectivity, default Codebelt Agentic skills provisioning and maintenance, simplified GitHub and Orca onboarding, and verified `v0.1.0` to `v0.1.1` upgradeability.

### Added

- Added declarative Kubernetes deployment manifests (`kubernetes/configmap.yml`, `kubernetes/local-storage.yml`, `kubernetes/soveraign.yml`) with single-instance `strategy.type: Recreate`, `automountServiceAccountToken: false`, Pod-scoped `dnsConfig` (`ndots: "1"`), optional static local PersistentVolumes with `Retain` reclaim policy, and tested PowerShell 7 and Bash rendering/validation scripts (`kubernetes/render-manifests.ps1`, `kubernetes/render-manifests.sh`),
- Added version-aligned Kubernetes deployment assets (`configmap.yml`, `local-storage.yml`, `soveraign.yml`, `render-manifests.ps1`, `render-manifests.sh`) to the verified GitHub Release asset lifecycle (`scripts/SoveraignRelease.psm1`) with SHA-256 and size verification while preserving backward-compatible recovery for `v0.1.0`,
- Added `openssh-server`, `iproute2`, and pinned `skills` CLI to `docker/Dockerfile`, plus optional deterministic OpenSSH Server startup in `docker/entrypoint.sh` (disabled by default via `SOVERAIGN_SSH_ENABLED=false`; loopback-only `127.0.0.1:2222`, persistent `0600 root:root` host keys with legacy pilot key preservation, safe managed-block `authorized_keys` merging, public-key-only auth, SFTP and forwarding support, full interactive/non-interactive PAM environment, and foreground `sshd` execution under `tini`),
- Added optional Docker Compose loopback SSH override (`examples/compose.ssh.yml`) applying `SYS_CHROOT` and `AUDIT_WRITE` only when SSH is enabled,
- Added default Codebelt Agentic skills provisioning, offline runtime reconciliation, complete tree integrity verification (including hidden dot-prefixed files), deprecated-skill exclusion (`skill-creator-agnostic`), active-runtime-safe 24-hour refresh, failure preservation, and explicit operator opt-out (`SOVERAIGN_CODEBELT_SKILLS_ENABLED=false`) via `docker/scripts/soveraign-sync-skills`,
- Added the self-contained Kubernetes Operator Guide (`kubernetes/README.md`) covering storage, ConfigMaps, DNS `ndots: 1`, optional SSH and CRI-O capabilities, runtime onboarding, Codebelt skills, GitHub CLI HTTPS authentication, Orca and `/workspace/<organization>/<repository>` workspace conventions, upgrades, backup/recovery, durable `kubectl scale --replicas=0` emergency stops, and pilot troubleshooting.

### Changed

- Updated `docker/entrypoint.sh` to initialize unwritable `/home/agent` and `/workspace` mountpoint roots non-recursively via in-container `sudo` without requiring privileged Kubernetes init containers or `fsGroup` permission mutations,
- Updated `docker/scripts/soveraign-install-runtime` to reconcile Codebelt Agentic skills across installed runtimes on install and update,
- Updated `docker/compose.yaml`, `examples/agent.env.example`, `README.md`, `AGENTS.md`, and `docs/` (`compatibility.md`, `operations.md`, `runtimes.md`, `security.md`, `release.md`, `manual-acceptance.md`, `roadmap.md`) for `v0.1.1` capabilities and empirical findings (including the confirmed `bubblewrap` container seccomp finding).

## [0.1.0] - 2026-12-02

This is a minor release and the first versioned release of Soveraign, establishing the curated Ubuntu 26.04 LTS multi-architecture agent image, post-deployment official runtime provisioning with identity-first attribution, instance-scoped Docker Compose persistence, native AMD64 and ARM64 build-once release automation with Docker Hub distribution, and the foundational documentation and governance.

### Added

- Added the curated Ubuntu 26.04 LTS multi-architecture (`linux/amd64` and `linux/arm64`) engineering image (`docker/Dockerfile`) with .NET 10 LTS and .NET 11 STS SDKs, PowerShell 7, Node.js LTS, Python 3, `uv`, Go, native build tooling, curated terminal developer tools, Docker CLI/Buildx/Compose, `kubectl`, `helm`, and passwordless in-container `sudo` for the dedicated non-root `agent` user (`1000:1000`),
- Added unified post-deployment official agent runtime provisioning (`soveraign-install-runtime`) supporting independent installation, updates, and idempotent identity-first attribution configuration (`Attribute the identity, not the intelligence`) for `codex`, `claude`, `antigravity`, `opencode`, `copilot`, and `freebuff` from their official upstream channels into persistent `/home/agent` without bundling vendor runtimes in the OCI image,
- Added non-root container initialization (`docker/entrypoint.sh`), shell, `tmux`, Starship, and PowerShell defaults (`docker/skel/`), and an instance-scoped persistent Docker Compose configuration (`docker/compose.yaml`) with example configurations (`examples/`),
- Added standalone MinVer semantic versioning (`.config/dotnet-tools.json` with `minver-cli`), PowerShell 7 build, version, and smoke-test automation (`scripts/`), Pester contract tests (`tests/Soveraign.Tests.ps1`), and a dual-TFM .NET 10/11 test fixture (`tests/fixtures/dotnet-smoke/`),
- Added the Codebelt build-once release lifecycle (`.github/workflows/pr.yml`, `container.yml`, `release.yml`, `deploy.yml`) with native AMD64 and ARM64 verification. Each architecture is exported once with an embedded BuildKit SPDX SBOM and SLSA provenance, then assembled offline into one multi-architecture OCI index without rebuilding. The verified archive is attached to the draft GitHub Release as 1 GiB pieces with its checksum, release record, and SPDX SBOMs. Deployment and recovery reconstruct and re-verify it from those durable release assets, independent of GitHub Actions artifact retention,
- Added GitHub-signed build provenance for the multi-architecture index and both platform manifests, created by the originating `release.yml` run and verified during deployment against its signer, tag, commit, and release run. The signed index binds the complete embedded SPDX SBOM and SLSA provenance by digest,
- Added human-approved Docker Hub distribution (`docker.io/codebeltnet/soveraign`) through the `Production` environment. Stable releases publish `MAJOR`, `MAJOR.MINOR`, and `MAJOR.MINOR.PATCH` tags (`0`, `0.1`, `0.1.0`), with immutable exact versions, regression-safe floating tags, prerelease isolation, and no `latest` tag. Docker Hub creates the repository on the first push, and the deployment distinguishes a missing repository from authentication, authorization, and transient registry failures. It records publication evidence stored in Docker Hub and verifies published manifests, digests, anonymous public pulls, and attestations,
- Added the release engineering module (`scripts/SoveraignRelease.psm1`, `scripts/Invoke-SoveraignRelease.ps1`) with offline OCI archive verification and assembly, release asset splitting and reconstruction, draft release reconciliation, evidence and provenance verification, and idempotent promotion, plus 100% unit test coverage (`tests/SoveraignRelease.Tests.ps1`, `tests/Invoke-UnitTests.ps1`) and release documentation (`docs/release.md`),
- Added foundational documentation covering governing principles, ubiquitous language, lifecycles, and ADRs (`docs/architecture.md`), the public compatibility contract (`docs/compatibility.md`), official agent runtimes and provider authentication analysis (`docs/runtimes.md`), operations, instance isolation, external kill switch, and file-first backup and restore (`docs/operations.md`), security model and container vs. VM boundaries (`docs/security.md`), manual acceptance testing (`docs/manual-acceptance.md`), staged roadmap and non-goals (`docs/roadmap.md`), and repository governance (`AGENTS.md`, `README.md`, `SECURITY.md`, `LICENSE`).

[0.1.0]: https://github.com/codebeltnet/soveraign/releases/tag/v0.1.0
