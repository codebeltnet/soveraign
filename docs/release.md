# Release Engineering and Distribution

**GitHub for engineering and release evidence. Docker Hub for distribution. Semantic versions as the public contract. Digests for integrity.**

Soveraign follows the established Codebelt build-once, promote-verified-artifact lifecycle used by [`codebeltnet/docfx`](https://github.com/codebeltnet/docfx) and [`codebeltnet/csrun`](https://github.com/codebeltnet/csrun). This document is the durable reference for that lifecycle. Do not introduce another release methodology, registry, or tagging scheme.

## 1. Distribution

| Concern | Mechanism |
|---|---|
| Public OCI distribution | Docker Hub only: `docker.io/codebeltnet/soveraign` ([hub.docker.com/r/codebeltnet/soveraign](https://hub.docker.com/r/codebeltnet/soveraign)) |
| Temporary storage and transfer of verified build outputs | GitHub Actions artifacts |
| Release management and human-controlled publication | GitHub Releases (draft → published) plus the `Production` environment |
| Integrity, attestation, and build-once promotion | OCI content digests |

GHCR is not part of the lifecycle. No intermediate registry is used. Public consumers pull without GitHub accounts, PATs, or GHCR credentials, subject to Docker Hub's normal rate limits:

```bash
docker pull codebeltnet/soveraign:0.1.0
```

## 2. Semantic Versions and OCI Tags

MinVer (`minver-cli` in `.config/dotnet-tools.json`, `--tag-prefix v`) is the only source of version information. A release tag must be `v` followed by the MinVer-calculated Semantic Version, without build metadata.

| Release | Docker Hub tags |
|---|---|
| `v0.1.0` | `0`, `0.1`, `0.1.0` |
| `v0.1.2` | `0`, `0.1`, `0.1.2` |
| `v0.2.0` | `0`, `0.2`, `0.2.0` |
| `v1.0.0` | `1`, `1.0`, `1.0.0` |
| `v0.2.0-rc.1` | `0.2.0-rc.1` only |

Rules (implemented in `Get-SoveraignTagPlan` and enforced by tests):

- All tags of a release reference the same verified multi-architecture OCI index.
- **Exact version tags are immutable.** If an exact tag already references a different digest, promotion fails. The same digest counts as an idempotent retry.
- **Minor and major tags float** within their range. They move only forward: if a floating tag already references a newer stable version (read from the index's `org.opencontainers.image.version` annotation), it is retained, so recovering an older release never regresses it. Unidentified content under a floating tag fails closed.
- **Prereleases** publish only their complete version and never update floating tags.
- `latest` is never published.
- Commit hashes, run IDs, timestamps, and digests are never product version tags. No architecture-specific staging tags are published.

Docker Hub may list `sha256-<digest>` entries created by registry-stored attestations (the OCI referrers tag fallback). They are registry-managed attestation metadata, not product versions.

## 3. Lifecycle

| Workflow | Trigger | Responsibility |
|---|---|---|
| [`pr.yml`](../.github/workflows/pr.yml) | Pull request to `main` | actionlint, Pester unit and contract tests with 100% release-tooling coverage (Linux and Windows), native container verification, `Required quality gate`. Uploads metadata only. No credentials. |
| [`container.yml`](../.github/workflows/container.yml) | Reusable | Builds each architecture once on its native runner (`ubuntu-26.04`, `ubuntu-26.04-arm`) and exports an OCI archive with BuildKit SPDX SBOM and SLSA provenance. Loads that exact archive, runs the container smoke tests (all six runtimes), and verifies the archive (blob integrity, platform, labels, SBOM, provenance subject, and build identity). Records the native verification. Archives are uploaded only for tag pushes (1-day retention). |
| [`release.yml`](../.github/workflows/release.yml) | `v*` tag push | Validates the tag against MinVer and the tagged commit. Runs all quality gates and the native builds. Assembles the two verified archives into one OCI index **without rebuilding** (platform manifest digests preserved byte for byte), verifies it with `codebeltnet/oci-artifact-verify@v1`, and retains `soveraign-release` (OCI archive, checksum, release record, SBOMs) as a 30-day Actions artifact. Creates or reconciles the draft GitHub Release with lightweight evidence. No registry credentials. |
| [`deploy.yml`](../.github/workflows/deploy.yml) | Release `published`, or `workflow_dispatch` from `main` for recovery | Resolves the published release, tag ancestry on `main`, and the authoritative `release.yml` run recorded in `soveraign-release.json`. Downloads the retained artifact by run ID, re-verifies it, then, after `Production` approval, promotes it to Docker Hub with Skopeo (`--all --preserve-digests`), attests it, and verifies publication. |

### Evidence selection

`soveraign-release.json` (attached to the GitHub Release) binds the tag, version, source commit, index and platform digests, archive checksum, SBOM checksums, and the release run ID. Deployment refuses evidence unless all of the following hold:

- the release is published and its prerelease flag matches the Semantic Version;
- the tag's commit is on `main`;
- the release record's digest matches the release asset digest and its contents match the resolved identity and the authoritative tag plan;
- the recorded run is a successful `push` of the same tag at the same commit via `.github/workflows/release.yml`;
- the downloaded artifact's record is byte-identical to the published record, and the archive checksum and full OCI verification match.

Evidence from earlier or unrelated runs therefore cannot be selected.

### Recovery

Re-run the failed `deploy.yml` job, or dispatch `deploy.yml` from `main` with the tag. Promotion is idempotent: matching exact and floating tags are skipped, and attestations are re-created. If the retained artifact has expired or is unavailable, deployment **fails transparently and never rebuilds**. Publish a new patch release instead.

## 4. Attestations

- **Embedded (Codebelt reference):** every platform manifest carries a BuildKit attestation manifest with an SPDX SBOM and SLSA provenance. Its subject is the platform manifest digest, and the provenance records `SOVERAIGN_VERSION` and `SOVERAIGN_REVISION`. These are included in the index and preserved by digest through promotion.
- **GitHub-signed:** after promotion, `deploy.yml` runs `actions/attest` with `push-to-registry: true` for the index digest and each platform manifest digest, using subject name `docker.io/codebeltnet/soveraign` (GitHub's documented Docker Hub form). Attestations are stored both in Docker Hub (OCI referrers) and in GitHub's attestation store.
- Registry credentials are written once to `~/.docker/config.json`, which is where `actions/attest` reads them. They remain available for promotion, attestation, and verification, and are removed only by the final `always()` step. (In v0.1.0, credentials were removed before attestation ran.)
- Release acceptance runs `gh attestation verify` for all three subjects, both from the registry (`--bundle-from-oci`) and from GitHub's store, with signer workflow `codebeltnet/soveraign/.github/workflows/deploy.yml`.
- GitHub-signed SBOM attestations are not used. See the decision record below.

### Decision record: no GitHub-signed SBOM attestation (v0.1.0)

- **Limit:** `actions/attest` rejects SBOM files larger than 16,777,216 bytes (16 MiB).
- **Measured:** the v0.1.0 SPDX 2.3 document generated by BuildKit's Syft scanner (Syft 1.57.2) is 34,608,822 bytes (linux/amd64; linux/arm64 is within 0.2%). It is already compact JSON. Roughly two thirds of it is file-level inventory: 26,500 file entries with SHA1 and SHA256 digests, plus their package and document relationships. Licence texts account for about 0.02 MiB.
- **Smallest supported SPDX:** Syft's own configuration (`file.metadata.selection: none`, `relationships.package-file-ownership: false`) produces 18,984,489 bytes, which is still over the limit. Syft offers no setting to omit CPEs or evident-by relationships, and no package-only SPDX mode.
- **Rejected:** that reduced form keeps every package identity, version, PURL, licence, package checksum, and package-to-package relationship. However, it loses real file digests, dpkg file ownership, and 253 package verification codes. It also emits zero-filled placeholder SHA1 checksums for the 6,733 files that remain, because SPDX 2.3 requires a file SHA1. Attesting placeholder integrity data is unacceptable. Shrinking the document further would require custom post-processing, which is out of scope.
- **Alternative not adopted:** Syft's CycloneDX JSON with the same configuration is 8,880,701 bytes. It has no file components and preserves the package dependency graph. It is a possible future option, but it is not justified at present: it would need a second scanner invocation and a second SBOM format, and it does not carry package checksums.
- **What remains authoritative:** the complete embedded SPDX SBOM of each platform manifest. It is stored in the BuildKit attestation manifest, carried in the OCI index by digest, and covered by the GitHub-signed build provenance attestations for the index and both platform manifests. The same SPDX documents (`soveraign.amd64.spdx.json`, `soveraign.arm64.spdx.json`) are attached to the GitHub Release. Their SHA-256 checksums are recorded in `soveraign-release.json` and re-verified by `deploy.yml` before promotion.
- **Revisit only if** upstream tooling gains a supported package-oriented SPDX mode, GitHub raises the limit, or a concrete consumer requirement for a GitHub-signed SBOM attestation arises.

Consumers can verify with:

```bash
gh attestation verify oci://docker.io/codebeltnet/soveraign:0.1.0 --repo codebeltnet/soveraign
docker buildx imagetools inspect docker.io/codebeltnet/soveraign:0.1.0 --format '{{ json .SBOM }}'
```

No Cosign, Notary, or additional signing infrastructure is used.

## 5. Operator Prerequisites

These are manual administration steps. The repository cannot verify them:

1. Create the **public** Docker Hub repository `codebeltnet/soveraign` before the first deployment. Registry inspection fails closed on authorization errors, and auto-created repositories may default to private.
2. Create the GitHub environment **`Production`** with required reviewers. Add the environment secrets **`DOCKERHUB_USERNAME`** and **`DOCKERHUB_TOKEN`** (a Read & Write access token scoped to `codebeltnet/soveraign`). These match the names used by docfx and csrun.
3. Recommended: add `Required quality gate` as a required status check on the `main` ruleset.
4. Recommended: configure a Docker Hub immutable-tag rule for exact versions only (for example `^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$`). Do not include floating tags or `sha256-*` attestation tags.
5. Recommended: enable GitHub immutable releases.

## 6. Releasing

1. Merge the release pull request to `main`.
2. Create and push the annotated tag on the merged commit: `git tag -a v0.1.0 -m v0.1.0 && git push origin v0.1.0`.
3. Wait for `Release Flow` to finish, then review the draft GitHub Release and its run summary (digests and planned tags).
4. Publish the draft release. Then approve the `Production` deployment of `Deploy Docker Hub images`.
5. Confirm that the deployment summary reports the release as distributed.

### One-time v0.1.0 exception

The original `v0.1.0` tag (`ed46e55`) never completed distribution: run [46758266191](https://github.com/codebeltnet/soveraign/actions/runs/46758266191) failed at attestation, and no GitHub Release or Docker Hub image exists. As a one-time exception to exact-version immutability, the operator deletes and re-creates `v0.1.0` on the merged commit. The workflows provide no retagging or release-overwrite capability. Exact versions are otherwise never reused.
