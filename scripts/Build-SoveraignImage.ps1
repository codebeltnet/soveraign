#requires -Version 7.4
[CmdletBinding()]
param(
    [string] $Repository = 'docker.io/codebeltnet/soveraign',
    [string] $Version,
    [ValidateSet('linux/amd64', 'linux/arm64')]
    [string] $Platform,
    [switch] $Load,
    [string] $ArchivePath,
    [string] $MetadataFile,
    [switch] $AllowEmulated,
    [switch] $PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path

$hostArchRaw = (& docker info --format '{{.Architecture}}' 2>&1)
if ($LASTEXITCODE -ne 0) {
    throw "Unable to inspect Docker engine architecture: $($hostArchRaw -join "`n")"
}
$hostArch = switch ($hostArchRaw.ToString().Trim()) {
    'x86_64'  { 'amd64' }
    'amd64'   { 'amd64' }
    'aarch64' { 'arm64' }
    'arm64'   { 'arm64' }
    default   { throw "Unsupported Docker host architecture '$hostArchRaw'." }
}
$nativePlatform = "linux/$hostArch"

if (-not $Platform) {
    $Platform = $nativePlatform
}

if (-not $AllowEmulated -and $Platform -cne $nativePlatform) {
    throw "Refusing non-native build for '$Platform' on host '$nativePlatform'. Pass -AllowEmulated only for local experimentation; release verification requires native runners."
}

if (-not $Load -and -not $ArchivePath) {
    $Load = $true
}

if (-not $Version) {
    $Version = & (Join-Path $PSScriptRoot 'Get-SoveraignVersion.ps1') -RepoRoot $repoRoot
}

$tagPlan = & (Join-Path $PSScriptRoot 'Resolve-OciTagPlan.ps1') -Version $Version -Repository $Repository
$primaryTag = $tagPlan.ExactTag

$revision = (& git -C $repoRoot rev-parse HEAD 2>&1).ToString().Trim()
if ($LASTEXITCODE -ne 0 -or $revision -cnotmatch '^[0-9a-f]{40}$') {
    throw "Unable to determine Git commit SHA for '$repoRoot'."
}
$created = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')

$dockerfile = Join-Path $repoRoot 'docker/Dockerfile'
$buildArgs = @(
    'buildx', 'build',
    '--platform', $Platform,
    '--file', $dockerfile,
    '--build-arg', "SOVERAIGN_VERSION=$Version",
    '--build-arg', "SOVERAIGN_REVISION=$revision",
    '--build-arg', "SOVERAIGN_CREATED=$created",
    '--tag', $primaryTag
)

$archiveFullPath = $null
if ($ArchivePath) {
    $archiveFullPath = [System.IO.Path]::GetFullPath($ArchivePath, (Get-Location).Path)
    New-Item -ItemType Directory -Path (Split-Path -Parent $archiveFullPath) -Force | Out-Null
    # Export once with BuildKit SBOM and maximum SLSA provenance bound to the named platform manifest.
    $buildArgs += @('--sbom=true', '--provenance=mode=max', '--output', "type=oci,dest=$archiveFullPath,name=$primaryTag")
}
elseif ($Load) {
    $buildArgs += '--load'
}

$buildArgs += $repoRoot

Write-Host "Building Soveraign $Version ($Platform) from $revision..."
& docker @buildArgs
if ($LASTEXITCODE -ne 0) {
    throw "docker buildx build failed with exit code $LASTEXITCODE."
}

$archiveSha256 = $null
$archiveBytes = $null
if ($archiveFullPath) {
    $archiveSha256 = (Get-FileHash -LiteralPath $archiveFullPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $archiveBytes = (Get-Item -LiteralPath $archiveFullPath).Length
    Set-Content -LiteralPath "$archiveFullPath.sha256" -Value "$archiveSha256  $(Split-Path -Leaf $archiveFullPath)" -Encoding utf8NoBOM
}

$result = [pscustomobject]@{
    Version       = $Version
    Revision      = $revision
    Created       = $created
    Platform      = $Platform
    NativeBuild   = ($Platform -ceq $nativePlatform)
    ImageTag      = $primaryTag
    ArchivePath   = $archiveFullPath
    ArchiveSha256 = $archiveSha256
    ArchiveBytes  = $archiveBytes
}

if ($MetadataFile) {
    $metaFullPath = [System.IO.Path]::GetFullPath($MetadataFile, (Get-Location).Path)
    $metaDir = Split-Path -Parent $metaFullPath
    if ($metaDir) {
        New-Item -ItemType Directory -Path $metaDir -Force | Out-Null
    }
    $result | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $metaFullPath -Encoding utf8NoBOM
}

if ($PassThru) {
    return $result
}
