#requires -Version 7.0
[CmdletBinding()]
param(
    [string] $RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path,
    [string] $TagPrefix = 'v',
    [string] $MinimumMajorMinor = '0.1',
    [switch] $SkipRestore,
    [switch] $AsObject
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Push-Location -LiteralPath $RepoRoot
try {
    if (-not $SkipRestore) {
        $restoreOut = & dotnet tool restore 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "dotnet tool restore failed (exit $LASTEXITCODE): $($restoreOut -join "`n")"
        }
    }

    $minverArgs = @(
        'tool', 'run', 'minver',
        '--tag-prefix', $TagPrefix,
        '--minimum-major-minor', $MinimumMajorMinor,
        '--verbosity', 'error'
    )
    $rawVersion = (& dotnet @minverArgs 2>&1)
    if ($LASTEXITCODE -ne 0) {
        throw "minver failed (exit $LASTEXITCODE): $($rawVersion -join "`n")"
    }

    $version = (@($rawVersion) | ForEach-Object { $_.ToString().Trim() } | Where-Object { $_ -ne '' } | Select-Object -Last 1)
    $semverPattern = '^(?<major>0|[1-9]\d*)\.(?<minor>0|[1-9]\d*)\.(?<patch>0|[1-9]\d*)(?:-(?<prerelease>[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+(?<metadata>[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$'
    if ($version -cnotmatch $semverPattern) {
        throw "MinVer produced an unexpected version string: '$version'."
    }

    if (-not $AsObject) {
        return $version
    }

    $prerelease = if ($Matches.ContainsKey('prerelease')) { $Matches['prerelease'] } else { '' }
    [pscustomobject]@{
        Version      = $version
        Major        = [int]$Matches['major']
        Minor        = [int]$Matches['minor']
        Patch        = [int]$Matches['patch']
        Prerelease   = $prerelease
        IsPrerelease = [bool]($prerelease -ne '')
    }
}
finally {
    Pop-Location
}
