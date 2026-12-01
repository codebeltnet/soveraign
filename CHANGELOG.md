# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - 2026-12-05

### Added

- Added the curated Ubuntu 26.04 LTS multi-architecture (`linux/amd64` and `linux/arm64`) engineering image (`docker/Dockerfile`) with .NET 10 LTS and .NET 11 STS SDKs, PowerShell 7, Node.js LTS, Python 3, `uv`, Go, native build tooling, curated terminal developer tools, Docker CLI/Buildx/Compose, `kubectl`, `helm`, and passwordless in-container `sudo` for the dedicated non-root `agent` user (`1000:1000`),
- Added unified post-deployment official agent runtime provisioning (`soveraign-install-runtime`) supporting independent installation, updates, and safe idempotent identity-first attribution configuration (`Attribute the identity, not the intelligence`) for `codex`, `claude`, `antigravity`, `opencode`, `copilot`, and `freebuff` from their official upstream channels into persistent `/home/agent` without bundling vendor runtimes in the OCI image,
- Added non-root container initialization (`docker/entrypoint.sh`), sensible shell/`tmux`/Starship/PowerShell defaults (`docker/skel/`), runtime agent identity configuration without image rebuilds, and an instance-scoped persistent Docker Compose configuration (`docker/compose.yaml`) with example configurations (`examples/`),
- Added standalone MinVer semantic versioning (`.config/dotnet-tools.json` with `minver-cli`), PowerShell 7 build/version/tag/smoke-test automation (`scripts/`), Pester 5 contract tests (`tests/Soveraign.Tests.ps1`), and a dual-TFM .NET 10/11 test fixture (`tests/fixtures/dotnet-smoke/`),
- Added native AMD64 and ARM64 GitHub Actions CI, build-once multi-architecture OCI release, SPDX SBOM and provenance attestation, and manual promotion workflows (`.github/workflows/`),
- Added foundational documentation covering governing principles, ubiquitous language, lifecycles, and ADRs (`docs/architecture.md`), public compatibility contract (`docs/compatibility.md`), official agent runtimes and provider authentication/delegation analysis (`docs/runtimes.md`), operations, instance isolation, external kill switch, and file-first backup/restore (`docs/operations.md`), security model and container vs. VM boundaries (`docs/security.md`), manual acceptance testing (`docs/manual-acceptance.md`), and staged roadmap and non-goals (`docs/roadmap.md`).
