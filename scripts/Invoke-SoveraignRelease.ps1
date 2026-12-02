#requires -Version 7.4
# Entry point used by the GitHub Actions release lifecycle (container.yml, release.yml, deploy.yml).
# All logic lives in SoveraignRelease.psm1; this script only maps workflow commands to module functions.
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('ValidateTag', 'RecordNative', 'Assemble', 'Split', 'VerifyProvenance', 'DraftRelease', 'Resolve', 'Restore', 'Publish', 'VerifyPublished')]
    [string] $Command,
    [string] $Tag = $env:GITHUB_REF_NAME,
    [string] $Architecture,
    [string] $ArchivePath,
    [string] $Version,
    [string] $RecordPath,
    [string] $RuntimeSmokeTargets = '',
    [string] $InputsDir = 'inputs',
    [string] $OutDir = 'out',
    [string] $AssetsDir = 'assets',
    [string] $ResolvedDir = 'resolved',
    [string] $ArtifactDir = 'artifact'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'SoveraignRelease.psm1')

switch ($Command) {
    'ValidateTag' { $null = Invoke-SoveraignValidateTag -Tag $Tag }
    'RecordNative' { $null = Invoke-SoveraignRecordNative -Architecture $Architecture -ArchivePath $ArchivePath -Version $Version -RecordPath $RecordPath -RuntimeSmokeTargets $RuntimeSmokeTargets }
    'Assemble' { $null = Invoke-SoveraignAssemble -Tag $Tag -InputsDir $InputsDir -OutDir $OutDir }
    'Split' { $null = Invoke-SoveraignSplit -OutDir $OutDir -AssetsDir $AssetsDir }
    'VerifyProvenance' { Invoke-SoveraignVerifyProvenance -Tag $Tag -ArchivePath $ArchivePath -AssetsDir $AssetsDir }
    'DraftRelease' { Invoke-SoveraignDraftRelease -Tag $Tag -AssetsDir $AssetsDir }
    'Resolve' { $null = Invoke-SoveraignResolve -Tag $Tag -ResolvedDir $ResolvedDir }
    'Restore' { $null = Invoke-SoveraignRestore -ResolvedDir $ResolvedDir -ArtifactDir $ArtifactDir }
    'Publish' { $null = Invoke-SoveraignPublish -ResolvedDir $ResolvedDir -ArtifactDir $ArtifactDir -OutDir $OutDir }
    'VerifyPublished' { Invoke-SoveraignVerifyPublished -ResolvedDir $ResolvedDir -OutDir $OutDir }
}
