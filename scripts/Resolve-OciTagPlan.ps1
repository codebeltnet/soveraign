#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $Version,
    [string] $Repository = 'ghcr.io/codebeltnet/soveraign',
    [switch] $IncludeMajorConvenienceTag
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$normalizedRepo = $Repository.Trim().TrimEnd('/')
if ($normalizedRepo -cnotmatch '^[a-z0-9]+(?:[._-][a-z0-9]+)*(?::[0-9]+)?(?:/[a-z0-9]+(?:[._-][a-z0-9]+)*)+$') {
    throw "Invalid OCI repository reference '$Repository'. Use a lowercase registry/namespace/name without a tag."
}

$semverPattern = '^(?<major>0|[1-9]\d*)\.(?<minor>0|[1-9]\d*)\.(?<patch>0|[1-9]\d*)(?:-(?<prerelease>[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+(?<metadata>[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$'
if ($Version -cnotmatch $semverPattern) {
    throw "Version '$Version' is not valid Semantic Versioning 2.0."
}

$major = [int]$Matches['major']
$minor = [int]$Matches['minor']
$patch = [int]$Matches['patch']
$prerelease = if ($Matches.ContainsKey('prerelease')) { $Matches['prerelease'] } else { '' }
$isPrerelease = $prerelease -ne ''

# OCI tags cannot contain '+' build metadata. Strip build metadata if present.
$ociVersionTag = if ($isPrerelease) { "$major.$minor.$patch-$prerelease" } else { "$major.$minor.$patch" }

$exactTags = @("${normalizedRepo}:${ociVersionTag}")
$convenienceTags = @()

# Prereleases must never overwrite stable or convenience tags.
if (-not $isPrerelease -and $IncludeMajorConvenienceTag) {
    $convenienceTags = @("${normalizedRepo}:${major}")
}

$allTags = @($exactTags + $convenienceTags)

[pscustomobject]@{
    Version         = $Version
    OciVersionTag   = $ociVersionTag
    Repository      = $normalizedRepo
    Major           = $major
    Minor           = $minor
    Patch           = $patch
    IsPrerelease    = $isPrerelease
    ExactTags       = $exactTags
    ConvenienceTags = $convenienceTags
    Tags            = $allTags
}
