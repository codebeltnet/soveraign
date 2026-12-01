#requires -Version 7.4
# Soveraign release engineering module.
#
# Implements the Codebelt build-once, promote-without-rebuilding lifecycle for Soveraign:
#   - semantic version and OCI tag policy (exact, minor, and major tags; prereleases exact only; never `latest`),
#   - offline verification of BuildKit OCI archives (blob integrity, platforms, labels, SBOM, provenance),
#   - assembly of one multi-architecture OCI index from native-verified archives without rebuilding,
#   - draft GitHub Release reconciliation, deployment evidence resolution, Docker Hub promotion,
#     floating-tag regression protection, and published-content verification.
#
# External tools (skopeo, gh, git) are invoked only through Invoke-SoveraignNativeCommand so behavior is
# deterministic and unit-testable.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$script:CanonicalImageRepository = 'docker.io/codebeltnet/soveraign'
$script:CanonicalGitHubRepository = 'codebeltnet/soveraign'
$script:CanonicalSourceUrl = 'https://github.com/codebeltnet/soveraign'
$script:ReleaseWorkflowPath = '.github/workflows/release.yml'
$script:DeployWorkflowPath = '.github/workflows/deploy.yml'
$script:ReleaseArtifactName = 'soveraign-release'
$script:ReleaseRecordName = 'soveraign-release.json'
$script:ReleaseArchiveName = 'soveraign.oci.tar'
$script:SupportedArchitectures = [string[]]@('amd64', 'arm64')
$script:RequiredRuntimeSmokeTargets = [string[]]@('antigravity', 'claude', 'codex', 'copilot', 'freebuff', 'opencode')
$script:OciIndexMediaType = 'application/vnd.oci.image.index.v1+json'
$script:OciManifestMediaType = 'application/vnd.oci.image.manifest.v1+json'
$script:OciConfigMediaType = 'application/vnd.oci.image.config.v1+json'
$script:InTotoMediaType = 'application/vnd.in-toto+json'
$script:SpdxPredicateType = 'https://spdx.dev/Document'
$script:SlsaPredicatePrefix = 'https://slsa.dev/provenance/'
$script:DigestPattern = '^sha256:[0-9a-f]{64}$'
$script:SemVerPattern = '^(?<major>0|[1-9]\d*)\.(?<minor>0|[1-9]\d*)\.(?<patch>0|[1-9]\d*)(?:-(?<prerelease>(?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*)(?:\.(?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*))*))?(?:\+(?<metadata>[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$'
$script:SmallBlobLimit = 1MB
$script:DockerHubAliases = [string[]]@('docker.io', 'index.docker.io', 'registry-1.docker.io')

#region Semantic versioning and OCI tag policy

function ConvertTo-SoveraignSemVer {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string] $Version,
        [switch] $AllowBuildMetadata
    )

    if ($Version -cnotmatch $script:SemVerPattern) {
        throw "Version '$Version' is not valid Semantic Versioning 2.0."
    }
    $prerelease = if ($Matches.ContainsKey('prerelease')) { $Matches['prerelease'] } else { '' }
    $metadata = if ($Matches.ContainsKey('metadata')) { $Matches['metadata'] } else { '' }
    if ($metadata -and -not $AllowBuildMetadata) {
        throw "Version '$Version' carries build metadata, which is not permitted for releases or OCI tags."
    }
    $core = "$($Matches['major']).$($Matches['minor']).$($Matches['patch'])"

    [pscustomobject]@{
        Version      = if ($prerelease) { "$core-$prerelease" } else { $core }
        Major        = [int]$Matches['major']
        Minor        = [int]$Matches['minor']
        Patch        = [int]$Matches['patch']
        Prerelease   = $prerelease
        IsPrerelease = [bool]$prerelease
    }
}

function Compare-SoveraignStableVersion {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Left,
        [Parameter(Mandatory)] $Right
    )

    foreach ($part in 'Major', 'Minor', 'Patch') {
        if ($Left.$part -lt $Right.$part) { return -1 }
        if ($Left.$part -gt $Right.$part) { return 1 }
    }
    return 0
}

function Resolve-SoveraignReleaseTag {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Tag)

    if (-not $Tag.StartsWith('v', [StringComparison]::Ordinal)) {
        throw "Release tag '$Tag' must use the 'v' prefix followed by a Semantic Version (for example v0.1.0)."
    }
    try {
        ConvertTo-SoveraignSemVer -Version $Tag.Substring(1)
    }
    catch {
        throw "Release tag '$Tag' is not 'v' followed by a Semantic Version without build metadata: $($_.Exception.Message)"
    }
}

function Get-SoveraignTagPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Version,
        [string] $Repository = $script:CanonicalImageRepository
    )

    $normalizedRepo = $Repository.Trim().TrimEnd('/')
    if ($normalizedRepo -cnotmatch '^[a-z0-9]+(?:[._-][a-z0-9]+)*(?::[0-9]+)?(?:/[a-z0-9]+(?:[._-][a-z0-9]+)*)+$') {
        throw "Invalid OCI repository reference '$Repository'. Use a lowercase registry/namespace/name without a tag."
    }

    # OCI tags cannot contain '+'; build metadata is never part of a product version tag.
    $semver = ConvertTo-SoveraignSemVer -Version $Version -AllowBuildMetadata
    $exactTag = $semver.Version

    # Stable releases float minor and major aliases; prereleases publish only their complete version.
    $floatingTags = if ($semver.IsPrerelease) {
        [string[]]@()
    }
    else {
        [string[]]@("$($semver.Major).$($semver.Minor)", "$($semver.Major)")
    }

    $tagNames = [string[]](@($exactTag) + @($floatingTags))
    foreach ($tagName in $tagNames) {
        if ($tagName.Length -gt 128 -or $tagName -cnotmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]*$') {
            throw "Computed OCI tag '$tagName' is not a valid OCI tag."
        }
    }

    [pscustomobject]@{
        Version         = $Version
        OciVersionTag   = $exactTag
        Repository      = $normalizedRepo
        Major           = $semver.Major
        Minor           = $semver.Minor
        Patch           = $semver.Patch
        IsPrerelease    = $semver.IsPrerelease
        ExactTag        = "${normalizedRepo}:${exactTag}"
        FloatingTags    = [string[]]@($floatingTags | ForEach-Object { "${normalizedRepo}:$_" })
        FloatingTagNames = $floatingTags
        TagNames        = $tagNames
        Tags            = [string[]]@($tagNames | ForEach-Object { "${normalizedRepo}:$_" })
    }
}

function Resolve-SoveraignExactTagAction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Tag,
        [Parameter(Mandatory)][string] $ExpectedDigest,
        [AllowNull()][AllowEmptyString()][string] $ExistingDigest
    )

    if (-not $ExistingDigest) { return 'Publish' }
    if ($ExistingDigest -ceq $ExpectedDigest) { return 'Current' }
    throw "Exact version tag '$Tag' already references '$ExistingDigest', not the verified '$ExpectedDigest'. Exact version tags are immutable; refusing to overwrite."
}

function Resolve-SoveraignFloatingTagAction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Tag,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $ExpectedDigest,
        [AllowNull()][AllowEmptyString()][string] $ExistingDigest,
        [AllowNull()][AllowEmptyString()][string] $ExistingVersion
    )

    $candidate = ConvertTo-SoveraignSemVer -Version $Version
    if ($candidate.IsPrerelease) {
        throw "Prerelease '$Version' must never update floating tag '$Tag'."
    }
    if (-not $ExistingDigest) { return 'Publish' }
    if ($ExistingDigest -ceq $ExpectedDigest) { return 'Current' }
    if (-not $ExistingVersion) {
        throw "Floating tag '$Tag' references '$ExistingDigest' without an org.opencontainers.image.version annotation. Refusing to overwrite unidentified content."
    }

    try {
        $current = ConvertTo-SoveraignSemVer -Version $ExistingVersion
    }
    catch {
        throw "Floating tag '$Tag' references unrecognized version '$ExistingVersion'. Refusing to overwrite: $($_.Exception.Message)"
    }
    if ($current.IsPrerelease) {
        throw "Floating tag '$Tag' unexpectedly references prerelease '$ExistingVersion'. Refusing to overwrite."
    }

    $comparison = Compare-SoveraignStableVersion -Left $current -Right $candidate
    if ($comparison -gt 0) { return 'Retain' }
    if ($comparison -eq 0) {
        throw "Floating tag '$Tag' already references version '$ExistingVersion' with digest '$ExistingDigest', not the verified '$ExpectedDigest'. Exact versions are immutable; refusing to overwrite."
    }
    return 'Publish'
}

#endregion

#region Process, GitHub, and registry primitives

function Invoke-SoveraignNativeCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $FilePath,
        [string[]] $ArgumentList = @()
    )

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new($FilePath)
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    foreach ($argument in $ArgumentList) {
        $startInfo.ArgumentList.Add($argument)
    }

    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $buffer = [System.IO.MemoryStream]::new()
        $process.StandardOutput.BaseStream.CopyTo($buffer)
        $process.WaitForExit()
        [pscustomobject]@{
            ExitCode = $process.ExitCode
            StdOut   = $buffer.ToArray()
            StdErr   = $stderrTask.GetAwaiter().GetResult()
        }
    }
    finally {
        $process.Dispose()
    }
}

function ConvertFrom-SoveraignUtf8 {
    [CmdletBinding()]
    param([AllowNull()][byte[]] $Bytes)

    if ($null -eq $Bytes) { return '' }
    [System.Text.UTF8Encoding]::new($false).GetString($Bytes)
}

function Get-SoveraignSha256 {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]] $Bytes)

    [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Get-SoveraignFileSha256 {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Path)

    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Invoke-SoveraignGh {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]] $Arguments)

    $result = Invoke-SoveraignNativeCommand -FilePath 'gh' -ArgumentList $Arguments
    $stdout = ConvertFrom-SoveraignUtf8 -Bytes $result.StdOut
    if ($result.ExitCode -ne 0) {
        throw "gh $($Arguments[0..([Math]::Min(1, $Arguments.Count - 1))] -join ' ') failed (exit $($result.ExitCode)): $($result.StdErr.Trim()) $($stdout.Trim())".Trim()
    }
    $stdout
}

function Invoke-SoveraignGitHubApi {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Endpoint,
        [ValidateSet('GET', 'DELETE', 'PATCH')][string] $Method = 'GET',
        [string[]] $Field = @(),
        [switch] $AllowNotFound
    )

    $arguments = [System.Collections.Generic.List[string]]::new()
    $arguments.AddRange([string[]]@('api', $Endpoint))
    if ($Method -cne 'GET') {
        $arguments.AddRange([string[]]@('--method', $Method))
    }
    foreach ($item in $Field) {
        $arguments.AddRange([string[]]@('-F', $item))
    }

    $result = Invoke-SoveraignNativeCommand -FilePath 'gh' -ArgumentList $arguments.ToArray()
    $stdout = ConvertFrom-SoveraignUtf8 -Bytes $result.StdOut
    if ($result.ExitCode -ne 0) {
        if ($AllowNotFound -and "$stdout $($result.StdErr)" -match '(?i)HTTP 404|"status"\s*:\s*"404"') {
            return $null
        }
        throw "gh api $Endpoint failed (exit $($result.ExitCode)): $($result.StdErr.Trim()) $($stdout.Trim())".Trim()
    }
    if (-not $stdout.Trim()) { return $null }
    return , (ConvertFrom-Json -InputObject $stdout -AsHashtable -Depth 100)
}

function Invoke-Skopeo {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]] $Arguments)

    $result = Invoke-SoveraignNativeCommand -FilePath 'skopeo' -ArgumentList $Arguments
    if ($result.ExitCode -ne 0) {
        throw "skopeo $($Arguments[0]) failed (exit $($result.ExitCode)): $($result.StdErr.Trim())"
    }
    $text = (ConvertFrom-SoveraignUtf8 -Bytes $result.StdOut).Trim()
    if ($text) { Write-Host $text }
    $result.StdOut
}

function Get-SoveraignRegistryManifest {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Reference)

    $result = Invoke-SoveraignNativeCommand -FilePath 'skopeo' -ArgumentList @('inspect', '--raw', "docker://$Reference")
    if ($result.ExitCode -ne 0) {
        if ($result.StdErr -match '(?i)\bmanifest unknown\b|MANIFEST_UNKNOWN|\bname unknown\b|NAME_UNKNOWN') {
            return $null
        }
        throw "Could not inspect registry reference '$Reference' (exit $($result.ExitCode)); failing closed: $($result.StdErr.Trim())"
    }

    [pscustomobject]@{
        Reference = $Reference
        Digest    = "sha256:$(Get-SoveraignSha256 -Bytes $result.StdOut)"
        Document  = ConvertFrom-Json -InputObject (ConvertFrom-SoveraignUtf8 -Bytes $result.StdOut) -AsHashtable -Depth 100
    }
}

function Get-SoveraignDockerConfigPath {
    [CmdletBinding()]
    param()

    Join-Path ([Environment]::GetFolderPath('UserProfile')) '.docker/config.json'
}

function Assert-SoveraignDockerHubCredential {
    [CmdletBinding()]
    param([string] $ConfigPath = (Get-SoveraignDockerConfigPath))

    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        throw "Docker Hub credentials are not available at '$ConfigPath'. Authenticate to docker.io before promotion and attestation."
    }
    $config = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $ConfigPath -Raw) -AsHashtable -Depth 20
    $auths = if ($config -is [System.Collections.IDictionary]) { $config['auths'] } else { $null }
    $match = $null
    if ($auths -is [System.Collections.IDictionary]) {
        foreach ($key in $auths.Keys) {
            $hostName = ($key -replace '^https?://', '').Split('/')[0]
            if ($hostName -cin $script:DockerHubAliases -and $auths[$key] -is [System.Collections.IDictionary] -and $auths[$key]['auth']) {
                $match = $key
                break
            }
        }
    }
    if ($null -eq $match) {
        $store = if ($config -is [System.Collections.IDictionary] -and $config['credsStore']) { " (credsStore '$($config['credsStore'])' is configured; inline credentials are required)" } else { '' }
        throw "No inline Docker Hub credential found in '$ConfigPath'$store. Registry authentication must remain available for promotion and attestation."
    }
    $match
}

#endregion

#region OCI archive reading and verification

function Read-SoveraignTarEntryBytes {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Formats.Tar.TarEntry] $Entry)

    $buffer = [System.IO.MemoryStream]::new()
    if ($null -ne $Entry.DataStream) {
        $Entry.DataStream.CopyTo($buffer)
    }
    # The unary comma keeps zero-length and binary content as one byte[] instead of unrolling it.
    return , $buffer.ToArray()
}

function Get-SoveraignTarEntryName {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Formats.Tar.TarEntry] $Entry)

    $name = $Entry.Name
    if ($name.StartsWith('./', [StringComparison]::Ordinal)) {
        $name = $name.Substring(2)
    }
    $name
}

function Read-SoveraignOciArchive {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Path)

    $fullPath = [System.IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        throw "OCI archive '$fullPath' does not exist."
    }

    $blobs = [System.Collections.Generic.Dictionary[string, hashtable]]::new([StringComparer]::Ordinal)
    $layoutBytes = $null
    $indexBytes = $null
    $stream = [System.IO.File]::OpenRead($fullPath)
    try {
        $reader = [System.Formats.Tar.TarReader]::new($stream, $true)
        try {
            while ($null -ne ($entry = $reader.GetNextEntry($false))) {
                $name = Get-SoveraignTarEntryName -Entry $entry
                if ($entry.EntryType -eq [System.Formats.Tar.TarEntryType]::Directory) {
                    continue
                }
                if ($entry.EntryType -notin @([System.Formats.Tar.TarEntryType]::RegularFile, [System.Formats.Tar.TarEntryType]::V7RegularFile)) {
                    throw "OCI archive entry '$name' has unsupported type '$($entry.EntryType)'."
                }

                if ($name -ceq 'oci-layout') {
                    if ($null -ne $layoutBytes) { throw "OCI archive contains duplicate entry 'oci-layout'." }
                    $layoutBytes = Read-SoveraignTarEntryBytes -Entry $entry
                }
                elseif ($name -ceq 'index.json') {
                    if ($null -ne $indexBytes) { throw "OCI archive contains duplicate entry 'index.json'." }
                    $indexBytes = Read-SoveraignTarEntryBytes -Entry $entry
                }
                elseif ($name -cmatch '^blobs/sha256/(?<hex>[0-9a-f]{64})$') {
                    $digest = "sha256:$($Matches['hex'])"
                    if ($blobs.ContainsKey($digest)) { throw "OCI archive contains duplicate blob '$digest'." }
                    $content = $null
                    if ($entry.Length -le $script:SmallBlobLimit) {
                        $content = Read-SoveraignTarEntryBytes -Entry $entry
                        $actual = Get-SoveraignSha256 -Bytes $content
                    }
                    else {
                        $actual = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($entry.DataStream)).ToLowerInvariant()
                    }
                    if ("sha256:$actual" -cne $digest) {
                        throw "OCI blob '$digest' content does not match its digest (found sha256:$actual)."
                    }
                    $blobs[$digest] = @{ Size = [long]$entry.Length; Content = $content }
                }
                else {
                    throw "Unexpected OCI archive entry '$name'."
                }
            }
        }
        finally {
            $reader.Dispose()
        }
    }
    finally {
        $stream.Dispose()
    }

    if ($null -eq $layoutBytes) { throw "OCI archive '$fullPath' is missing 'oci-layout'." }
    if ($null -eq $indexBytes) { throw "OCI archive '$fullPath' is missing 'index.json'." }
    $layout = ConvertFrom-Json -InputObject (ConvertFrom-SoveraignUtf8 -Bytes $layoutBytes) -AsHashtable
    if ($layout -isnot [System.Collections.IDictionary] -or $layout['imageLayoutVersion'] -cne '1.0.0') {
        throw "OCI archive '$fullPath' has an unsupported oci-layout version."
    }

    @{
        Path   = $fullPath
        Sha256 = Get-SoveraignFileSha256 -Path $fullPath
        Bytes  = [long](Get-Item -LiteralPath $fullPath).Length
        Layout = ConvertFrom-Json -InputObject (ConvertFrom-SoveraignUtf8 -Bytes $indexBytes) -AsHashtable -Depth 100
        Blobs  = $blobs
    }
}

function Read-SoveraignOciBlobBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable] $Archive,
        [Parameter(Mandatory)][string] $Digest
    )

    if (-not $Archive.Blobs.ContainsKey($Digest)) {
        throw "OCI blob '$Digest' is missing from the archive."
    }
    $cached = $Archive.Blobs[$Digest].Content
    if ($null -ne $cached) { return , $cached }

    $wanted = "blobs/sha256/$($Digest.Substring(7))"
    $stream = [System.IO.File]::OpenRead($Archive.Path)
    try {
        $reader = [System.Formats.Tar.TarReader]::new($stream, $true)
        try {
            while ($null -ne ($entry = $reader.GetNextEntry($false))) {
                if ((Get-SoveraignTarEntryName -Entry $entry) -ceq $wanted) {
                    $bytes = Read-SoveraignTarEntryBytes -Entry $entry
                    if ("sha256:$(Get-SoveraignSha256 -Bytes $bytes)" -cne $Digest) {
                        throw "OCI blob '$Digest' changed while it was being read."
                    }
                    return , $bytes
                }
            }
        }
        finally {
            $reader.Dispose()
        }
    }
    finally {
        $stream.Dispose()
    }
    throw "OCI blob '$Digest' disappeared from archive '$($Archive.Path)'."
}

function Assert-SoveraignOciDescriptor {
    [CmdletBinding()]
    param(
        [AllowNull()] $Descriptor,
        [Parameter(Mandatory)][string] $Purpose
    )

    if ($Descriptor -isnot [System.Collections.IDictionary]) {
        throw "$Purpose descriptor is missing or malformed."
    }
    if ([string]$Descriptor['digest'] -cnotmatch $script:DigestPattern) {
        throw "$Purpose descriptor has an invalid digest '$($Descriptor['digest'])'."
    }
    if ($Descriptor['size'] -isnot [int] -and $Descriptor['size'] -isnot [long]) {
        throw "$Purpose descriptor '$($Descriptor['digest'])' has an invalid size."
    }
}

function Get-SoveraignOciJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable] $Archive,
        [Parameter(Mandatory)] $Descriptor,
        [Parameter(Mandatory)][string] $Purpose
    )

    Assert-SoveraignOciDescriptor -Descriptor $Descriptor -Purpose $Purpose
    $digest = [string]$Descriptor['digest']
    if (-not $Archive.Blobs.ContainsKey($digest)) {
        throw "$Purpose blob '$digest' is missing from the OCI archive."
    }
    $blob = $Archive.Blobs[$digest]
    if ($blob.Size -ne [long]$Descriptor['size']) {
        throw "$Purpose blob '$digest' size $($blob.Size) does not match descriptor size $($Descriptor['size'])."
    }
    if ($null -eq $blob.Content) {
        throw "$Purpose blob '$digest' exceeds the metadata size limit."
    }
    ConvertFrom-Json -InputObject (ConvertFrom-SoveraignUtf8 -Bytes $blob.Content) -AsHashtable -Depth 100
}

function Get-SoveraignJsonValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Text.Json.JsonElement] $Element,
        [Parameter(Mandatory)][string[]] $Path
    )

    $current = $Element
    foreach ($segment in $Path) {
        if ($current.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) { return $null }
        $found = $false
        foreach ($property in $current.EnumerateObject()) {
            if ($property.Name -ceq $segment) {
                $current = $property.Value
                $found = $true
                break
            }
        }
        if (-not $found) { return $null }
    }
    return $current
}

function Get-SoveraignJsonString {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Text.Json.JsonElement] $Element,
        [Parameter(Mandatory)][string[]] $Path
    )

    $value = Get-SoveraignJsonValue -Element $Element -Path $Path
    if ($null -ne $value -and $value.ValueKind -eq [System.Text.Json.JsonValueKind]::String) {
        return $value.GetString()
    }
    return $null
}

function Test-SoveraignImageManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable] $Archive,
        [Parameter(Mandatory)] $Descriptor,
        [Parameter(Mandatory)][string] $Architecture,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $Revision
    )

    $purpose = "linux/$Architecture image manifest"
    $manifest = Get-SoveraignOciJson -Archive $Archive -Descriptor $Descriptor -Purpose $purpose
    if ($manifest['schemaVersion'] -ne 2 -or $manifest['mediaType'] -cne $script:OciManifestMediaType) {
        throw "$purpose is not an OCI image manifest."
    }

    $configDescriptor = $manifest['config']
    $config = Get-SoveraignOciJson -Archive $Archive -Descriptor $configDescriptor -Purpose "linux/$Architecture image config"
    if ($configDescriptor['mediaType'] -cne $script:OciConfigMediaType) {
        throw "linux/$Architecture image config has unexpected media type '$($configDescriptor['mediaType'])'."
    }
    if ($config['os'] -cne 'linux' -or $config['architecture'] -cne $Architecture) {
        throw "linux/$Architecture image config declares '$($config['os'])/$($config['architecture'])'."
    }

    $labels = if ($config['config'] -is [System.Collections.IDictionary]) { $config['config']['Labels'] } else { $null }
    if ($labels -isnot [System.Collections.IDictionary]) {
        throw "linux/$Architecture image config has no OCI labels."
    }
    $expectedLabels = [ordered]@{
        'org.opencontainers.image.version'  = $Version
        'org.opencontainers.image.revision' = $Revision
        'org.opencontainers.image.source'   = $script:CanonicalSourceUrl
    }
    foreach ($key in $expectedLabels.Keys) {
        if ($labels[$key] -cne $expectedLabels[$key]) {
            throw "linux/$Architecture label '$key' is '$($labels[$key])', expected '$($expectedLabels[$key])'."
        }
    }

    $layers = @($manifest['layers'])
    if ($layers.Count -eq 0) {
        throw "$purpose has no layers."
    }
    $blobs = [System.Collections.Generic.List[string]]::new()
    $blobs.Add([string]$Descriptor['digest'])
    $blobs.Add([string]$configDescriptor['digest'])
    foreach ($layer in $layers) {
        Assert-SoveraignOciDescriptor -Descriptor $layer -Purpose "linux/$Architecture layer"
        $layerDigest = [string]$layer['digest']
        if (-not $Archive.Blobs.ContainsKey($layerDigest)) {
            throw "linux/$Architecture layer '$layerDigest' is missing from the OCI archive."
        }
        if ($Archive.Blobs[$layerDigest].Size -ne [long]$layer['size']) {
            throw "linux/$Architecture layer '$layerDigest' size does not match its descriptor."
        }
        $blobs.Add($layerDigest)
    }

    [pscustomobject]@{
        ConfigDigest = [string]$configDescriptor['digest']
        Blobs        = $blobs.ToArray()
    }
}

function Test-SoveraignAttestationManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable] $Archive,
        [Parameter(Mandatory)] $Descriptor,
        [Parameter(Mandatory)][string] $SubjectDigest,
        [Parameter(Mandatory)][string] $Architecture,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $Revision
    )

    $purpose = "linux/$Architecture attestation manifest"
    $manifest = Get-SoveraignOciJson -Archive $Archive -Descriptor $Descriptor -Purpose $purpose
    if ($manifest['schemaVersion'] -ne 2 -or $manifest['mediaType'] -cne $script:OciManifestMediaType) {
        throw "$purpose is not an OCI image manifest."
    }
    $subject = $manifest['subject']
    if ($null -ne $subject -and ($subject -isnot [System.Collections.IDictionary] -or $subject['digest'] -cne $SubjectDigest)) {
        throw "$purpose subject does not reference '$SubjectDigest'."
    }

    $configDescriptor = $manifest['config']
    Assert-SoveraignOciDescriptor -Descriptor $configDescriptor -Purpose "$purpose config"
    if (-not $Archive.Blobs.ContainsKey([string]$configDescriptor['digest'])) {
        throw "$purpose config blob '$($configDescriptor['digest'])' is missing from the OCI archive."
    }

    $blobs = [System.Collections.Generic.List[string]]::new()
    $blobs.Add([string]$Descriptor['digest'])
    $blobs.Add([string]$configDescriptor['digest'])
    $subjectHex = $SubjectDigest.Substring(7)
    $sbomDigest = $null
    $provenanceDigest = $null

    foreach ($layer in @($manifest['layers'])) {
        Assert-SoveraignOciDescriptor -Descriptor $layer -Purpose "$purpose layer"
        $layerDigest = [string]$layer['digest']
        $annotations = $layer['annotations']
        $predicateType = if ($annotations -is [System.Collections.IDictionary]) { [string]$annotations['in-toto.io/predicate-type'] } else { '' }
        if ($layer['mediaType'] -cne $script:InTotoMediaType -or -not $predicateType) {
            throw "$purpose layer '$layerDigest' is not an annotated in-toto statement."
        }
        if (-not $Archive.Blobs.ContainsKey($layerDigest) -or $Archive.Blobs[$layerDigest].Size -ne [long]$layer['size']) {
            throw "$purpose layer '$layerDigest' is missing or has a mismatched size."
        }

        $document = [System.Text.Json.JsonDocument]::Parse([System.IO.MemoryStream]::new((Read-SoveraignOciBlobBytes -Archive $Archive -Digest $layerDigest)), [System.Text.Json.JsonDocumentOptions]::new())
        try {
            $root = $document.RootElement
            $statementType = Get-SoveraignJsonString -Element $root -Path '_type'
            if (-not $statementType -or -not $statementType.StartsWith('https://in-toto.io/Statement/', [StringComparison]::Ordinal)) {
                throw "$purpose layer '$layerDigest' is not an in-toto statement."
            }
            if ((Get-SoveraignJsonString -Element $root -Path 'predicateType') -cne $predicateType) {
                throw "$purpose layer '$layerDigest' predicate type does not match its annotation."
            }

            $subjects = Get-SoveraignJsonValue -Element $root -Path 'subject'
            $subjectMatched = $false
            if ($null -ne $subjects -and $subjects.ValueKind -eq [System.Text.Json.JsonValueKind]::Array) {
                foreach ($item in $subjects.EnumerateArray()) {
                    if ((Get-SoveraignJsonString -Element $item -Path @('digest', 'sha256')) -ceq $subjectHex) {
                        $subjectMatched = $true
                    }
                }
            }
            if (-not $subjectMatched) {
                throw "Attestation subject mismatch: $purpose layer '$layerDigest' does not reference '$SubjectDigest'."
            }

            if ($predicateType -ceq $script:SpdxPredicateType) {
                $packages = Get-SoveraignJsonValue -Element $root -Path @('predicate', 'packages')
                if (-not (Get-SoveraignJsonString -Element $root -Path @('predicate', 'spdxVersion')) -or
                    $null -eq $packages -or $packages.ValueKind -ne [System.Text.Json.JsonValueKind]::Array -or $packages.GetArrayLength() -eq 0) {
                    throw "Empty SBOM in $purpose layer '$layerDigest'."
                }
                $sbomDigest = $layerDigest
            }
            elseif ($predicateType.StartsWith($script:SlsaPredicatePrefix, [StringComparison]::Ordinal)) {
                $argumentsPath = if ($predicateType -ceq "$($script:SlsaPredicatePrefix)v0.2") {
                    @('predicate', 'invocation', 'parameters', 'args')
                }
                else {
                    @('predicate', 'buildDefinition', 'externalParameters', 'request', 'args')
                }
                $buildArgs = Get-SoveraignJsonValue -Element $root -Path $argumentsPath
                if ($null -eq $buildArgs -or
                    (Get-SoveraignJsonString -Element $buildArgs -Path 'build-arg:SOVERAIGN_VERSION') -cne $Version -or
                    (Get-SoveraignJsonString -Element $buildArgs -Path 'build-arg:SOVERAIGN_REVISION') -cne $Revision) {
                    throw "Provenance build identity mismatch in $purpose layer '$layerDigest'."
                }
                $provenanceDigest = $layerDigest
            }
        }
        finally {
            $document.Dispose()
        }
        $blobs.Add($layerDigest)
    }

    if ($null -eq $sbomDigest -or $null -eq $provenanceDigest) {
        throw "SBOM or provenance missing from $purpose."
    }

    [pscustomobject]@{
        SbomDigest       = $sbomDigest
        ProvenanceDigest = $provenanceDigest
        Blobs            = $blobs.ToArray()
    }
}

function Get-SoveraignImageIndexReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable] $Archive,
        [Parameter(Mandatory)] $IndexDescriptor,
        [Parameter(Mandatory)][string[]] $Architectures,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $Revision,
        [switch] $RequireReleaseAnnotations
    )

    $index = Get-SoveraignOciJson -Archive $Archive -Descriptor $IndexDescriptor -Purpose 'Image index'
    if ($index['schemaVersion'] -ne 2 -or $index['mediaType'] -cne $script:OciIndexMediaType) {
        throw 'Image index is not an OCI image index.'
    }
    if ($RequireReleaseAnnotations) {
        $annotations = $index['annotations']
        if ($annotations -isnot [System.Collections.IDictionary] -or
            $annotations['org.opencontainers.image.version'] -cne $Version -or
            $annotations['org.opencontainers.image.revision'] -cne $Revision -or
            $annotations['org.opencontainers.image.source'] -cne $script:CanonicalSourceUrl) {
            throw 'Image index release annotations do not match the expected version, revision, and source.'
        }
    }

    $platformDescriptors = @{}
    $attestationDescriptors = @{}
    foreach ($descriptor in @($index['manifests'])) {
        Assert-SoveraignOciDescriptor -Descriptor $descriptor -Purpose 'Image index entry'
        if ($descriptor['mediaType'] -cne $script:OciManifestMediaType) {
            throw "Image index entry '$($descriptor['digest'])' is not an OCI image manifest."
        }
        $platform = $descriptor['platform']
        $annotations = $descriptor['annotations']
        $os = if ($platform -is [System.Collections.IDictionary]) { [string]$platform['os'] } else { '' }
        $arch = if ($platform -is [System.Collections.IDictionary]) { [string]$platform['architecture'] } else { '' }
        $variant = if ($platform -is [System.Collections.IDictionary]) { [string]$platform['variant'] } else { '' }

        if ($annotations -is [System.Collections.IDictionary] -and $annotations['vnd.docker.reference.type'] -ceq 'attestation-manifest') {
            if ($os -cne 'unknown' -or $arch -cne 'unknown') {
                throw "Attestation manifest '$($descriptor['digest'])' must use the unknown/unknown platform."
            }
            $reference = [string]$annotations['vnd.docker.reference.digest']
            if ($attestationDescriptors.ContainsKey($reference)) {
                throw "Image index contains more than one attestation manifest for '$reference'."
            }
            $attestationDescriptors[$reference] = $descriptor
        }
        elseif ($os -ceq 'linux' -and $arch -cin $script:SupportedArchitectures -and -not $variant) {
            if ($platformDescriptors.ContainsKey($arch)) {
                throw "Image index contains more than one linux/$arch manifest."
            }
            $platformDescriptors[$arch] = $descriptor
        }
        else {
            throw "Unexpected runtime or unattached attestation manifest '$($descriptor['digest'])' in image index."
        }
    }

    $expected = [string[]]@($Architectures)
    [Array]::Sort($expected, [StringComparer]::Ordinal)
    $actual = [string[]]@($platformDescriptors.Keys)
    [Array]::Sort($actual, [StringComparer]::Ordinal)
    if (($actual -join ',') -cne ($expected -join ',')) {
        throw "Image index platforms '$($actual -join ',')' do not match the required '$($expected -join ',')'."
    }
    if ($attestationDescriptors.Count -ne $platformDescriptors.Count) {
        throw 'Image index contains attestation manifests that do not reference a platform manifest.'
    }

    $reachable = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $null = $reachable.Add([string]$IndexDescriptor['digest'])
    $platforms = [ordered]@{}
    foreach ($arch in $expected) {
        $platformDescriptor = $platformDescriptors[$arch]
        $manifestDigest = [string]$platformDescriptor['digest']
        $attestationDescriptor = $attestationDescriptors[$manifestDigest]
        if ($null -eq $attestationDescriptor) {
            throw "No attestation manifest references the linux/$arch manifest '$manifestDigest'."
        }
        $image = Test-SoveraignImageManifest -Archive $Archive -Descriptor $platformDescriptor -Architecture $arch -Version $Version -Revision $Revision
        $attestation = Test-SoveraignAttestationManifest -Archive $Archive -Descriptor $attestationDescriptor -SubjectDigest $manifestDigest -Architecture $arch -Version $Version -Revision $Revision
        foreach ($blob in @($image.Blobs) + @($attestation.Blobs)) {
            $null = $reachable.Add($blob)
        }
        $platforms["linux/$arch"] = [pscustomobject]@{
            Architecture          = $arch
            ManifestDigest        = $manifestDigest
            ConfigDigest          = $image.ConfigDigest
            AttestationDigest     = [string]$attestationDescriptor['digest']
            SbomDigest            = $attestation.SbomDigest
            ProvenanceDigest      = $attestation.ProvenanceDigest
            ManifestDescriptor    = $platformDescriptor
            AttestationDescriptor = $attestationDescriptor
        }
    }

    [pscustomobject]@{
        IndexDigest = [string]$IndexDescriptor['digest']
        Platforms   = $platforms
        Reachable   = $reachable
    }
}

function Get-SoveraignLayoutIndexDescriptor {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable] $Archive,
        [Parameter(Mandatory)][string] $Version
    )

    $layout = $Archive.Layout
    if ($layout -isnot [System.Collections.IDictionary] -or $layout['schemaVersion'] -ne 2 -or $layout['mediaType'] -cne $script:OciIndexMediaType) {
        throw 'OCI archive index.json is not a valid OCI image layout index.'
    }
    $descriptors = @($layout['manifests'])
    if ($descriptors.Count -ne 1) {
        throw "OCI archive index.json must reference exactly one image index; found $($descriptors.Count)."
    }
    $descriptor = $descriptors[0]
    Assert-SoveraignOciDescriptor -Descriptor $descriptor -Purpose 'OCI layout'
    if ($descriptor['mediaType'] -cne $script:OciIndexMediaType) {
        throw 'OCI archive index.json must reference an OCI image index.'
    }
    $refName = if ($descriptor['annotations'] -is [System.Collections.IDictionary]) { $descriptor['annotations']['org.opencontainers.image.ref.name'] } else { $null }
    if ($refName -cne $Version) {
        throw "OCI archive reference name '$refName' does not match version '$Version'."
    }
    $descriptor
}

function Assert-SoveraignNoUnreferencedBlobs {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable] $Archive,
        [Parameter(Mandatory)][System.Collections.Generic.HashSet[string]] $Reachable
    )

    foreach ($digest in $Archive.Blobs.Keys) {
        if (-not $Reachable.Contains($digest)) {
            throw "OCI archive contains unreferenced blob '$digest'."
        }
    }
}

function Test-SoveraignPlatformArchive {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][ValidateSet('amd64', 'arm64')][string] $Architecture,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $Revision
    )

    $archive = Read-SoveraignOciArchive -Path $Path
    $descriptor = Get-SoveraignLayoutIndexDescriptor -Archive $archive -Version $Version
    $report = Get-SoveraignImageIndexReport -Archive $archive -IndexDescriptor $descriptor -Architectures @($Architecture) -Version $Version -Revision $Revision
    Assert-SoveraignNoUnreferencedBlobs -Archive $archive -Reachable $report.Reachable

    [pscustomobject]@{
        Archive  = $archive
        Report   = $report
        Platform = $report.Platforms["linux/$Architecture"]
    }
}

function Test-SoveraignReleaseArchive {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $Revision,
        [string] $ExpectedIndexDigest,
        [string] $ExpectedSha256
    )

    $archive = Read-SoveraignOciArchive -Path $Path
    if ($ExpectedSha256 -and $archive.Sha256 -cne $ExpectedSha256) {
        throw "Release archive SHA-256 '$($archive.Sha256)' does not match the recorded '$ExpectedSha256'."
    }
    $descriptor = Get-SoveraignLayoutIndexDescriptor -Archive $archive -Version $Version
    $report = Get-SoveraignImageIndexReport -Archive $archive -IndexDescriptor $descriptor -Architectures $script:SupportedArchitectures -Version $Version -Revision $Revision -RequireReleaseAnnotations
    Assert-SoveraignNoUnreferencedBlobs -Archive $archive -Reachable $report.Reachable
    if ($ExpectedIndexDigest -and $report.IndexDigest -cne $ExpectedIndexDigest) {
        throw "Release archive index digest '$($report.IndexDigest)' does not match the recorded '$ExpectedIndexDigest'."
    }

    [pscustomobject]@{
        Archive     = $archive
        IndexDigest = $report.IndexDigest
        Platforms   = $report.Platforms
    }
}

#endregion

#region OCI archive assembly

function Write-SoveraignTarEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Formats.Tar.TarWriter] $Writer,
        [Parameter(Mandatory)][string] $Name,
        [Parameter(Mandatory)][System.IO.Stream] $Data
    )

    $entry = [System.Formats.Tar.UstarTarEntry]::new([System.Formats.Tar.TarEntryType]::RegularFile, $Name)
    $entry.ModificationTime = [DateTimeOffset]::FromUnixTimeSeconds(0)
    $entry.Mode = [System.IO.UnixFileMode]'UserRead, UserWrite, GroupRead, OtherRead'
    $entry.DataStream = $Data
    $Writer.WriteEntry($entry)
}

function ConvertTo-SoveraignJsonBytes {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $InputObject)

    [System.Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject $InputObject -Compress -Depth 64))
}

function New-SoveraignReleaseArchive {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]] $Inputs,
        [Parameter(Mandatory)][string] $OutputPath,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $Revision
    )

    $ordered = @($Inputs | Sort-Object -Property { $_.Platform.Architecture })
    $architectures = [string[]]@($ordered | ForEach-Object { $_.Platform.Architecture })
    if (($architectures -join ',') -cne ($script:SupportedArchitectures -join ',')) {
        throw "Release assembly requires exactly one verified archive per architecture ($($script:SupportedArchitectures -join ', ')); found '$($architectures -join ',')'."
    }

    $descriptors = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $ordered) {
        $descriptors.Add($item.Platform.ManifestDescriptor)
        $descriptors.Add($item.Platform.AttestationDescriptor)
    }

    $index = [ordered]@{
        schemaVersion = 2
        mediaType     = $script:OciIndexMediaType
        manifests     = $descriptors.ToArray()
        annotations   = [ordered]@{
            'org.opencontainers.image.revision' = $Revision
            'org.opencontainers.image.source'   = $script:CanonicalSourceUrl
            'org.opencontainers.image.version'  = $Version
        }
    }
    $indexBytes = ConvertTo-SoveraignJsonBytes -InputObject $index
    $indexDigest = "sha256:$(Get-SoveraignSha256 -Bytes $indexBytes)"
    $layout = [ordered]@{
        schemaVersion = 2
        mediaType     = $script:OciIndexMediaType
        manifests     = @(
            [ordered]@{
                mediaType   = $script:OciIndexMediaType
                digest      = $indexDigest
                size        = $indexBytes.Length
                annotations = [ordered]@{ 'org.opencontainers.image.ref.name' = $Version }
            }
        )
    }

    $fullPath = [System.IO.Path]::GetFullPath($OutputPath)
    $parent = Split-Path -Parent $fullPath
    New-Item -ItemType Directory -Path $parent -Force | Out-Null

    $written = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $output = [System.IO.File]::Create($fullPath)
    try {
        $writer = [System.Formats.Tar.TarWriter]::new($output, [System.Formats.Tar.TarEntryFormat]::Ustar, $true)
        try {
            Write-SoveraignTarEntry -Writer $writer -Name 'oci-layout' -Data ([System.IO.MemoryStream]::new((ConvertTo-SoveraignJsonBytes -InputObject ([ordered]@{ imageLayoutVersion = '1.0.0' }))))
            Write-SoveraignTarEntry -Writer $writer -Name 'index.json' -Data ([System.IO.MemoryStream]::new((ConvertTo-SoveraignJsonBytes -InputObject $layout)))
            Write-SoveraignTarEntry -Writer $writer -Name "blobs/sha256/$($indexDigest.Substring(7))" -Data ([System.IO.MemoryStream]::new($indexBytes))
            $null = $written.Add($indexDigest)

            foreach ($item in $ordered) {
                $wanted = [System.Collections.Generic.HashSet[string]]::new($item.Report.Reachable, [StringComparer]::Ordinal)
                $null = $wanted.Remove($item.Report.IndexDigest)
                $source = [System.IO.File]::OpenRead($item.Archive.Path)
                try {
                    $reader = [System.Formats.Tar.TarReader]::new($source, $true)
                    try {
                        while ($null -ne ($entry = $reader.GetNextEntry($false))) {
                            $name = Get-SoveraignTarEntryName -Entry $entry
                            if ($name -cnotmatch '^blobs/sha256/(?<hex>[0-9a-f]{64})$') { continue }
                            $digest = "sha256:$($Matches['hex'])"
                            if (-not $wanted.Contains($digest) -or $written.Contains($digest)) { continue }
                            $data = if ($null -ne $entry.DataStream) { $entry.DataStream } else { [System.IO.MemoryStream]::new() }
                            Write-SoveraignTarEntry -Writer $writer -Name $name -Data $data
                            $null = $written.Add($digest)
                        }
                    }
                    finally {
                        $reader.Dispose()
                    }
                }
                finally {
                    $source.Dispose()
                }
                foreach ($digest in $wanted) {
                    if (-not $written.Contains($digest)) {
                        throw "Verified blob '$digest' was not found in '$($item.Archive.Path)' during assembly."
                    }
                }
            }
        }
        finally {
            $writer.Dispose()
        }
    }
    finally {
        $output.Dispose()
    }

    $sha256 = Get-SoveraignFileSha256 -Path $fullPath
    $checksumPath = "$fullPath.sha256"
    Set-Content -LiteralPath $checksumPath -Value "$sha256  $(Split-Path -Leaf $fullPath)" -Encoding utf8NoBOM

    [pscustomobject]@{
        Path         = $fullPath
        ChecksumPath = $checksumPath
        IndexDigest  = $indexDigest
        Sha256       = $sha256
        Bytes        = [long](Get-Item -LiteralPath $fullPath).Length
    }
}

function Export-SoveraignSbom {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable] $Archive,
        [Parameter(Mandatory)][string] $SbomDigest,
        [Parameter(Mandatory)][string] $Destination
    )

    $document = [System.Text.Json.JsonDocument]::Parse([System.IO.MemoryStream]::new((Read-SoveraignOciBlobBytes -Archive $Archive -Digest $SbomDigest)), [System.Text.Json.JsonDocumentOptions]::new())
    try {
        $predicate = Get-SoveraignJsonValue -Element $document.RootElement -Path 'predicate'
        [System.IO.File]::WriteAllText([System.IO.Path]::GetFullPath($Destination), $predicate.GetRawText(), [System.Text.UTF8Encoding]::new($false))
    }
    finally {
        $document.Dispose()
    }
    [pscustomobject]@{
        Name   = Split-Path -Leaf $Destination
        Sha256 = Get-SoveraignFileSha256 -Path $Destination
        Bytes  = [long](Get-Item -LiteralPath $Destination).Length
    }
}

#endregion

#region Workflow helpers

function Write-SoveraignOutput {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Name,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Value
    )

    if ($env:GITHUB_OUTPUT) {
        Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "$Name=$Value" -Encoding utf8NoBOM
    }
}

function Write-SoveraignSummary {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string[]] $Lines)

    if ($env:GITHUB_STEP_SUMMARY) {
        Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value (($Lines + '') -join "`n") -Encoding utf8NoBOM
    }
}

function Read-SoveraignJsonFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Purpose
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "$Purpose '$Path' is missing."
    }
    ConvertFrom-Json -InputObject (Get-Content -LiteralPath $Path -Raw) -AsHashtable -Depth 100
}

function Write-SoveraignJsonFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $InputObject,
        [Parameter(Mandatory)][string] $Path
    )

    $parent = Split-Path -Parent ([System.IO.Path]::GetFullPath($Path))
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
    ConvertTo-Json -InputObject $InputObject -Depth 64 | Set-Content -LiteralPath $Path -Encoding utf8NoBOM
}

function Get-SoveraignMinVerVersion {
    [CmdletBinding()]
    param([string] $RepoRoot = $script:RepoRoot)

    & (Join-Path $script:RepoRoot 'scripts/Get-SoveraignVersion.ps1') -RepoRoot $RepoRoot
}

function Get-SoveraignGitRevision {
    [CmdletBinding()]
    param([string] $RepoRoot = $script:RepoRoot)

    $result = Invoke-SoveraignNativeCommand -FilePath 'git' -ArgumentList @('-C', $RepoRoot, 'rev-parse', 'HEAD')
    $revision = (ConvertFrom-SoveraignUtf8 -Bytes $result.StdOut).Trim()
    if ($result.ExitCode -ne 0 -or $revision -cnotmatch '^[0-9a-f]{40}$') {
        throw "Unable to determine the Git commit SHA for '$RepoRoot'."
    }
    $revision
}

function ConvertTo-SoveraignRuntimeTargets {
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string] $Value)

    if (-not $Value -or $Value.Trim() -ieq 'none') {
        return , [string[]]@()
    }
    $targets = [string[]]@($Value.Split(',', [StringSplitOptions]::RemoveEmptyEntries) | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    [Array]::Sort($targets, [StringComparer]::Ordinal)
    return , $targets
}

#endregion

#region Lifecycle commands

function Invoke-SoveraignValidateTag {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string] $Tag,
        [string] $ExpectedRevision = $env:GITHUB_SHA,
        [string] $RepoRoot = $script:RepoRoot
    )

    $semver = Resolve-SoveraignReleaseTag -Tag $Tag
    $minver = Get-SoveraignMinVerVersion -RepoRoot $RepoRoot
    if ($minver -cne $semver.Version) {
        throw "Git tag '$Tag' does not match the MinVer calculated version '$minver'."
    }
    $revision = Get-SoveraignGitRevision -RepoRoot $RepoRoot
    if ($ExpectedRevision -and $revision -cne $ExpectedRevision) {
        throw "Checked-out revision '$revision' does not match the tagged revision '$ExpectedRevision'."
    }

    Write-SoveraignOutput -Name 'version' -Value $semver.Version
    Write-SoveraignOutput -Name 'is-prerelease' -Value $semver.IsPrerelease.ToString().ToLowerInvariant()
    Write-Host "Validated release tag $Tag (MinVer $minver, revision $revision)."
    $semver
}

function Invoke-SoveraignRecordNative {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('amd64', 'arm64')][string] $Architecture,
        [Parameter(Mandatory)][string] $ArchivePath,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $RecordPath,
        [AllowEmptyString()][string] $RuntimeSmokeTargets = '',
        [string] $RepoRoot = $script:RepoRoot
    )

    if ($env:RUNNER_ARCH) {
        $runnerArch = switch ($env:RUNNER_ARCH) {
            'X64' { 'amd64' }
            'ARM64' { 'arm64' }
            default { $env:RUNNER_ARCH }
        }
        if ($runnerArch -cne $Architecture) {
            throw "Native verification of linux/$Architecture ran on a '$($env:RUNNER_ARCH)' runner; emulated verification is not accepted."
        }
    }

    $revision = Get-SoveraignGitRevision -RepoRoot $RepoRoot
    $verified = Test-SoveraignPlatformArchive -Path $ArchivePath -Architecture $Architecture -Version $Version -Revision $revision
    $platform = $verified.Platform
    $record = [ordered]@{
        schemaVersion       = 1
        kind                = 'soveraign-native-verification'
        platform            = "linux/$Architecture"
        architecture        = $Architecture
        version             = $Version
        revision            = $revision
        nativeVerified      = $true
        runtimeSmokeTargets = ConvertTo-SoveraignRuntimeTargets -Value $RuntimeSmokeTargets
        archive             = [ordered]@{
            name   = Split-Path -Leaf $verified.Archive.Path
            sha256 = $verified.Archive.Sha256
            bytes  = $verified.Archive.Bytes
        }
        indexDigest         = $verified.Report.IndexDigest
        manifestDigest      = $platform.ManifestDigest
        configDigest        = $platform.ConfigDigest
        attestationDigest   = $platform.AttestationDigest
        run                 = [ordered]@{ id = "$env:GITHUB_RUN_ID"; attempt = "$env:GITHUB_RUN_ATTEMPT" }
    }
    Write-SoveraignJsonFile -InputObject $record -Path $RecordPath
    Write-Host "Recorded native linux/$Architecture verification: manifest $($platform.ManifestDigest)."
    $record
}

function Invoke-SoveraignAssemble {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string] $Tag,
        [Parameter(Mandatory)][string] $InputsDir,
        [Parameter(Mandatory)][string] $OutDir,
        [string] $Revision = $env:GITHUB_SHA,
        [string] $RunId = $env:GITHUB_RUN_ID,
        [string] $RunAttempt = $env:GITHUB_RUN_ATTEMPT
    )

    $semver = Resolve-SoveraignReleaseTag -Tag $Tag
    $version = $semver.Version
    if ($Revision -cnotmatch '^[0-9a-f]{40}$') { throw "Release revision '$Revision' is not a full commit SHA." }
    if ($RunId -cnotmatch '^[1-9]\d*$' -or $RunAttempt -cnotmatch '^[1-9]\d*$') {
        throw 'Release assembly requires the GitHub Actions run ID and attempt.'
    }

    $recordFiles = @(Get-ChildItem -LiteralPath $InputsDir -Recurse -File | Where-Object { $_.Name -cmatch '^soveraign\.(amd64|arm64)\.json$' } | Sort-Object Name)
    if ($recordFiles.Count -ne 2) {
        throw "Both native verification records (amd64 and arm64) are required; found $($recordFiles.Count)."
    }

    $verifiedInputs = [System.Collections.Generic.List[object]]::new()
    $natives = [ordered]@{}
    foreach ($file in $recordFiles) {
        $record = Read-SoveraignJsonFile -Path $file.FullName -Purpose 'Native verification record'
        $arch = [string]$record['architecture']
        if ($record['schemaVersion'] -ne 1 -or $record['kind'] -cne 'soveraign-native-verification' -or
            $file.Name -cne "soveraign.$arch.json" -or $record['platform'] -cne "linux/$arch") {
            throw "Native verification record '$($file.Name)' is malformed."
        }
        if ($natives.Contains($arch)) { throw "Duplicate native verification record for linux/$arch." }
        if ($record['nativeVerified'] -ne $true) { throw "Native verification record for linux/$arch is not verified." }
        if ($record['version'] -cne $version -or $record['revision'] -cne $Revision) {
            throw "Native verification record for linux/$arch does not match release $version at $Revision."
        }
        $targets = [string[]]@($record['runtimeSmokeTargets'])
        [Array]::Sort($targets, [StringComparer]::Ordinal)
        if (($targets -join ',') -cne ($script:RequiredRuntimeSmokeTargets -join ',')) {
            throw "Native verification for linux/$arch did not cover all six official runtimes (found '$($targets -join ',')')."
        }

        $archivePath = Join-Path $file.DirectoryName ([string]$record['archive']['name'])
        $verified = Test-SoveraignPlatformArchive -Path $archivePath -Architecture $arch -Version $version -Revision $Revision
        if ($verified.Archive.Sha256 -cne $record['archive']['sha256'] -or $verified.Archive.Bytes -ne [long]$record['archive']['bytes']) {
            throw "OCI archive for linux/$arch does not match its native verification record checksum or size."
        }
        foreach ($pair in @(
                @('indexDigest', $verified.Report.IndexDigest),
                @('manifestDigest', $verified.Platform.ManifestDigest),
                @('configDigest', $verified.Platform.ConfigDigest),
                @('attestationDigest', $verified.Platform.AttestationDigest))) {
            if ($record[$pair[0]] -cne $pair[1]) {
                throw "Native verification record '$($pair[0])' for linux/$arch does not match the OCI archive."
            }
        }
        $natives[$arch] = $record
        $verifiedInputs.Add($verified)
    }

    $archivePath = Join-Path $OutDir $script:ReleaseArchiveName
    $assembled = New-SoveraignReleaseArchive -Inputs $verifiedInputs.ToArray() -OutputPath $archivePath -Version $version -Revision $Revision
    $final = Test-SoveraignReleaseArchive -Path $assembled.Path -Version $version -Revision $Revision -ExpectedIndexDigest $assembled.IndexDigest -ExpectedSha256 $assembled.Sha256

    $plan = Get-SoveraignTagPlan -Version $version
    $platformRecords = [System.Collections.Generic.List[object]]::new()
    foreach ($arch in $script:SupportedArchitectures) {
        $platform = $final.Platforms["linux/$arch"]
        if ($platform.ManifestDigest -cne $natives[$arch]['manifestDigest'] -or $platform.AttestationDigest -cne $natives[$arch]['attestationDigest']) {
            throw "Assembled linux/$arch content differs from the natively verified content; refusing to release."
        }
        $sbom = Export-SoveraignSbom -Archive $final.Archive -SbomDigest $platform.SbomDigest -Destination (Join-Path $OutDir "soveraign.$arch.spdx.json")
        $platformRecords.Add([ordered]@{
                platform          = "linux/$arch"
                manifestDigest    = $platform.ManifestDigest
                configDigest      = $platform.ConfigDigest
                attestationDigest = $platform.AttestationDigest
                sbom              = [ordered]@{ name = $sbom.Name; sha256 = $sbom.Sha256; bytes = $sbom.Bytes }
                native            = [ordered]@{
                    runId               = [string]$natives[$arch]['run']['id']
                    runAttempt          = [string]$natives[$arch]['run']['attempt']
                    runtimeSmokeTargets = [string[]]@($natives[$arch]['runtimeSmokeTargets'])
                }
            })
    }

    $releaseRecord = [ordered]@{
        schemaVersion    = 1
        kind             = 'soveraign-release'
        tag              = $Tag
        version          = $version
        isPrerelease     = $semver.IsPrerelease
        sourceRepository = $script:CanonicalGitHubRepository
        sourceCommit     = $Revision
        imageRepository  = $script:CanonicalImageRepository
        exactTag         = $plan.OciVersionTag
        floatingTags     = [string[]]@($plan.FloatingTagNames)
        indexDigest      = $final.IndexDigest
        archive          = [ordered]@{ name = $script:ReleaseArchiveName; sha256 = $final.Archive.Sha256; bytes = $final.Archive.Bytes }
        platforms        = $platformRecords.ToArray()
        releaseRun       = [ordered]@{ id = $RunId; attempt = $RunAttempt; workflow = $script:ReleaseWorkflowPath }
        releaseArtifact  = $script:ReleaseArtifactName
    }
    Write-SoveraignJsonFile -InputObject $releaseRecord -Path (Join-Path $OutDir $script:ReleaseRecordName)

    Write-SoveraignOutput -Name 'version' -Value $version
    Write-SoveraignOutput -Name 'index-digest' -Value $final.IndexDigest
    $plannedTags = ($plan.TagNames | ForEach-Object { '`' + $_ + '`' }) -join ', '
    Write-SoveraignSummary -Lines @(
        "### Soveraign $Tag release candidate"
        ''
        "- Source commit: ``$Revision``"
        "- Verified multi-architecture OCI index: ``$($final.IndexDigest)``"
        "- linux/amd64: ``$($final.Platforms['linux/amd64'].ManifestDigest)``"
        "- linux/arm64: ``$($final.Platforms['linux/arm64'].ManifestDigest)``"
        "- Planned Docker Hub tags: $plannedTags"
        "- OCI archive: $($final.Archive.Bytes) bytes, SHA-256 ``$($final.Archive.Sha256)``"
    )
    Write-Host "Assembled verified multi-architecture OCI index $($final.IndexDigest) without rebuilding."
    $releaseRecord
}

function Get-SoveraignReleaseAssetNames {
    [CmdletBinding()]
    param()

    [string[]]@($script:ReleaseRecordName, "$($script:ReleaseArchiveName).sha256", 'soveraign.amd64.spdx.json', 'soveraign.arm64.spdx.json')
}

function Find-SoveraignReleasesByTag {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Repository,
        [Parameter(Mandatory)][string] $Tag
    )

    $releases = Invoke-SoveraignGitHubApi -Endpoint "repos/$Repository/releases?per_page=100"
    , @(@($releases) | Where-Object { $null -ne $_ -and $_['tag_name'] -ceq $Tag })
}

function Invoke-SoveraignDraftRelease {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string] $Tag,
        [Parameter(Mandatory)][string] $AssetsDir,
        [string] $Repository = $env:GITHUB_REPOSITORY
    )

    $semver = Resolve-SoveraignReleaseTag -Tag $Tag
    $expectedNames = Get-SoveraignReleaseAssetNames
    $files = @(Get-ChildItem -LiteralPath $AssetsDir -File | Sort-Object Name)
    $names = [string[]]@($files | ForEach-Object Name)
    $sortedExpected = [string[]]$expectedNames.Clone()
    [Array]::Sort($sortedExpected, [StringComparer]::Ordinal)
    [Array]::Sort($names, [StringComparer]::Ordinal)
    if (($names -join ',') -cne ($sortedExpected -join ',')) {
        throw "Release evidence must contain exactly '$($sortedExpected -join ', ')'; found '$($names -join ', ')'."
    }
    $paths = [string[]]@($files | ForEach-Object FullName)
    $prereleaseFlag = $semver.IsPrerelease.ToString().ToLowerInvariant()

    $existing = Find-SoveraignReleasesByTag -Repository $Repository -Tag $Tag
    if ($existing.Count -gt 1) {
        throw "Found $($existing.Count) GitHub Releases for '$Tag'; manual reconciliation is required."
    }
    if ($existing.Count -eq 0) {
        $arguments = [string[]]@('release', 'create', $Tag) + $paths + @('--repo', $Repository, '--verify-tag', '--draft', '--generate-notes', '--title', $Tag)
        if ($semver.IsPrerelease) { $arguments += '--prerelease' }
        $null = Invoke-SoveraignGh -Arguments $arguments
        Write-Host "Created draft GitHub Release $Tag."
    }
    else {
        $release = $existing[0]
        if ($release['draft'] -ne $true) {
            throw "GitHub Release '$Tag' is already published. Exact releases are immutable; refusing to replace its evidence."
        }
        $null = Invoke-SoveraignGh -Arguments ([string[]]@('release', 'upload', $Tag) + $paths + @('--repo', $Repository, '--clobber'))
        foreach ($asset in @($release['assets'])) {
            if ($asset['name'] -cnotin $expectedNames) {
                $null = Invoke-SoveraignGitHubApi -Endpoint "repos/$Repository/releases/assets/$($asset['id'])" -Method DELETE
                Write-Host "Removed stale draft asset '$($asset['name'])'."
            }
        }
        if ([bool]$release['prerelease'] -ne $semver.IsPrerelease) {
            $null = Invoke-SoveraignGitHubApi -Endpoint "repos/$Repository/releases/$($release['id'])" -Method PATCH -Field @("prerelease=$prereleaseFlag")
        }
        Write-Host "Reconciled existing draft GitHub Release $Tag with the newly verified evidence."
    }

    $drafts = Find-SoveraignReleasesByTag -Repository $Repository -Tag $Tag
    if ($drafts.Count -ne 1 -or $drafts[0]['draft'] -ne $true) {
        throw "Expected exactly one draft GitHub Release for '$Tag' after reconciliation."
    }
    $draft = $drafts[0]
    if ([bool]$draft['prerelease'] -ne $semver.IsPrerelease) {
        throw "Draft GitHub Release '$Tag' prerelease flag does not match its Semantic Version."
    }
    $attached = @{}
    foreach ($asset in @($draft['assets'])) {
        $attached[[string]$asset['name']] = $asset
    }
    $attachedNames = [string[]]@($attached.Keys)
    [Array]::Sort($attachedNames, [StringComparer]::Ordinal)
    if (($attachedNames -join ',') -cne ($sortedExpected -join ',')) {
        throw "Draft GitHub Release '$Tag' assets '$($attachedNames -join ', ')' do not match the verified evidence."
    }
    foreach ($file in $files) {
        $asset = $attached[$file.Name]
        $digest = "sha256:$(Get-SoveraignFileSha256 -Path $file.FullName)"
        if ([long]$asset['size'] -ne $file.Length -or $asset['digest'] -cne $digest) {
            throw "Draft GitHub Release asset '$($file.Name)' does not match the verified evidence (expected $digest)."
        }
    }

    Write-SoveraignSummary -Lines @("### Draft GitHub Release $Tag", '', "- Release evidence verified: $($sortedExpected -join ', ')", '- Publish the draft release to request Docker Hub promotion through the Production environment.')
    Write-Host "Verified $($files.Count) evidence asset(s) on draft GitHub Release $Tag."
}

function Assert-SoveraignReleaseRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary] $Record,
        [Parameter(Mandatory)][string] $Tag,
        [Parameter(Mandatory)][string] $Commit
    )

    $semver = Resolve-SoveraignReleaseTag -Tag $Tag
    $plan = Get-SoveraignTagPlan -Version $semver.Version
    $checks = [ordered]@{
        schemaVersion    = ($Record['schemaVersion'] -eq 1)
        kind             = ($Record['kind'] -ceq 'soveraign-release')
        tag              = ($Record['tag'] -ceq $Tag)
        version          = ($Record['version'] -ceq $semver.Version)
        isPrerelease     = ($Record['isPrerelease'] -eq $semver.IsPrerelease)
        sourceRepository = ($Record['sourceRepository'] -ceq $script:CanonicalGitHubRepository)
        sourceCommit     = ($Record['sourceCommit'] -ceq $Commit)
        imageRepository  = ($Record['imageRepository'] -ceq $script:CanonicalImageRepository)
        exactTag         = ($Record['exactTag'] -ceq $plan.OciVersionTag)
        floatingTags     = ((@($Record['floatingTags']) -join ',') -ceq ($plan.FloatingTagNames -join ','))
        indexDigest      = ([string]$Record['indexDigest'] -cmatch $script:DigestPattern)
        archive          = ($Record['archive'] -is [System.Collections.IDictionary] -and $Record['archive']['name'] -ceq $script:ReleaseArchiveName -and [string]$Record['archive']['sha256'] -cmatch '^[0-9a-f]{64}$')
        platforms        = ((@($Record['platforms'] | ForEach-Object { $_['platform'] }) -join ',') -ceq 'linux/amd64,linux/arm64')
        releaseRun       = ($Record['releaseRun'] -is [System.Collections.IDictionary] -and [string]$Record['releaseRun']['id'] -cmatch '^[1-9]\d*$' -and $Record['releaseRun']['workflow'] -ceq $script:ReleaseWorkflowPath)
        releaseArtifact  = ($Record['releaseArtifact'] -ceq $script:ReleaseArtifactName)
    }
    foreach ($platform in @($Record['platforms'])) {
        foreach ($key in 'manifestDigest', 'configDigest', 'attestationDigest') {
            if ([string]$platform[$key] -cnotmatch $script:DigestPattern) { $checks['platforms'] = $false }
        }
    }
    $failed = @($checks.Keys | Where-Object { -not $checks[$_] })
    if ($failed.Count -gt 0) {
        throw "Release record does not match the resolved release identity ($($failed -join ', '))."
    }
}

function Invoke-SoveraignResolve {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string] $Tag,
        [Parameter(Mandatory)][string] $ResolvedDir,
        [string] $Repository = $env:GITHUB_REPOSITORY,
        [string] $EventName = $env:GITHUB_EVENT_NAME,
        [string] $EventPath = $env:GITHUB_EVENT_PATH,
        [string] $Ref = $env:GITHUB_REF
    )

    if ($Repository -cne $script:CanonicalGitHubRepository) {
        throw "Production deployment is restricted to '$($script:CanonicalGitHubRepository)'; got '$Repository'."
    }
    $semver = Resolve-SoveraignReleaseTag -Tag $Tag

    $eventReleaseId = $null
    if ($EventName -ceq 'workflow_dispatch') {
        if ($Ref -cne 'refs/heads/main') {
            throw "Deployment recovery must be dispatched from 'refs/heads/main'; got '$Ref'."
        }
    }
    elseif ($EventName -ceq 'release') {
        $payload = Read-SoveraignJsonFile -Path $EventPath -Purpose 'Release event payload'
        if ($payload['action'] -cne 'published' -or $payload['release'] -isnot [System.Collections.IDictionary] -or $payload['release']['tag_name'] -cne $Tag) {
            throw 'Unexpected release event payload for production deployment.'
        }
        $eventReleaseId = $payload['release']['id']
    }
    else {
        throw "Unsupported deployment trigger '$EventName'."
    }

    $release = Invoke-SoveraignGitHubApi -Endpoint "repos/$Repository/releases/tags/$Tag" -AllowNotFound
    if ($null -eq $release) {
        throw "No published GitHub Release exists for '$Tag'. Drafts are never deployed."
    }
    if ($release['draft'] -eq $true -or -not $release['published_at']) {
        throw "GitHub Release '$Tag' is not published. Drafts are never deployed."
    }
    if ([bool]$release['prerelease'] -ne $semver.IsPrerelease) {
        throw "GitHub Release '$Tag' prerelease flag does not match its Semantic Version."
    }
    if ($null -ne $eventReleaseId -and $eventReleaseId -ne $release['id']) {
        throw 'Published release ID changed during resolution.'
    }

    $commit = [string](Invoke-SoveraignGitHubApi -Endpoint "repos/$Repository/commits/$Tag")['sha']
    if ($commit -cnotmatch '^[0-9a-f]{40}$') {
        throw "Unable to resolve the commit for release tag '$Tag'."
    }
    $comparison = Invoke-SoveraignGitHubApi -Endpoint "repos/$Repository/compare/$commit...main"
    if ($comparison['status'] -cnotin @('ahead', 'identical')) {
        throw "Release commit '$commit' is not in main branch history (status '$($comparison['status'])')."
    }

    $asset = @(@($release['assets']) | Where-Object { $_['name'] -ceq $script:ReleaseRecordName })
    if ($asset.Count -ne 1 -or [string]$asset[0]['digest'] -cnotmatch $script:DigestPattern) {
        throw "Published release '$Tag' is missing the authoritative '$($script:ReleaseRecordName)' evidence asset."
    }
    New-Item -ItemType Directory -Path $ResolvedDir -Force | Out-Null
    $null = Invoke-SoveraignGh -Arguments @('release', 'download', $Tag, '--repo', $Repository, '--pattern', $script:ReleaseRecordName, '--dir', $ResolvedDir, '--clobber')
    $recordPath = Join-Path $ResolvedDir $script:ReleaseRecordName
    if (-not (Test-Path -LiteralPath $recordPath -PathType Leaf)) {
        throw "Release evidence '$($script:ReleaseRecordName)' could not be downloaded."
    }
    $recordSha = Get-SoveraignFileSha256 -Path $recordPath
    if ("sha256:$recordSha" -cne $asset[0]['digest'] -or (Get-Item -LiteralPath $recordPath).Length -ne [long]$asset[0]['size']) {
        throw "Downloaded release evidence does not match the published asset digest."
    }
    $record = Read-SoveraignJsonFile -Path $recordPath -Purpose 'Release record'
    Assert-SoveraignReleaseRecord -Record $record -Tag $Tag -Commit $commit

    $runId = [string]$record['releaseRun']['id']
    $run = Invoke-SoveraignGitHubApi -Endpoint "repos/$Repository/actions/runs/$runId"
    if ($run['path'] -cne $script:ReleaseWorkflowPath -or $run['event'] -cne 'push' -or $run['head_sha'] -cne $commit -or
        $run['head_branch'] -cne $Tag -or $run['status'] -cne 'completed' -or $run['conclusion'] -cne 'success') {
        throw "Release workflow run $runId is not a successful tag push of '$Tag' at '$commit'; refusing stale or unverified evidence."
    }

    $artifacts = Invoke-SoveraignGitHubApi -Endpoint "repos/$Repository/actions/runs/$runId/artifacts?name=$($script:ReleaseArtifactName)"
    $matching = @(@($artifacts['artifacts']) | Where-Object { $null -ne $_ -and $_['name'] -ceq $script:ReleaseArtifactName })
    if ($matching.Count -ne 1 -or $matching[0]['expired'] -eq $true) {
        throw "Verified release artifact '$($script:ReleaseArtifactName)' from run $runId is expired or unavailable. Soveraign never rebuilds a verified release; publish a new patch release instead."
    }

    $identity = [ordered]@{
        tag          = $Tag
        version      = $semver.Version
        isPrerelease = $semver.IsPrerelease
        sha          = $commit
        releaseId    = $release['id']
        runId        = $runId
        artifactId   = $matching[0]['id']
        recordSha256 = $recordSha
    }
    Write-SoveraignJsonFile -InputObject $identity -Path (Join-Path $ResolvedDir 'identity.json')
    Write-SoveraignOutput -Name 'version' -Value $semver.Version
    Write-SoveraignOutput -Name 'sha' -Value $commit
    Write-SoveraignOutput -Name 'run-id' -Value $runId
    Write-Host "Resolved published release $Tag at $commit from release run $runId."
    $identity
}

function Read-SoveraignResolvedRelease {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $ResolvedDir)

    $identity = Read-SoveraignJsonFile -Path (Join-Path $ResolvedDir 'identity.json') -Purpose 'Resolved release identity'
    $recordPath = Join-Path $ResolvedDir $script:ReleaseRecordName
    $record = Read-SoveraignJsonFile -Path $recordPath -Purpose 'Resolved release record'
    if ((Get-SoveraignFileSha256 -Path $recordPath) -cne $identity['recordSha256']) {
        throw 'Resolved release record changed after resolution.'
    }
    Assert-SoveraignReleaseRecord -Record $record -Tag $identity['tag'] -Commit $identity['sha']
    [pscustomobject]@{ Identity = $identity; Record = $record; RecordPath = $recordPath }
}

function Invoke-SoveraignVerifyRelease {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $ResolvedDir,
        [Parameter(Mandatory)][string] $ArtifactDir
    )

    $resolved = Read-SoveraignResolvedRelease -ResolvedDir $ResolvedDir
    $record = $resolved.Record
    $artifactRecordPath = Join-Path $ArtifactDir $script:ReleaseRecordName
    if (-not (Test-Path -LiteralPath $artifactRecordPath -PathType Leaf) -or (Get-SoveraignFileSha256 -Path $artifactRecordPath) -cne $resolved.Identity['recordSha256']) {
        throw 'Release artifact record differs from the published release evidence; refusing stale or substituted artifacts.'
    }

    $archivePath = Join-Path $ArtifactDir $script:ReleaseArchiveName
    $checksumPath = "$archivePath.sha256"
    $expectedChecksum = "$($record['archive']['sha256'])  $($script:ReleaseArchiveName)"
    if (-not (Test-Path -LiteralPath $checksumPath -PathType Leaf) -or (Get-Content -LiteralPath $checksumPath -Raw).Trim() -cne $expectedChecksum) {
        throw 'Release archive checksum file does not match the release record.'
    }
    $final = Test-SoveraignReleaseArchive -Path $archivePath -Version $record['version'] -Revision $record['sourceCommit'] -ExpectedIndexDigest $record['indexDigest'] -ExpectedSha256 $record['archive']['sha256']
    foreach ($platformRecord in @($record['platforms'])) {
        $platform = $final.Platforms[[string]$platformRecord['platform']]
        if ($platform.ManifestDigest -cne $platformRecord['manifestDigest'] -or $platform.ConfigDigest -cne $platformRecord['configDigest'] -or $platform.AttestationDigest -cne $platformRecord['attestationDigest']) {
            throw "Release archive content for $($platformRecord['platform']) differs from the release record."
        }
        $sbomPath = Join-Path $ArtifactDir ([string]$platformRecord['sbom']['name'])
        if (-not (Test-Path -LiteralPath $sbomPath -PathType Leaf) -or (Get-SoveraignFileSha256 -Path $sbomPath) -cne $platformRecord['sbom']['sha256']) {
            throw "SBOM evidence for $($platformRecord['platform']) does not match the release record."
        }
    }

    Write-SoveraignSummary -Lines @("### Verified Soveraign $($record['tag']) release artifact", '', "- OCI index: ``$($record['indexDigest'])``", "- Release run: $($record['releaseRun']['id'])", "- Source commit: ``$($record['sourceCommit'])``")
    Write-Host "Verified release artifact for $($record['tag']) ($($record['indexDigest']))."
    $final.IndexDigest
}

function Publish-SoveraignImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $ArchivePath,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $IndexDigest,
        [string] $Repository = $script:CanonicalImageRepository
    )

    $plan = Get-SoveraignTagPlan -Version $Version -Repository $Repository
    $published = [System.Collections.Generic.List[object]]::new()

    $existing = Get-SoveraignRegistryManifest -Reference $plan.ExactTag
    $existingDigest = if ($null -ne $existing) { $existing.Digest } else { $null }
    $action = Resolve-SoveraignExactTagAction -Tag $plan.ExactTag -ExpectedDigest $IndexDigest -ExistingDigest $existingDigest
    if ($action -ceq 'Publish') {
        $null = Invoke-Skopeo -Arguments @('copy', '--all', '--preserve-digests', "oci-archive:$($ArchivePath):$($plan.OciVersionTag)", "docker://$($plan.ExactTag)")
    }
    $actual = Get-SoveraignRegistryManifest -Reference $plan.ExactTag
    if ($null -eq $actual -or $actual.Digest -cne $IndexDigest) {
        throw "Registry tag '$($plan.ExactTag)' does not reference the verified index '$IndexDigest' after promotion."
    }
    $published.Add([pscustomobject]@{ tag = $plan.OciVersionTag; action = $action; digest = $IndexDigest; family = 'exact' })

    foreach ($tagName in $plan.FloatingTagNames) {
        $reference = "$($plan.Repository):$tagName"
        $current = Get-SoveraignRegistryManifest -Reference $reference
        $currentDigest = $null
        $currentVersion = $null
        if ($null -ne $current) {
            $currentDigest = $current.Digest
            $annotations = $current.Document['annotations']
            if ($annotations -is [System.Collections.IDictionary]) { $currentVersion = [string]$annotations['org.opencontainers.image.version'] }
        }
        $floatingAction = Resolve-SoveraignFloatingTagAction -Tag $reference -Version $Version -ExpectedDigest $IndexDigest -ExistingDigest $currentDigest -ExistingVersion $currentVersion
        if ($floatingAction -ceq 'Publish') {
            $null = Invoke-Skopeo -Arguments @('copy', '--all', '--preserve-digests', "docker://$($plan.Repository)@$IndexDigest", "docker://$reference")
            $after = Get-SoveraignRegistryManifest -Reference $reference
            if ($null -eq $after -or $after.Digest -cne $IndexDigest) {
                throw "Registry tag '$reference' does not reference the verified index '$IndexDigest' after promotion."
            }
            $published.Add([pscustomobject]@{ tag = $tagName; action = $floatingAction; digest = $IndexDigest; family = 'floating' })
        }
        elseif ($floatingAction -ceq 'Retain') {
            Write-Host "Floating tag '$reference' already references newer version $currentVersion; retaining it to prevent regression."
            $published.Add([pscustomobject]@{ tag = $tagName; action = $floatingAction; digest = $currentDigest; family = 'floating' })
        }
        else {
            $published.Add([pscustomobject]@{ tag = $tagName; action = $floatingAction; digest = $IndexDigest; family = 'floating' })
        }
    }

    , $published.ToArray()
}

function Invoke-SoveraignPublish {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $ResolvedDir,
        [Parameter(Mandatory)][string] $ArtifactDir,
        [Parameter(Mandatory)][string] $OutDir,
        [string] $DockerConfigPath = (Get-SoveraignDockerConfigPath)
    )

    $null = Assert-SoveraignDockerHubCredential -ConfigPath $DockerConfigPath
    $resolved = Read-SoveraignResolvedRelease -ResolvedDir $ResolvedDir
    $record = $resolved.Record
    $archivePath = Join-Path $ArtifactDir $script:ReleaseArchiveName
    if (-not (Test-Path -LiteralPath $archivePath -PathType Leaf) -or (Get-SoveraignFileSha256 -Path $archivePath) -cne $record['archive']['sha256']) {
        throw 'Release archive does not match the verified release record; refusing to promote.'
    }

    $published = Publish-SoveraignImage -ArchivePath ([System.IO.Path]::GetFullPath($archivePath)) -Version $record['version'] -IndexDigest $record['indexDigest'] -Repository $record['imageRepository']
    Write-SoveraignJsonFile -InputObject ([ordered]@{ tag = $record['tag']; indexDigest = $record['indexDigest']; tags = $published }) -Path (Join-Path $OutDir 'published.json')

    Write-SoveraignOutput -Name 'index-digest' -Value $record['indexDigest']
    foreach ($platformRecord in @($record['platforms'])) {
        $arch = ([string]$platformRecord['platform']).Split('/')[1]
        Write-SoveraignOutput -Name "$arch-digest" -Value $platformRecord['manifestDigest']
    }
    Write-Host "Promoted $($record['tag']) to $($record['imageRepository'])@$($record['indexDigest']) without rebuilding."
    $published
}

function Invoke-SoveraignVerifyPublished {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $ResolvedDir,
        [Parameter(Mandatory)][string] $OutDir
    )

    $resolved = Read-SoveraignResolvedRelease -ResolvedDir $ResolvedDir
    $record = $resolved.Record
    $published = Read-SoveraignJsonFile -Path (Join-Path $OutDir 'published.json') -Purpose 'Publication record'
    $repository = [string]$record['imageRepository']
    $expected = [string]$record['indexDigest']
    $semver = ConvertTo-SoveraignSemVer -Version $record['version']

    $exact = Get-SoveraignRegistryManifest -Reference "$($repository):$($record['exactTag'])"
    if ($null -eq $exact -or $exact.Digest -cne $expected) {
        throw "Published exact tag '$($record['exactTag'])' does not reference '$expected'."
    }
    $publishedTags = @{}
    foreach ($entry in @($published['tags'])) { $publishedTags[[string]$entry['tag']] = $entry }
    foreach ($tagName in @($record['floatingTags'])) {
        $entry = $publishedTags[[string]$tagName]
        if ($null -eq $entry) { throw "Floating tag '$tagName' has no publication decision." }
        $current = Get-SoveraignRegistryManifest -Reference "$($repository):$tagName"
        if ($entry['action'] -cin @('Publish', 'Current')) {
            if ($null -eq $current -or $current.Digest -cne $expected) {
                throw "Published floating tag '$tagName' does not reference '$expected'."
            }
        }
        else {
            $currentVersion = if ($null -ne $current -and $current.Document['annotations'] -is [System.Collections.IDictionary]) { [string]$current.Document['annotations']['org.opencontainers.image.version'] } else { '' }
            $decision = Resolve-SoveraignFloatingTagAction -Tag $tagName -Version $record['version'] -ExpectedDigest $expected -ExistingDigest $(if ($current) { $current.Digest } else { $null }) -ExistingVersion $currentVersion
            if ($decision -cne 'Retain') {
                throw "Floating tag '$tagName' was retained but no longer references a newer release."
            }
        }
    }

    $index = $exact.Document
    $annotations = $index['annotations']
    if ($index['mediaType'] -cne $script:OciIndexMediaType -or $annotations -isnot [System.Collections.IDictionary] -or
        $annotations['org.opencontainers.image.version'] -cne $record['version'] -or $annotations['org.opencontainers.image.revision'] -cne $record['sourceCommit']) {
        throw 'Published OCI index metadata does not match the release record.'
    }
    $descriptors = @($index['manifests'])
    foreach ($platformRecord in @($record['platforms'])) {
        $arch = ([string]$platformRecord['platform']).Split('/')[1]
        $platformMatch = @($descriptors | Where-Object { $_['digest'] -ceq $platformRecord['manifestDigest'] -and $_['platform'] -is [System.Collections.IDictionary] -and $_['platform']['os'] -ceq 'linux' -and $_['platform']['architecture'] -ceq $arch })
        $attestationMatch = @($descriptors | Where-Object { $_['digest'] -ceq $platformRecord['attestationDigest'] -and $_['annotations'] -is [System.Collections.IDictionary] -and $_['annotations']['vnd.docker.reference.digest'] -ceq $platformRecord['manifestDigest'] })
        if ($platformMatch.Count -ne 1 -or $attestationMatch.Count -ne 1) {
            throw "Published OCI index does not contain the verified $($platformRecord['platform']) manifest and its attestation."
        }
        foreach ($digest in @($platformRecord['manifestDigest'], $platformRecord['attestationDigest'])) {
            $child = Get-SoveraignRegistryManifest -Reference "$repository@$digest"
            if ($null -eq $child -or $child.Digest -cne $digest) {
                throw "Published manifest '$digest' is missing or was rewritten by the registry."
            }
        }
    }
    if ($descriptors.Count -ne 4) {
        throw "Published OCI index contains $($descriptors.Count) manifests; expected exactly two platforms and two attestations."
    }

    $subjects = [string[]]@($expected) + [string[]]@($record['platforms'] | ForEach-Object { [string]$_['manifestDigest'] })
    foreach ($digest in $subjects) {
        foreach ($source in @('--bundle-from-oci', $null)) {
            $arguments = [System.Collections.Generic.List[string]]::new()
            $arguments.AddRange([string[]]@('attestation', 'verify', "oci://$repository@$digest", '--repo', $script:CanonicalGitHubRepository, '--signer-workflow', "$($script:CanonicalGitHubRepository)/$($script:DeployWorkflowPath)"))
            if ($source) { $arguments.Add($source) }
            $null = Invoke-SoveraignGh -Arguments $arguments.ToArray()
        }
    }

    $tagLines = @($published['tags'] | ForEach-Object { '- `' + "$($repository):$($_['tag'])" + '` (' + $_['action'] + ')' })
    Write-SoveraignSummary -Lines (@(
            "### Soveraign $($record['tag']) distributed"
            ''
            "- Docker Hub index: ``$repository@$expected``"
            "- Source commit: ``$($record['sourceCommit'])``"
            "- Release run: $($record['releaseRun']['id'])"
            "- Prerelease: $($semver.IsPrerelease.ToString().ToLowerInvariant())"
            '- Registry manifests, platform coverage, content digests, and GitHub attestations (registry and GitHub API) verified.'
        ) + $tagLines)
    Write-Host "Verified Docker Hub publication and attestations for $($record['tag'])."
}

#endregion

Export-ModuleMember -Function @(
    'ConvertTo-SoveraignSemVer'
    'Compare-SoveraignStableVersion'
    'Resolve-SoveraignReleaseTag'
    'Get-SoveraignTagPlan'
    'Resolve-SoveraignExactTagAction'
    'Resolve-SoveraignFloatingTagAction'
    'Invoke-SoveraignNativeCommand'
    'Invoke-SoveraignGh'
    'Invoke-SoveraignGitHubApi'
    'Invoke-Skopeo'
    'Get-SoveraignRegistryManifest'
    'Assert-SoveraignDockerHubCredential'
    'Read-SoveraignOciArchive'
    'Test-SoveraignPlatformArchive'
    'Test-SoveraignReleaseArchive'
    'New-SoveraignReleaseArchive'
    'Export-SoveraignSbom'
    'Get-SoveraignReleaseAssetNames'
    'Assert-SoveraignReleaseRecord'
    'Invoke-SoveraignValidateTag'
    'Invoke-SoveraignRecordNative'
    'Invoke-SoveraignAssemble'
    'Invoke-SoveraignDraftRelease'
    'Invoke-SoveraignResolve'
    'Invoke-SoveraignVerifyRelease'
    'Publish-SoveraignImage'
    'Invoke-SoveraignPublish'
    'Invoke-SoveraignVerifyPublished'
)
