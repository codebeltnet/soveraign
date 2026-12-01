# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - 2026-12-05

### Added

- Added the curated Ubuntu 26.04 LTS multi-architecture (`linux/amd64` and `linux/arm64`) development image (`docker/Dockerfile`) with .NET 10 LTS and .NET 11 STS SDKs, PowerShell 7, Node.js LTS, Python 3, `uv`, Go, native build tooling, curated terminal developer tools, Docker CLI/Buildx/Compose, `kubectl`, and `helm`,
- Added pre-installed official open-source and redistributable agent runtimes (`codex`, `opencode`, `copilot`, and `freebuff`) alongside an explicit post-deployment installer (`soveraign-install-runtime`) for proprietary runtimes (`claude` and `antigravity`),
- Added non-root container initialization (`docker/entrypoint.sh`), sensible shell/tmux/Starship/PowerShell defaults (`docker/skel/`), runtime agent identity configuration without image rebuilds, and a minimal persistent Docker Compose deployment (`docker/compose.yaml`) with example configurations (`examples/`),
- Added standalone MinVer semantic versioning (`.config/dotnet-tools.json` with `minver-cli`), PowerShell 7 build/version/tag/smoke-test automation (`scripts/`), Pester 5 contract tests (`tests/Soveraign.Tests.ps1`), and a dual-TFM .NET 10/11 test fixture (`tests/fixtures/dotnet-smoke/`),
- Added native AMD64 and ARM64 GitHub Actions CI, build-once multi-architecture OCI release, SPDX SBOM and provenance attestation, and manual promotion workflows (`.github/workflows/`),
- Added foundational documentation covering architecture and ubiquitous language (`docs/architecture.md`), public compatibility contract (`docs/compatibility.md`), agent runtimes and licensing (`docs/runtimes.md`), operations and persistence (`docs/operations.md`), security model (`docs/security.md`), manual acceptance testing (`docs/manual-acceptance.md`), and roadmap (`docs/roadmap.md`).
