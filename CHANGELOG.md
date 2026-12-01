# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - 2026-12-02

This is a minor release and the first versioned release of Soveraign, establishing the curated Ubuntu 26.04 LTS multi-architecture agent image, post-deployment official runtime provisioning with identity-first attribution, instance-scoped Docker Compose persistence, native AMD64 and ARM64 build-once release automation with Docker Hub distribution, and the foundational documentation and governance.

### Added

- Added the curated Ubuntu 26.04 LTS multi-architecture (`linux/amd64` and `linux/arm64`) engineering image (`docker/Dockerfile`) with .NET 10 LTS and .NET 11 STS SDKs, PowerShell 7, Node.js LTS, Python 3, `uv`, Go, native build tooling, curated terminal developer tools, Docker CLI/Buildx/Compose, `kubectl`, `helm`, and passwordless in-container `sudo` for the dedicated non-root `agent` user (`1000:1000`),
- Added unified post-deployment official agent runtime provisioning (`soveraign-install-runtime`) supporting independent installation, updates, and idempotent identity-first attribution configuration (`Attribute the identity, not the intelligence`) for `codex`, `claude`, `antigravity`, `opencode`, `copilot`, and `freebuff` from their official upstream channels into persistent `/home/agent` without bundling vendor runtimes in the OCI image,
- Added non-root container initialization (`docker/entrypoint.sh`), shell, `tmux`, Starship, and PowerShell defaults (`docker/skel/`), and an instance-scoped persistent Docker Compose configuration (`docker/compose.yaml`) with example configurations (`examples/`),
- Added standalone MinVer semantic versioning (`.config/dotnet-tools.json` with `minver-cli`), PowerShell 7 build, version, and smoke-test automation (`scripts/`), Pester contract tests (`tests/Soveraign.Tests.ps1`), and a dual-TFM .NET 10/11 test fixture (`tests/fixtures/dotnet-smoke/`),
- Added the Codebelt build-once release lifecycle (`.github/workflows/pr.yml`, `container.yml`, `release.yml`, `deploy.yml`) with native AMD64 and ARM64 verification. Each architecture is exported once with an embedded BuildKit SPDX SBOM and SLSA provenance, then assembled offline into one multi-architecture OCI index without rebuilding. Verified outputs are retained as GitHub Actions artifacts, and the draft GitHub Release carries the release evidence,
- Added human-approved Docker Hub distribution (`docker.io/codebeltnet/soveraign`) through the `Production` environment. Stable releases publish `MAJOR`, `MAJOR.MINOR`, and `MAJOR.MINOR.PATCH` tags (`0`, `0.1`, `0.1.0`), with immutable exact versions, regression-safe floating tags, prerelease isolation, no `latest` tag, GitHub-signed build provenance attestations stored in Docker Hub, and verification of published manifests, digests, and attestations,
- Added the release engineering module (`scripts/SoveraignRelease.psm1`, `scripts/Invoke-SoveraignRelease.ps1`) with offline OCI archive verification and assembly, draft release reconciliation, evidence resolution, and idempotent promotion, plus 100% unit test coverage (`tests/SoveraignRelease.Tests.ps1`, `tests/Invoke-UnitTests.ps1`) and release documentation (`docs/release.md`),
- Added foundational documentation covering governing principles, ubiquitous language, lifecycles, and ADRs (`docs/architecture.md`), the public compatibility contract (`docs/compatibility.md`), official agent runtimes and provider authentication analysis (`docs/runtimes.md`), operations, instance isolation, external kill switch, and file-first backup and restore (`docs/operations.md`), security model and container vs. VM boundaries (`docs/security.md`), manual acceptance testing (`docs/manual-acceptance.md`), staged roadmap and non-goals (`docs/roadmap.md`), and repository governance (`AGENTS.md`, `README.md`, `SECURITY.md`, `LICENSE`).

[0.1.0]: https://github.com/codebeltnet/soveraign/releases/tag/v0.1.0
