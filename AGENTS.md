# Repository Instructions

## Mission and Boundaries

Soveraign is a sovereign, self-hosted, identity-first foundation for persistent digital colleagues.

- Keep the repository completely independent of any specific agent identity, personal credentials, private hostnames, or deployment topology.
- Never commit secrets, OAuth tokens, API keys, SSH private keys, or personal agent configuration.
- Prefer established technologies, minimal coherent implementations, and explicit documentation over speculative abstractions.
- Do not implement out-of-scope components (orchestration platforms, identity providers, distributed memory services, REST APIs, web dashboards, custom agent runtimes, or multiple OCI image variants) unless explicitly approved.

## Engineering Conventions

- **Primary automation:** PowerShell 7 (`pwsh`) with `Set-StrictMode -Version Latest` and `$ErrorActionPreference = 'Stop'`.
- **Versioning:** Standalone `minver-cli` managed via `.config/dotnet-tools.json` with `--tag-prefix v`. Do not add a placeholder `.csproj` solely for version calculation.
- **Image foundation:** Maintain one curated Ubuntu 26.04 LTS (`ubuntu:26.04`) image supporting native `linux/amd64` and `linux/arm64`.
- **Native architecture discipline:** Verify native `amd64` and `arm64` support for every included tool and runtime. Never silently substitute emulation or unofficial builds.
- **Third-party runtime licensing:** Verify redistribution rights before bundling any agent runtime in `docker/Dockerfile`. Where redistribution is restricted or impractical, use `docker/scripts/soveraign-install-runtime` and document it in `docs/runtimes.md`.
- **Compatibility contract:** Preserve documented environment variables, persistent-state layout, entrypoint behavior, and operational commands described in `docs/compatibility.md`. Breaking changes require a major release and migration notes.

## Git and CI/CD Policy

- **Branch workflow:** All changes must be prepared on a feature branch and merged via pull request. Never push directly to `main`.
- **Runner policy:** Use explicit, fixed GitHub runner versions (`ubuntu-26.04`, `ubuntu-26.04-arm`, `windows-2025`). Never use floating `ubuntu-latest` or `windows-latest` labels.
- **Native verification:** Build and test `linux/amd64` and `linux/arm64` on native runners; do not rely on QEMU for release verification.
- **Build-once promotion:** Assemble multi-architecture OCI manifests from verified architecture-specific digests and promote verified digests without rebuilding.
- **Action pinning:** Pin external GitHub Actions by full commit SHA with a trailing version comment.
- **Registry visibility:** Keep image publication private (`ghcr.io/codebeltnet/soveraign`) unless explicitly authorized to make artifacts public.
- **No automatic production updates:** Releases create draft GitHub Releases and require explicit human approval for promotion.

## Verification

Before submitting a pull request:

1. Run unit and contract tests: `pwsh -NoProfile -Command "Invoke-Pester ./tests/Soveraign.Tests.ps1 -Output Detailed"`
2. Verify version calculation: `pwsh -NoProfile -File ./scripts/Get-SoveraignVersion.ps1`
3. Build and smoke-test the container natively on the current architecture:
   - `pwsh -NoProfile -File ./scripts/Build-SoveraignImage.ps1 -Load`
   - `pwsh -NoProfile -File ./scripts/Test-SoveraignContainer.ps1 -ImageTag <built-tag>`
4. Lint GitHub Actions workflows with `actionlint` where available.
