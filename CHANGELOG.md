# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.1] - 2026-12-06

This is a patch release that adds optional native SSH access, default Codebelt Agentic skills provisioning, declarative Kubernetes and Docker Compose deployment assets, and declarative Git identity reconciliation, and it does not remove any existing entity.

### Added

- Added optional native OpenSSH Server to the image, disabled by default (`SOVERAIGN_SSH_ENABLED=false`), listening on loopback `127.0.0.1:2222` by default, with persistent per-instance `0600 root:root` host keys, public-key-only authentication for the `agent` user, SFTP and TCP forwarding, an interactive and non-interactive PAM environment, and foreground `sshd` under `tini`,
- Added `openssh-server`, `iproute2`, and the pinned `skills` CLI to the image, while omitting `bubblewrap` because nested namespaces fail under the default container seccomp profile,
- Added default Codebelt Agentic skills provisioning into persistent `~/.agents/skills` (`docker/scripts/soveraign-sync-skills`), with complete-tree SHA-256 verification, exclusion of deprecated skills such as `skill-creator-agnostic`, discovery links for installed runtimes, an interval-gated refresh that defers while an AI runtime is active, last-known-good preservation on failure, and opt-out via `SOVERAIGN_CODEBELT_SKILLS_ENABLED=false`,
- Added Kubernetes deployment manifests (`kubernetes/configmap.yml`, `kubernetes/local-storage.yml`, `kubernetes/soveraign.yml`) for a single instance with `Recreate` rollout, no service account token, Pod-scoped `ndots: "1"` DNS, optional local PersistentVolumes with `Retain` reclaim, and non-recursive initialization of unwritable mountpoint roots, plus PowerShell 7 and Bash render scripts that validate parameters, reject private SSH keys and floating image tags, and remove stale managed manifests,
- Added optional private SSH Service manifests (`kubernetes/ssh-service.yml` for LAN, WireGuard, or other operator-controlled LoadBalancer exposure, and `kubernetes/ssh-service-tailscale.yml` for the Tailscale Kubernetes Operator's `loadBalancerClass: tailscale`), selected through renderer flags and absent from the default deployment,
- Added the remote connectivity guide (`docs/remote-connectivity.md`) covering port forwarding, private LAN and WireGuard access, optional Tailscale connectivity, Docker Compose and Docker Desktop, standard SSH and Orca configuration, and firewall guidance, and the Kubernetes operator guide (`kubernetes/README.md`) covering upgrades, backup and recovery, and durable `kubectl scale` stops,
- Added the optional Docker Compose SSH override (`examples/compose.ssh.yml`), which binds the SSH port to `SOVERAIGN_SSH_BIND_ADDRESS` (`127.0.0.1` by default) and adds `SYS_CHROOT` and `AUDIT_WRITE` only when SSH is enabled,
- Added release publication of the Kubernetes manifests and the Compose files (`compose.yml`, `compose.ssh.yml`, `agent.env.example`) as verified GitHub Release assets with SHA-256 and size checks, while `v0.1.0` release records remain valid.

### Changed

- Changed `docker/entrypoint.sh` to reconcile the declarative Git identity (`SOVERAIGN_GIT_USER_NAME` and `SOVERAIGN_GIT_USER_EMAIL`) on every start, writing `user.name`, `user.email`, and the `git bot` alias to `~/.gitconfig`, migrating legacy `include.path` entries, preserving unrelated settings, and failing on a conflicting effective identity,
- Changed `docker/scripts/soveraign-install-runtime` to reconcile Codebelt Agentic skills after runtime installs and updates,
- Changed `docker/compose.yaml` and `examples/agent.env.example` to forward the SSH and skills settings and to reference image `0.1.1`,
- Changed `README.md`, `AGENTS.md`, `docs/compatibility.md`, `docs/operations.md`, `docs/release.md`, `docs/roadmap.md`, `docs/runtimes.md`, `docs/security.md`, and `docs/manual-acceptance.md` to document the `v0.1.1` surface, the Oracle Cloud ARM64, homelab AMD64, and Docker Desktop acceptance environments, the `bubblewrap` finding, and explicit credential wiring,
- Changed `scripts/Test-SoveraignContainer.ps1`, `tests/Soveraign.Tests.ps1`, and `tests/SoveraignRelease.Tests.ps1` to cover the SSH, skills, Kubernetes rendering, Compose, and Git identity behavior.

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

[0.1.1]: https://github.com/codebeltnet/soveraign/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/codebeltnet/soveraign/releases/tag/v0.1.0
