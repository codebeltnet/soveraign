#requires -Version 7.4
# Runs all Soveraign Pester suites and enforces 100% code coverage of the release engineering tooling.
[CmdletBinding()]
param(
    [string] $CoverageOutputDir,
    [switch] $SkipCoverageGate
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
Import-Module Pester -MinimumVersion 5.7.1

$coveredFiles = @(
    'scripts/SoveraignRelease.psm1'
    'scripts/Invoke-SoveraignRelease.ps1'
    'scripts/Resolve-OciTagPlan.ps1'
    'scripts/Build-SoveraignImage.ps1'
) | ForEach-Object { Join-Path $repoRoot $_ }

$config = New-PesterConfiguration
$config.Run.Path = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.Tests.ps1' | ForEach-Object FullName)
$config.Run.PassThru = $true
$config.Output.Verbosity = 'Detailed'
$config.CodeCoverage.Enabled = $true
$config.CodeCoverage.Path = $coveredFiles
$config.CodeCoverage.CoveragePercentTarget = 100
if ($CoverageOutputDir) {
    New-Item -ItemType Directory -Path $CoverageOutputDir -Force | Out-Null
    $config.CodeCoverage.OutputPath = Join-Path $CoverageOutputDir 'coverage.xml'
    $config.CodeCoverage.OutputFormat = 'JaCoCo'
}
else {
    $config.CodeCoverage.OutputPath = Join-Path ([System.IO.Path]::GetTempPath()) "soveraign-coverage-$([guid]::NewGuid().ToString('N')).xml"
}

$result = Invoke-Pester -Configuration $config
if ($result.FailedCount -gt 0 -or $result.Result -ne 'Passed') {
    throw "Pester reported $($result.FailedCount) failed test(s) and result '$($result.Result)'."
}

$coverage = $result.CodeCoverage
$percent = [Math]::Round($coverage.CoveragePercent, 2)
Write-Host "Release tooling coverage: $percent% ($($coverage.CommandsExecutedCount)/$($coverage.CommandsAnalyzedCount) commands)."
if (-not $SkipCoverageGate -and $coverage.CommandsMissedCount -gt 0) {
    $missed = $coverage.CommandsMissed | ForEach-Object { "  $([System.IO.Path]::GetRelativePath($repoRoot, $_.File)):$($_.Line) $($_.Command)" }
    throw "Release tooling coverage is $percent%; 100% is required. Missed commands:`n$($missed -join "`n")"
}
