# Release Engineering and Distribution

**GitHub for engineering and release evidence. Docker Hub for distribution. Semantic versions as the public contract. Digests for integrity.**

Soveraign follows the established Codebelt build-once, promote-verified-artifact lifecycle used by [`codebeltnet/docfx`](https://github.com/codebeltnet/docfx) and [`codebeltnet/csrun`](https://github.com/codebeltnet/csrun). This document is the durable reference for that lifecycle. Do not introduce another release methodology, registry, or tagging scheme.

## 1. Distribution

| Concern | Mechanism |
|---|---|
| Public OCI distribution | Docker Hub only: `docker.io/codebeltnet/soveraign` ([hub.docker.com/r/codebeltnet/soveraign](https://hub.docker.com/r/codebeltnet/soveraign)) |
| Transfer of verified outputs between jobs of one run | GitHub Actions artifacts (short-lived, never a recovery dependency) |
| Durable storage of the verified OCI archive and release evidence | GitHub Release assets |
| Release management and human-controlled publication | GitHub Releases (draft → published) plus the `Production` environment |
| Build provenance and publication evidence | GitHub-signed attestations (`actions/attest`) |
| Integrity and build-once promotion | OCI content digests |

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
| [`release.yml`](../.github/workflows/release.yml) | `v*` tag push | Validates the tag against MinVer and the tagged commit. Runs all quality gates and the native builds. Assembles the two verified archives into one OCI index **without rebuilding** (platform manifest digests preserved byte for byte) and verifies it with `codebeltnet/oci-artifact-verify@v1`. Splits the verified archive into 1 GiB pieces (`soveraign.oci.part000`, …), below GitHub's per-file limit. Signs GitHub build provenance for the index and both platform manifests, then verifies it. Attaches the pieces, archive checksum, release record, and SPDX SBOMs to the draft GitHub Release and verifies every attachment by size and SHA-256 digest. Only then does it delete the run's temporary Actions artifacts. No registry credentials. |
| [`deploy.yml`](../.github/workflows/deploy.yml) | Release `published`, or `workflow_dispatch` from `main` for recovery | Resolves the published release, tag ancestry on `main`, the authoritative `release.yml` run recorded in `soveraign-release.json`, and the release's durable asset inventory. Reconstructs the original archive from the release assets, re-verifies it and its signed build provenance, then, after `Production` approval, promotes it to Docker Hub with Skopeo (`--all --preserve-digests`), records publication evidence, and verifies publication. |

### Durable release assets

The verified multi-architecture OCI archive is a release asset, not a retained workflow artifact. This follows the Codebelt pattern of `codebeltnet/docfx` and `codebeltnet/csrun`:

- `Split` cuts `soveraign.oci.tar` into consecutive pieces of at most 1 GiB (GitHub's per-asset limit is 2 GiB), exports version-aligned Kubernetes deployment assets (`configmap.yml`, `local-storage.yml`, `soveraign.yml` stamped to the exact release image version, `ssh-service.yml`, `ssh-service-tailscale.yml`, `render-manifests.ps1`, and `render-manifests.sh`) and standalone Docker Compose deployment assets (`compose.yml`, `compose.ssh.yml`, and `agent.env.example`, stamped to the exact release image version), and records every piece and deployment asset's name, SHA-256, and size in `soveraign-release.json`. The archive pieces are byte ranges of the verified archive; nothing is recompressed or rebuilt.
- `DraftRelease` refuses to attach pieces or deployment assets that differ from the record. After uploading, it compares every attachment's size and GitHub-computed SHA-256 digest with the verified local file. The temporary Actions artifacts of the run (native archives and the release asset bundle) are deleted only after that verification succeeds. If deletion fails, they simply expire after one day.
- `Restore` downloads each asset of the published release, requires GitHub's asset digest and size to match, checks every piece against the record, and concatenates the pieces. It then requires the reconstructed archive's SHA-256 to match the record, runs the full offline OCI verification, re-derives each SPDX asset from the verified index, and verifies the signed build provenance. Both the `verify` and the `publish` jobs restore independently, so publication never depends on Actions artifact retention.

### Evidence selection

`soveraign-release.json` (attached to the GitHub Release) binds the tag, version, source commit, index and platform digests, SBOM and provenance layer digests, archive checksum and pieces, SBOM checksums, and the release run ID. Deployment refuses evidence unless all of the following hold:

- the release is published and its prerelease flag matches the Semantic Version;
- the tag's commit is on `main`;
- the release record's digest matches the release asset digest and its contents match the resolved identity and the authoritative tag plan;
- the recorded run is a successful `push` of the same tag at the same commit via `.github/workflows/release.yml`;
- the release carries exactly the assets the record lists (OCI archive pieces, checksum, release record, SPDX SBOMs, and version-aligned Kubernetes and Docker Compose deployment assets when recorded), each with a GitHub SHA-256 digest, and each piece and deployment asset's digest and size match the record;
- the reconstructed archive's checksum, the full OCI verification, and the re-derived SBOMs match the record;
- GitHub-signed build provenance for the index and both platform manifests verifies with signer `codebeltnet/soveraign/.github/workflows/release.yml`, source ref `refs/tags/<tag>`, and the source commit; is not from a self-hosted runner; names `docker.io/codebeltnet/soveraign`; and was signed by the recorded release run (`runInvocationURI`).

Evidence from earlier or unrelated runs therefore cannot be selected.

### Recovery

Re-run the failed `deploy.yml` job, or dispatch `deploy.yml` from `main` with the tag. Recovery reconstructs the archive from the durable release assets, so it does not depend on the age of the release run. Promotion is idempotent: matching exact and floating tags are skipped, and the publication attestation is re-created. If a release asset is missing or altered, deployment **fails transparently and never rebuilds**. Publish a new patch release instead.

### Docker Hub repository creation and visibility

Docker Hub creates `codebeltnet/soveraign` on the first authorized push, so no manual repository creation is required. Registry inspection uses the Codebelt rule that only an explicit `MANIFEST_UNKNOWN` or `NAME_UNKNOWN` means absence. Docker Hub, however, answers a pull of a repository that does not exist yet the same way it answers a refused pull: a token without access, then `401`. When inspection is denied, `deploy.yml` therefore resolves the denial with the existing `DOCKERHUB_*` credentials only (no Docker Hub management API, no repository provisioning, no additional credentials):

| Observation | Classification | Result |
|---|---|---|
| Token service rejects the credentials (`401`) | Authentication failure | Fails closed |
| Push-scoped token does not grant `push` on the repository | Authorization failure (cannot publish, and cannot create the repository) | Fails closed |
| `push` granted and the registry reports `NAME_UNKNOWN` | Repository does not exist yet: legitimate first release | Promotion pushes the exact tag, which creates the repository |
| Registry refuses the push-scoped token (`401`/`403`) | Authorization failure | Fails closed |
| `429`, `5xx`, or network failure (token service, registry, or Skopeo) | Transient registry error | Fails closed without changing anything; re-run the job |
| Any other response, including an existing repository that refused the pull | Unproven absence | Fails closed |

A repository that Docker Hub creates automatically **inherits the namespace's default visibility**, which may be private. Public distribution is therefore verified after publication: `VerifyPublished` requests an anonymous pull token and anonymously fetches the exact tag, which must return the verified index digest. If the repository is not public, deployment fails with that explanation. Make the repository public on Docker Hub and re-run the deployment job.

## 4. Attestations

Soveraign distinguishes **build provenance** (who built this content, from which source, in which run) from **publication evidence** (that the verified content was published to Docker Hub).

- **Embedded (Codebelt reference):** every platform manifest carries a BuildKit attestation manifest with an SPDX SBOM and SLSA provenance. Its subject is the platform manifest digest, and the provenance records `SOVERAIGN_VERSION` and `SOVERAIGN_REVISION`. These are included in the index and preserved by digest through promotion.
- **Build provenance, GitHub-signed by the originating run:** `release.yml` runs `actions/attest` for the index digest and both platform manifest digests (subject name `docker.io/codebeltnet/soveraign`, GitHub's documented Docker Hub form). The signer is `release.yml` at `refs/tags/<tag>` and the tagged commit, in the run that built, tested, and assembled the release. No registry credentials exist there, so these attestations are stored in GitHub's attestation store (`push-to-registry: false`). `release.yml` verifies them immediately against the local archive. `deploy.yml` verifies them again against the reconstructed archive before promotion, and against the Docker Hub digests after promotion.
- **The signed index binds the complete embedded SBOM and provenance.** The index lists both platform manifests and both BuildKit attestation manifests by digest. Each attestation manifest lists its complete SPDX SBOM and SLSA provenance layers by digest. A signature over the index digest therefore covers every one of those bytes. The release record pins the SBOM and provenance layer digests. Deployment requires each SPDX release asset to be byte-identical to the predicate re-derived from the verified index.
- **Publication evidence, GitHub-signed by deployment:** after promotion, `deploy.yml` attests the index digest with the in-toto release predicate (`https://in-toto.io/attestation/release/v0.1`, `purl` `pkg:docker/codebeltnet/soveraign@<version>`) and `push-to-registry: true`. It is stored in Docker Hub (OCI referrers) and in GitHub's attestation store. Deployment never re-signs build provenance.
- Registry credentials are written once to `~/.docker/config.json`, which is where `actions/attest` reads them. They remain available for promotion, attestation, and verification, and are removed only by the final `always()` step. (In v0.1.0, credentials were removed before attestation ran.)
- Release acceptance runs `gh attestation verify` against the published Docker Hub digests for build provenance (signer `release.yml`, source ref, source commit, three subjects). It also verifies publication evidence (signer `deploy.yml`, release predicate type), both from the registry (`--bundle-from-oci`) and from GitHub's store. All checks deny self-hosted runners.
- GitHub-signed SBOM attestations are not used. See the decision record below.

### Decision record: no standalone GitHub-signed SBOM attestation (v0.1.0)

Status: **accepted**. The investigation is closed. Accepting GitHub's SBOM predicate limit is a conscious engineering decision.

- **Limit:** GitHub's attestation service (`actions/attest`) rejects SBOM predicates larger than **16,777,216 bytes** (16 MiB).
- **Measured:** the original v0.1.0 SPDX 2.3 document generated by BuildKit's Syft scanner (Syft 1.57.2) is **34,608,822 bytes** (linux/amd64; linux/arm64 is within 0.2%). It is already compact JSON. Roughly two thirds of it is file-level inventory: 26,500 file entries with SHA1 and SHA256 digests, plus their package and document relationships. Licence texts account for about 0.02 MiB.
- **Smallest supported SPDX:** the smallest document tested with Syft's own supported configuration (`file.metadata.selection: none`, `relationships.package-file-ownership: false`) is **18,984,489 bytes**, which is still over the limit. Syft offers no setting to omit CPEs or evident-by relationships, and no package-only SPDX mode.
- **Rejected:** that reduced form keeps every package identity, version, PURL, licence, package checksum, and package-to-package relationship. However, it **introduces placeholder checksums and loses meaningful integrity information**. It drops real file digests, dpkg file ownership, and 253 package verification codes. It also emits zero-filled placeholder SHA1 checksums for the 6,733 files that remain, because SPDX 2.3 requires a file SHA1. Attesting placeholder integrity data is unacceptable.
- **Alternative not adopted:** **CycloneDX is a possible future alternative but is not justified today.** Syft's CycloneDX JSON with the same configuration is 8,880,701 bytes. It has no file components and preserves the package dependency graph. However, it would need a second scanner invocation and a second SBOM format, and it does not carry package checksums.
- **Not done:** no standalone GitHub-signed SBOM predicate is restored, no additional scanner invocation runs, no CycloneDX document is generated, and no custom SBOM transformation is applied.
- **What remains authoritative:** the complete embedded SPDX SBOM of each platform manifest. It is stored in the BuildKit attestation manifest and carried in the OCI index by digest, so it is covered by the GitHub-signed build provenance for the index (see above). The same complete SPDX documents (`soveraign.amd64.spdx.json`, `soveraign.arm64.spdx.json`) are attached to the GitHub Release as verified release assets. Their SHA-256 checksums are recorded in `soveraign-release.json`. `deploy.yml` re-derives them from the verified index and compares them before promotion.
- **Revisit only if** upstream tooling gains a supported package-oriented SPDX mode, GitHub raises the limit, or a concrete consumer requirement for a GitHub-signed SBOM attestation arises.

Consumers can verify with:

```bash
# Build provenance, signed by the tagged release run
gh attestation verify oci://docker.io/codebeltnet/soveraign:0.1.0 --repo codebeltnet/soveraign \
  --signer-workflow codebeltnet/soveraign/.github/workflows/release.yml --source-ref refs/tags/v0.1.0
# Publication evidence, signed by the approved deployment and stored in Docker Hub
gh attestation verify oci://docker.io/codebeltnet/soveraign:0.1.0 --repo codebeltnet/soveraign \
  --signer-workflow codebeltnet/soveraign/.github/workflows/deploy.yml \
  --predicate-type https://in-toto.io/attestation/release/v0.1 --bundle-from-oci
# Complete embedded SPDX SBOM
docker buildx imagetools inspect docker.io/codebeltnet/soveraign:0.1.0 --format '{{ json .SBOM }}'
```

No Cosign, Notary, or additional signing infrastructure is used.

## 5. Operator Prerequisites

These are manual administration steps. The repository cannot verify them:

1. Create the GitHub environment **`Production`** with required reviewers. Add the environment secrets **`DOCKERHUB_USERNAME`** and **`DOCKERHUB_TOKEN`**. These match the names used by docfx and csrun. For the first release, the token must be allowed to create repositories in the `codebeltnet` namespace, because Docker Hub creates `codebeltnet/soveraign` on the first push. Later releases need Read & Write access to `codebeltnet/soveraign`. No manual Docker Hub repository creation is required.
2. After the first deployment, confirm that `codebeltnet/soveraign` is public. A repository created automatically inherits the namespace's default visibility. `deploy.yml` verifies anonymous pulls and fails, with instructions, if the repository is private.
3. Recommended: add `Required quality gate` as a required status check on the `main` ruleset.
4. Recommended: configure a Docker Hub immutable-tag rule for exact versions only (for example `^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$`). Do not include floating tags or `sha256-*` attestation tags. The rule can be added once the repository exists.
5. Recommended: enable GitHub immutable releases.

## 6. Releasing

1. Merge the release pull request to `main`.
2. Create and push the annotated tag on the merged commit: `git tag -a v0.1.0 -m v0.1.0 && git push origin v0.1.0`.
3. Wait for `Release Flow` to finish, then review the draft GitHub Release and its run summary (digests and planned tags).
4. Publish the draft release. Then approve the `Production` deployment of `Deploy Docker Hub images`.
5. Confirm that the deployment summary reports the release as distributed.

### One-time v0.1.0 exception

The original `v0.1.0` tag (`ed46e55`) never completed distribution: run [46758266191](https://github.com/codebeltnet/soveraign/actions/runs/46758266191) failed at attestation, and no GitHub Release or Docker Hub image exists. As a one-time exception to exact-version immutability, the operator deletes and re-creates `v0.1.0` on the merged commit. The workflows provide no retagging or release-overwrite capability. Exact versions are otherwise never reused.
