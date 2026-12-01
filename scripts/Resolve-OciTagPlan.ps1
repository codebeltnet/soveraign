#requires -Version 7.4
# Resolves the Soveraign OCI tag plan for a Semantic Version.
# Stable releases: exact (MAJOR.MINOR.PATCH), minor (MAJOR.MINOR), and major (MAJOR) tags.
# Prereleases: the complete prerelease version only. `latest` is never produced.
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $Version,
    [string] $Repository = 'docker.io/codebeltnet/soveraign'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'SoveraignRelease.psm1')
Get-SoveraignTagPlan -Version $Version -Repository $Repository
