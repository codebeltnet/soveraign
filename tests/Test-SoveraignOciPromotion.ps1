#requires -Version 7.4
# Real, credential-free Skopeo integration test for Soveraign OCI archive assembly and promotion.
# Executes unmocked Skopeo under an unprivileged Linux account against a disposable local registry,
# verifying multi-architecture index, platform manifest, and embedded attestation digest preservation.
[CmdletBinding()]
param(
    [string] $RegistryImage = 'public.ecr.aws/docker/library/registry:2',
    [string] $RegistryEndpoint
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $IsLinux) {
    throw 'Test-SoveraignOciPromotion.ps1 requires Linux with native Skopeo.'
}

$uid = [int](& id -u).Trim()
if ($LASTEXITCODE -ne 0 -or $uid -eq 0) {
    throw "OCI promotion integration test must run as an unprivileged user (current UID: $uid)."
}
$userName = (& id -un).Trim()

$skopeoVersion = (& skopeo --version).Trim()
if ($LASTEXITCODE -ne 0 -or -not $skopeoVersion) {
    throw 'Native skopeo is required for the OCI promotion integration test.'
}
Write-Host "Running real Skopeo OCI promotion integration test as '$userName' (uid=$uid) with $skopeoVersion."

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
Import-Module (Join-Path $repoRoot 'scripts/SoveraignRelease.psm1') -Force

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$canonicalSource = 'https://github.com/codebeltnet/soveraign'
$ociIndexType = 'application/vnd.oci.image.index.v1+json'
$ociManifestType = 'application/vnd.oci.image.manifest.v1+json'

function ConvertTo-CompactBytes {
    param($InputObject)
    if ($InputObject -is [byte[]]) { return , $InputObject }
    if ($InputObject -is [string]) { return , $utf8NoBom.GetBytes($InputObject) }
    , $utf8NoBom.GetBytes((ConvertTo-Json -InputObject $InputObject -Compress -Depth 64))
}

function Get-Sha256Digest {
    param([byte[]] $Bytes)
    'sha256:' + [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function New-Descriptor {
    param([string] $MediaType, [byte[]] $Bytes, [System.Collections.IDictionary] $Extra = @{})
    $descriptor = [ordered]@{ mediaType = $MediaType; digest = (Get-Sha256Digest $Bytes); size = $Bytes.Length }
    foreach ($key in $Extra.Keys) { $descriptor[$key] = $Extra[$key] }
    $descriptor
}

function New-MinimalGzipLayer {
    param([string] $Seed)
    $raw = [System.IO.MemoryStream]::new()
    try {
        $writer = [System.Formats.Tar.TarWriter]::new($raw, [System.Formats.Tar.TarEntryFormat]::Ustar, $true)
        try {
            $payload = $utf8NoBom.GetBytes($Seed)
            $entry = [System.Formats.Tar.UstarTarEntry]::new([System.Formats.Tar.TarEntryType]::RegularFile, 'soveraign-test.txt')
            $entry.ModificationTime = [DateTimeOffset]::FromUnixTimeSeconds(0)
            $entry.Mode = [System.IO.UnixFileMode]'UserRead, UserWrite, GroupRead, OtherRead'
            $entry.DataStream = [System.IO.MemoryStream]::new($payload)
            $writer.WriteEntry($entry)
        }
        finally { $writer.Dispose() }
        $compressed = [System.IO.MemoryStream]::new()
        try {
            $gzip = [System.IO.Compression.GZipStream]::new($compressed, [System.IO.Compression.CompressionMode]::Compress, $true)
            try {
                $rawBytes = $raw.ToArray()
                $gzip.Write($rawBytes, 0, $rawBytes.Length)
            }
            finally { $gzip.Dispose() }
            return , $compressed.ToArray()
        }
        finally { $compressed.Dispose() }
    }
    finally { $raw.Dispose() }
}

function New-SyntheticOciArchive {
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string[]] $Architectures,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $Revision,
        [switch] $Release,
        [switch] $IncludeDirectories
    )

    $blobs = [ordered]@{}
    $descriptors = [System.Collections.Generic.List[object]]::new()
    foreach ($arch in $Architectures) {
        $layerBytes = New-MinimalGzipLayer -Seed "soveraign-$Version-$arch-$Revision"
        $blobs[(Get-Sha256Digest $layerBytes)] = $layerBytes

        $config = [ordered]@{
            architecture = $arch
            os           = 'linux'
            rootfs       = [ordered]@{ type = 'layers'; diff_ids = @((Get-Sha256Digest $layerBytes)) }
            config       = [ordered]@{
                Labels = [ordered]@{
                    'org.opencontainers.image.version'  = $Version
                    'org.opencontainers.image.revision' = $Revision
                    'org.opencontainers.image.source'   = $canonicalSource
                }
            }
        }
        $configBytes = ConvertTo-CompactBytes $config
        $blobs[(Get-Sha256Digest $configBytes)] = $configBytes

        $manifest = [ordered]@{
            schemaVersion = 2
            mediaType     = $ociManifestType
            config        = New-Descriptor 'application/vnd.oci.image.config.v1+json' $configBytes
            layers        = @(New-Descriptor 'application/vnd.oci.image.layer.v1.tar+gzip' $layerBytes)
        }
        $manifestBytes = ConvertTo-CompactBytes $manifest
        $manifestDigest = Get-Sha256Digest $manifestBytes
        $blobs[$manifestDigest] = $manifestBytes

        $subject = @([ordered]@{ name = "pkg:docker/codebeltnet/soveraign@$Version"; digest = [ordered]@{ sha256 = $manifestDigest.Substring(7) } })
        $sbomBytes = ConvertTo-CompactBytes ([ordered]@{
                _type         = 'https://in-toto.io/Statement/v1'
                predicateType = 'https://spdx.dev/Document'
                subject       = $subject
                predicate     = [ordered]@{ spdxVersion = 'SPDX-2.3'; packages = @([ordered]@{ name = "soveraign-$arch" }) }
            })
        $provBytes = ConvertTo-CompactBytes ([ordered]@{
                _type         = 'https://in-toto.io/Statement/v1'
                predicateType = 'https://slsa.dev/provenance/v1'
                subject       = $subject
                predicate     = [ordered]@{
                    buildDefinition = [ordered]@{
                        externalParameters = [ordered]@{
                            request = [ordered]@{
                                args = [ordered]@{
                                    'build-arg:SOVERAIGN_VERSION'  = $Version
                                    'build-arg:SOVERAIGN_REVISION' = $Revision
                                }
                            }
                        }
                    }
                }
            })
        $attConfigBytes = ConvertTo-CompactBytes '{}'
        $blobs[(Get-Sha256Digest $sbomBytes)] = $sbomBytes
        $blobs[(Get-Sha256Digest $provBytes)] = $provBytes
        $blobs[(Get-Sha256Digest $attConfigBytes)] = $attConfigBytes

        $attestation = [ordered]@{
            schemaVersion = 2
            mediaType     = $ociManifestType
            artifactType  = 'application/vnd.docker.attestation.manifest.v1+json'
            config        = New-Descriptor 'application/vnd.oci.empty.v1+json' $attConfigBytes
            layers        = @(
                (New-Descriptor 'application/vnd.in-toto+json' $sbomBytes @{ annotations = [ordered]@{ 'in-toto.io/predicate-type' = 'https://spdx.dev/Document' } }),
                (New-Descriptor 'application/vnd.in-toto+json' $provBytes @{ annotations = [ordered]@{ 'in-toto.io/predicate-type' = 'https://slsa.dev/provenance/v1' } })
            )
            subject       = New-Descriptor $ociManifestType $manifestBytes
        }
        $attBytes = ConvertTo-CompactBytes $attestation
        $attDigest = Get-Sha256Digest $attBytes
        $blobs[$attDigest] = $attBytes

        $descriptors.Add((New-Descriptor $ociManifestType $manifestBytes @{ platform = [ordered]@{ architecture = $arch; os = 'linux' } }))
        $descriptors.Add((New-Descriptor $ociManifestType $attBytes @{
                    annotations = [ordered]@{ 'vnd.docker.reference.digest' = $manifestDigest; 'vnd.docker.reference.type' = 'attestation-manifest' }
                    platform    = [ordered]@{ architecture = 'unknown'; os = 'unknown' }
                }))
    }

    $index = [ordered]@{ schemaVersion = 2; mediaType = $ociIndexType; manifests = $descriptors.ToArray() }
    if ($Release) {
        $index['annotations'] = [ordered]@{
            'org.opencontainers.image.revision' = $Revision
            'org.opencontainers.image.source'   = $canonicalSource
            'org.opencontainers.image.version'  = $Version
        }
    }
    $indexBytes = ConvertTo-CompactBytes $index
    $indexDigest = Get-Sha256Digest $indexBytes
    $blobs[$indexDigest] = $indexBytes

    $layout = [ordered]@{
        schemaVersion = 2
        mediaType     = $ociIndexType
        manifests     = @(New-Descriptor $ociIndexType $indexBytes @{ annotations = [ordered]@{ 'org.opencontainers.image.ref.name' = $Version } })
    }

    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    $stream = [System.IO.File]::Create($Path)
    try {
        $writer = [System.Formats.Tar.TarWriter]::new($stream, [System.Formats.Tar.TarEntryFormat]::Ustar, $true)
        try {
            if ($IncludeDirectories) {
                foreach ($dirName in 'blobs/', 'blobs/sha256/') {
                    $dirEntry = [System.Formats.Tar.UstarTarEntry]::new([System.Formats.Tar.TarEntryType]::Directory, $dirName)
                    $dirEntry.ModificationTime = [DateTimeOffset]::FromUnixTimeSeconds(0)
                    $dirEntry.Mode = [System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute, GroupRead, GroupExecute, OtherRead, OtherExecute'
                    $writer.WriteEntry($dirEntry)
                }
            }
            foreach ($pair in @(@('oci-layout', (ConvertTo-CompactBytes ([ordered]@{ imageLayoutVersion = '1.0.0' }))), @('index.json', (ConvertTo-CompactBytes $layout)))) {
                $entry = [System.Formats.Tar.UstarTarEntry]::new([System.Formats.Tar.TarEntryType]::RegularFile, $pair[0])
                $entry.ModificationTime = [DateTimeOffset]::FromUnixTimeSeconds(0)
                $entry.Mode = [System.IO.UnixFileMode]'UserRead, UserWrite, GroupRead, OtherRead'
                $entry.DataStream = [System.IO.MemoryStream]::new($pair[1])
                $writer.WriteEntry($entry)
            }
            foreach ($digest in $blobs.Keys) {
                $entry = [System.Formats.Tar.UstarTarEntry]::new([System.Formats.Tar.TarEntryType]::RegularFile, "blobs/sha256/$($digest.Substring(7))")
                $entry.ModificationTime = [DateTimeOffset]::FromUnixTimeSeconds(0)
                $entry.Mode = [System.IO.UnixFileMode]'UserRead, UserWrite, GroupRead, OtherRead'
                $entry.DataStream = [System.IO.MemoryStream]::new($blobs[$digest])
                $writer.WriteEntry($entry)
            }
        }
        finally { $writer.Dispose() }
    }
    finally { $stream.Dispose() }

    $indexDigest
}

function Assert-PromotedRegistryContent {
    param(
        [Parameter(Mandatory)][string] $Repository,
        [Parameter(Mandatory)][string[]] $Tags,
        [Parameter(Mandatory)] $VerifiedRelease,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $Revision
    )

    foreach ($tag in $Tags) {
        $manifest = Get-SoveraignRegistryManifest -Reference "${Repository}:${tag}"
        if ($null -eq $manifest -or $manifest.Digest -cne $VerifiedRelease.IndexDigest) {
            throw "Promoted tag '${Repository}:${tag}' digest '$($manifest.Digest)' does not match expected '$($VerifiedRelease.IndexDigest)'."
        }
        $doc = $manifest.Document
        $annotations = $doc['annotations']
        if ($doc['mediaType'] -cne $ociIndexType -or $annotations['org.opencontainers.image.version'] -cne $Version -or $annotations['org.opencontainers.image.revision'] -cne $Revision) {
            throw "Promoted tag '${Repository}:${tag}' lost OCI index release annotations."
        }
        if (@($doc['manifests']).Count -ne 4) {
            throw "Promoted tag '${Repository}:${tag}' expected 4 manifests (2 platforms + 2 attestations); found $(@($doc['manifests']).Count)."
        }
    }

    foreach ($platformKey in 'linux/amd64', 'linux/arm64') {
        $expected = $VerifiedRelease.Platforms[$platformKey]
        $platformManifest = Get-SoveraignRegistryManifest -Reference "${Repository}@$($expected.ManifestDigest)"
        if ($null -eq $platformManifest -or $platformManifest.Digest -cne $expected.ManifestDigest) {
            throw "Promoted $platformKey manifest '$($expected.ManifestDigest)' is missing or altered in registry."
        }
        if ($platformManifest.Document['config']['digest'] -cne $expected.ConfigDigest) {
            throw "Promoted $platformKey config digest mismatch in registry."
        }

        $attestationManifest = Get-SoveraignRegistryManifest -Reference "${Repository}@$($expected.AttestationDigest)"
        if ($null -eq $attestationManifest -or $attestationManifest.Digest -cne $expected.AttestationDigest) {
            throw "Promoted $platformKey attestation manifest '$($expected.AttestationDigest)' is missing or altered in registry."
        }
        $layerDigests = @($attestationManifest.Document['layers'] | ForEach-Object { [string]$_['digest'] })
        if ($expected.SbomDigest -cnotin $layerDigests -or $expected.ProvenanceDigest -cnotin $layerDigests) {
            throw "Promoted $platformKey attestation manifest lost embedded SBOM or provenance layer digest."
        }
    }
}

$workDir = Join-Path ([System.IO.Path]::GetTempPath()) "soveraign-oci-int-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $workDir -Force | Out-Null

$containerName = $null
$registriesDir = Join-Path $HOME '.config/containers'
$registriesConfPath = Join-Path $registriesDir 'registries.conf'
$previousRegistriesConf = if (Test-Path -LiteralPath $registriesConfPath -PathType Leaf) { [System.IO.File]::ReadAllBytes($registriesConfPath) } else { $null }

try {
    if (-not $RegistryEndpoint) {
        $containerName = "soveraign-oci-reg-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        $null = & docker run -d --rm --name $containerName -p 127.0.0.1:0:5000 $RegistryImage
        if ($LASTEXITCODE -ne 0) {
            throw "Unable to start disposable local registry container from '$RegistryImage'."
        }
        $portLine = (& docker port $containerName 5000/tcp).Trim()
        if ($LASTEXITCODE -ne 0 -or $portLine -notmatch ':(\d+)$') {
            throw "Unable to resolve published port for disposable registry container '$containerName'."
        }
        $RegistryEndpoint = "127.0.0.1:$($Matches[1])"

        $ready = $false
        for ($attempt = 0; $attempt -lt 30; $attempt++) {
            $probe = Invoke-SoveraignHttpRequest -Uri "http://$RegistryEndpoint/v2/"
            if ($probe.StatusCode -eq 200) {
                $ready = $true
                break
            }
            Start-Sleep -Milliseconds 250
        }
        if (-not $ready) {
            throw "Disposable local registry at 'http://$RegistryEndpoint/v2/' did not become ready."
        }
    }
    Write-Host "Using disposable local registry at $RegistryEndpoint."

    New-Item -ItemType Directory -Path $registriesDir -Force | Out-Null
    $conf = @"
unqualified-search-registries = []

[[registry]]
location = "$RegistryEndpoint"
insecure = true
"@
    Set-Content -LiteralPath $registriesConfPath -Value $conf -Encoding utf8NoBOM

    $rev1 = '1111111111111111111111111111111111111111'
    $rev2 = '2222222222222222222222222222222222222222'
    $repo = "$RegistryEndpoint/codebeltnet/soveraign"

    # Scenario 1: Production assembly (New-SoveraignReleaseArchive) + unmocked Skopeo promotion (0.1.0 -> 0.1.0 retry -> 0.2.0 -> 0.1.0 non-regression).
    $amd1Path = Join-Path $workDir 'v010/soveraign.amd64.oci.tar'
    $arm1Path = Join-Path $workDir 'v010/soveraign.arm64.oci.tar'
    $null = New-SyntheticOciArchive -Path $amd1Path -Architectures @('amd64') -Version '0.1.0' -Revision $rev1 -IncludeDirectories
    $null = New-SyntheticOciArchive -Path $arm1Path -Architectures @('arm64') -Version '0.1.0' -Revision $rev1 -IncludeDirectories
    $amd1 = Test-SoveraignPlatformArchive -Path $amd1Path -Architecture amd64 -Version '0.1.0' -Revision $rev1
    $arm1 = Test-SoveraignPlatformArchive -Path $arm1Path -Architecture arm64 -Version '0.1.0' -Revision $rev1
    $assembled1 = New-SoveraignReleaseArchive -Inputs @($amd1, $arm1) -OutputPath (Join-Path $workDir 'v010/soveraign.oci.tar') -Version '0.1.0' -Revision $rev1
    $verified1 = Test-SoveraignReleaseArchive -Path $assembled1.Path -Version '0.1.0' -Revision $rev1 -ExpectedIndexDigest $assembled1.IndexDigest -ExpectedSha256 $assembled1.Sha256

    $promoted1 = Publish-SoveraignImage -ArchivePath $assembled1.Path -Version '0.1.0' -IndexDigest $assembled1.IndexDigest -Repository $repo
    if ((@($promoted1 | ForEach-Object action) -join ',') -cne 'Publish,Publish,Publish') {
        throw "Expected initial promotion actions 'Publish,Publish,Publish'; got '$(@($promoted1 | ForEach-Object action) -join ',')'."
    }
    Assert-PromotedRegistryContent -Repository $repo -Tags @('0.1.0', '0.1', '0') -VerifiedRelease $verified1 -Version '0.1.0' -Revision $rev1
    Write-Host "Verified Scenario 1a: promoted 0.1.0, 0.1, 0 with exact multi-arch index ($($assembled1.IndexDigest)), platform manifests, and embedded attestations."

    $retry1 = Publish-SoveraignImage -ArchivePath $assembled1.Path -Version '0.1.0' -IndexDigest $assembled1.IndexDigest -Repository $repo
    if ((@($retry1 | ForEach-Object action) -join ',') -cne 'Current,Current,Current') {
        throw "Expected idempotent recovery actions 'Current,Current,Current'; got '$(@($retry1 | ForEach-Object action) -join ',')'."
    }
    Write-Host 'Verified Scenario 1b: idempotent recovery leaves existing tags untouched.'

    $amd2Path = Join-Path $workDir 'v020/soveraign.amd64.oci.tar'
    $arm2Path = Join-Path $workDir 'v020/soveraign.arm64.oci.tar'
    $null = New-SyntheticOciArchive -Path $amd2Path -Architectures @('amd64') -Version '0.2.0' -Revision $rev2 -IncludeDirectories
    $null = New-SyntheticOciArchive -Path $arm2Path -Architectures @('arm64') -Version '0.2.0' -Revision $rev2 -IncludeDirectories
    $amd2 = Test-SoveraignPlatformArchive -Path $amd2Path -Architecture amd64 -Version '0.2.0' -Revision $rev2
    $arm2 = Test-SoveraignPlatformArchive -Path $arm2Path -Architecture arm64 -Version '0.2.0' -Revision $rev2
    $assembled2 = New-SoveraignReleaseArchive -Inputs @($amd2, $arm2) -OutputPath (Join-Path $workDir 'v020/soveraign.oci.tar') -Version '0.2.0' -Revision $rev2
    $verified2 = Test-SoveraignReleaseArchive -Path $assembled2.Path -Version '0.2.0' -Revision $rev2 -ExpectedIndexDigest $assembled2.IndexDigest -ExpectedSha256 $assembled2.Sha256

    $promoted2 = Publish-SoveraignImage -ArchivePath $assembled2.Path -Version '0.2.0' -IndexDigest $assembled2.IndexDigest -Repository $repo
    if ((@($promoted2 | ForEach-Object action) -join ',') -cne 'Publish,Publish,Publish') {
        throw "Expected 0.2.0 promotion actions 'Publish,Publish,Publish'; got '$(@($promoted2 | ForEach-Object action) -join ',')'."
    }
    Assert-PromotedRegistryContent -Repository $repo -Tags @('0.2.0', '0.2', '0') -VerifiedRelease $verified2 -Version '0.2.0' -Revision $rev2

    $nonRegression = Publish-SoveraignImage -ArchivePath $assembled1.Path -Version '0.1.0' -IndexDigest $assembled1.IndexDigest -Repository $repo
    if ((@($nonRegression | ForEach-Object action) -join ',') -cne 'Current,Current,Retain') {
        throw "Expected non-regression actions 'Current,Current,Retain'; got '$(@($nonRegression | ForEach-Object action) -join ',')'."
    }
    Write-Host 'Verified Scenario 1c: floating major tag advances to 0.2.0 and never regresses on older release recovery.'

    # Scenario 2: Archive WITHOUT explicit directory tar entries (matches the already-published v0.1.0 durable archive).
    $legacyArchivePath = Join-Path $workDir 'legacy-v010/soveraign.oci.tar'
    $legacyIndexDigest = New-SyntheticOciArchive -Path $legacyArchivePath -Architectures @('amd64', 'arm64') -Version '0.1.0' -Revision $rev1 -Release
    $legacyVerified = Test-SoveraignReleaseArchive -Path $legacyArchivePath -Version '0.1.0' -Revision $rev1 -ExpectedIndexDigest $legacyIndexDigest

    $repro = Invoke-SoveraignNativeCommand -FilePath 'skopeo' -ArgumentList @('inspect', '--raw', "oci-archive:$($legacyArchivePath):0.1.0")
    if ($repro.ExitCode -eq 0 -or $repro.StdErr -notmatch 'chown.*blobs/sha256.*operation not permitted') {
        throw "Expected raw unprivileged oci-archive inspection to reproduce the chown EPERM failure; exit=$($repro.ExitCode), stderr=$($repro.StdErr)"
    }
    Write-Host "Reproduced original unprivileged oci-archive failure: $($repro.StdErr.Trim())"

    $legacyRepo = "$RegistryEndpoint/codebeltnet/soveraign-legacy"
    $legacyPromoted = Publish-SoveraignImage -ArchivePath $legacyArchivePath -Version '0.1.0' -IndexDigest $legacyIndexDigest -Repository $legacyRepo
    if ((@($legacyPromoted | ForEach-Object action) -join ',') -cne 'Publish,Publish,Publish') {
        throw "Expected legacy archive promotion actions 'Publish,Publish,Publish'; got '$(@($legacyPromoted | ForEach-Object action) -join ',')'."
    }
    Assert-PromotedRegistryContent -Repository $legacyRepo -Tags @('0.1.0', '0.1', '0') -VerifiedRelease $legacyVerified -Version '0.1.0' -Revision $rev1
    Write-Host "Verified Scenario 2: directory-less archive (matching published v0.1.0) promoted cleanly via oci: layout transport ($legacyIndexDigest)."

    $leaked = @(Get-ChildItem -LiteralPath $workDir -Recurse -Directory -Force -Filter '.oci-layout-*')
    if ($leaked.Count -gt 0) {
        throw "Temporary OCI layout directory was not cleaned up: $($leaked.FullName -join ', ')"
    }
    Write-Host 'All real Skopeo OCI promotion integration checks passed.'
}
finally {
    if ($null -ne $previousRegistriesConf) {
        New-Item -ItemType Directory -Path $registriesDir -Force | Out-Null
        [System.IO.File]::WriteAllBytes($registriesConfPath, $previousRegistriesConf)
    }
    elseif (Test-Path -LiteralPath $registriesConfPath -PathType Leaf) {
        Remove-Item -LiteralPath $registriesConfPath -Force -ErrorAction SilentlyContinue
    }
    if ($containerName) {
        & docker rm -f $containerName 2>$null | Out-Null
    }
    Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
}
