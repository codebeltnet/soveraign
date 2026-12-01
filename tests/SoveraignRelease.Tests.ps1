#requires -Version 7.4
# Unit tests for the Soveraign release engineering lifecycle (scripts/SoveraignRelease.psm1 and its entry points).
# All registry and GitHub interactions are simulated; these tests are not evidence of real publication.

BeforeAll {
    $script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
    $script:ModulePath = Join-Path $script:RepoRoot 'scripts/SoveraignRelease.psm1'
    Import-Module $script:ModulePath -Force

    $script:Rev = '0123456789abcdef0123456789abcdef01234567'
    $script:OtherRev = 'fedcba9876543210fedcba9876543210fedcba98'
    $script:Source = 'https://github.com/codebeltnet/soveraign'
    $script:Repo = 'docker.io/codebeltnet/soveraign'
    $script:IndexType = 'application/vnd.oci.image.index.v1+json'
    $script:ManifestType = 'application/vnd.oci.image.manifest.v1+json'
    $script:SixRuntimes = 'codex,claude,antigravity,opencode,copilot,freebuff'

    function ConvertTo-TestBytes {
        param($InputObject)
        if ($InputObject -is [byte[]]) { return , $InputObject }
        if ($InputObject -is [string]) { return , [System.Text.UTF8Encoding]::new($false).GetBytes($InputObject) }
        , [System.Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject $InputObject -Compress -Depth 64))
    }

    function Get-TestDigest {
        param([byte[]] $Bytes)
        'sha256:' + [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
    }

    function New-TestDescriptor {
        param([string] $MediaType, [byte[]] $Bytes, [System.Collections.IDictionary] $Extra = @{})
        $descriptor = [ordered]@{ mediaType = $MediaType; digest = (Get-TestDigest $Bytes); size = $Bytes.Length }
        foreach ($key in $Extra.Keys) { $descriptor[$key] = $Extra[$key] }
        $descriptor
    }

    function Add-TestTarEntry {
        param($Writer, [string] $Name, [byte[]] $Bytes, [string] $Type = 'RegularFile', [string] $LinkName)
        $entry = [System.Formats.Tar.UstarTarEntry]::new([System.Formats.Tar.TarEntryType]$Type, $Name)
        if ($LinkName) { $entry.LinkName = $LinkName }
        if ($Type -eq 'RegularFile') { $entry.DataStream = [System.IO.MemoryStream]::new($Bytes) }
        $Writer.WriteEntry($entry)
    }

    function New-TestOciArchive {
        param(
            [Parameter(Mandatory)][string] $Path,
            [string[]] $Architectures = @('amd64'),
            [string] $Version = '0.1.0',
            [string] $Revision = $script:Rev,
            [switch] $Release,
            [hashtable] $Mutate = @{},
            [hashtable] $ExtraEntries = @{},
            [string[]] $OmitBlobs = @(),
            [string[]] $CorruptBlobs = @(),
            [string[]] $ExtraBlobs = @(),
            [switch] $DotSlash,
            [switch] $Directories,
            [int] $SbomPadding = 0,
            [switch] $DuplicateLayout,
            [switch] $DuplicateIndex,
            [switch] $DuplicateBlob,
            [switch] $NoLayout,
            [switch] $NoIndex,
            [string] $LayoutVersion = '1.0.0',
            [switch] $Symlink,
            [string] $ProvenanceType = 'https://slsa.dev/provenance/v1'
        )

        $blobs = [ordered]@{}
        $roles = @{}
        $descriptors = [System.Collections.Generic.List[object]]::new()
        $addBlob = {
            param([string] $Role, [string] $Arch, [byte[]] $Bytes)
            $digest = Get-TestDigest $Bytes
            $blobs[$digest] = $Bytes
            $roles["$Arch/$Role"] = $digest
        }
        $invokeMutation = {
            param([string] $Name, $Object, [string] $Arch)
            if ($Mutate.ContainsKey($Name)) { & $Mutate[$Name] $Object $Arch }
        }

        foreach ($arch in $Architectures) {
            $layerBytes = ConvertTo-TestBytes "layer-$arch-content"
            $emptyBytes = [byte[]]@()
            & $addBlob 'layer' $arch $layerBytes
            & $addBlob 'empty' $arch $emptyBytes

            $config = [ordered]@{
                architecture = $arch
                os           = 'linux'
                config       = [ordered]@{
                    Labels = [ordered]@{
                        'org.opencontainers.image.version'  = $Version
                        'org.opencontainers.image.revision' = $Revision
                        'org.opencontainers.image.source'   = $script:Source
                    }
                }
            }
            & $invokeMutation 'Config' $config $arch
            $configBytes = ConvertTo-TestBytes $config
            & $addBlob 'config' $arch $configBytes

            $manifest = [ordered]@{
                schemaVersion = 2
                mediaType     = $script:ManifestType
                config        = New-TestDescriptor 'application/vnd.oci.image.config.v1+json' $configBytes
                layers        = @(
                    (New-TestDescriptor 'application/vnd.oci.image.layer.v1.tar+gzip' $layerBytes),
                    (New-TestDescriptor 'application/vnd.oci.image.layer.v1.tar+gzip' $emptyBytes)
                )
            }
            & $invokeMutation 'Manifest' $manifest $arch
            $manifestBytes = ConvertTo-TestBytes $manifest
            & $addBlob 'manifest' $arch $manifestBytes
            $manifestDigest = Get-TestDigest $manifestBytes

            $subject = @([ordered]@{ name = "pkg:docker/codebeltnet/soveraign@$Version"; digest = [ordered]@{ sha256 = $manifestDigest.Substring(7) } })
            $sbom = [ordered]@{
                _type         = 'https://in-toto.io/Statement/v1'
                predicateType = 'https://spdx.dev/Document'
                subject       = $subject
                predicate     = [ordered]@{ spdxVersion = 'SPDX-2.3'; packages = @([ordered]@{ name = 'soveraign' }); padding = ('x' * $SbomPadding) }
            }
            & $invokeMutation 'Sbom' $sbom $arch
            $argsObject = [ordered]@{ 'build-arg:SOVERAIGN_VERSION' = $Version; 'build-arg:SOVERAIGN_REVISION' = $Revision }
            $predicate = if ($ProvenanceType -eq 'https://slsa.dev/provenance/v0.2') {
                [ordered]@{ buildType = 'buildkit'; invocation = [ordered]@{ parameters = [ordered]@{ args = $argsObject } } }
            }
            else {
                [ordered]@{ buildDefinition = [ordered]@{ externalParameters = [ordered]@{ request = [ordered]@{ args = $argsObject } } } }
            }
            $provenance = [ordered]@{ _type = 'https://in-toto.io/Statement/v1'; predicateType = $ProvenanceType; subject = $subject; predicate = $predicate }
            & $invokeMutation 'Provenance' $provenance $arch

            $sbomBytes = ConvertTo-TestBytes $sbom
            $provenanceBytes = ConvertTo-TestBytes $provenance
            $attConfigBytes = ConvertTo-TestBytes '{}'
            & $addBlob 'sbom' $arch $sbomBytes
            & $addBlob 'provenance' $arch $provenanceBytes
            & $addBlob 'attconfig' $arch $attConfigBytes

            $attestation = [ordered]@{
                schemaVersion = 2
                mediaType     = $script:ManifestType
                artifactType  = 'application/vnd.docker.attestation.manifest.v1+json'
                config        = New-TestDescriptor 'application/vnd.oci.empty.v1+json' $attConfigBytes
                layers        = @(
                    (New-TestDescriptor 'application/vnd.in-toto+json' $sbomBytes @{ annotations = [ordered]@{ 'in-toto.io/predicate-type' = 'https://spdx.dev/Document' } }),
                    (New-TestDescriptor 'application/vnd.in-toto+json' $provenanceBytes @{ annotations = [ordered]@{ 'in-toto.io/predicate-type' = $ProvenanceType } })
                )
                subject       = New-TestDescriptor $script:ManifestType $manifestBytes
            }
            & $invokeMutation 'Attestation' $attestation $arch
            $attestationBytes = ConvertTo-TestBytes $attestation
            & $addBlob 'attestation' $arch $attestationBytes

            $descriptors.Add((New-TestDescriptor $script:ManifestType $manifestBytes @{ platform = [ordered]@{ architecture = $arch; os = 'linux' } }))
            $descriptors.Add((New-TestDescriptor $script:ManifestType $attestationBytes @{
                        annotations = [ordered]@{ 'vnd.docker.reference.digest' = $manifestDigest; 'vnd.docker.reference.type' = 'attestation-manifest' }
                        platform    = [ordered]@{ architecture = 'unknown'; os = 'unknown' }
                    }))
        }

        $index = [ordered]@{ schemaVersion = 2; mediaType = $script:IndexType; manifests = $descriptors.ToArray() }
        if ($Release) {
            $index['annotations'] = [ordered]@{
                'org.opencontainers.image.revision' = $Revision
                'org.opencontainers.image.source'   = $script:Source
                'org.opencontainers.image.version'  = $Version
            }
        }
        & $invokeMutation 'Index' $index ''
        $indexBytes = ConvertTo-TestBytes $index
        & $addBlob 'index' '' $indexBytes

        $layout = [ordered]@{
            schemaVersion = 2
            mediaType     = $script:IndexType
            manifests     = @(New-TestDescriptor $script:IndexType $indexBytes @{ annotations = [ordered]@{ 'org.opencontainers.image.ref.name' = $Version } })
        }
        & $invokeMutation 'Layout' $layout ''
        foreach ($extra in $ExtraBlobs) {
            & $addBlob "extra-$extra" '' (ConvertTo-TestBytes $extra)
        }

        $prefix = if ($DotSlash) { './' } else { '' }
        $omitted = @($OmitBlobs | ForEach-Object { $roles[$_] })
        $corrupt = @($CorruptBlobs | ForEach-Object { $roles[$_] })
        New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
        $stream = [System.IO.File]::Create($Path)
        try {
            $writer = [System.Formats.Tar.TarWriter]::new($stream, [System.Formats.Tar.TarEntryFormat]::Ustar, $true)
            try {
                if ($Directories) {
                    Add-TestTarEntry $writer "${prefix}blobs/" $null 'Directory'
                    Add-TestTarEntry $writer "${prefix}blobs/sha256/" $null 'Directory'
                }
                if (-not $NoLayout) {
                    Add-TestTarEntry $writer "${prefix}oci-layout" (ConvertTo-TestBytes ([ordered]@{ imageLayoutVersion = $LayoutVersion }))
                    if ($DuplicateLayout) { Add-TestTarEntry $writer "${prefix}oci-layout" (ConvertTo-TestBytes ([ordered]@{ imageLayoutVersion = $LayoutVersion })) }
                }
                if (-not $NoIndex) {
                    Add-TestTarEntry $writer "${prefix}index.json" (ConvertTo-TestBytes $layout)
                    if ($DuplicateIndex) { Add-TestTarEntry $writer "${prefix}index.json" (ConvertTo-TestBytes $layout) }
                }
                foreach ($digest in $blobs.Keys) {
                    if ($digest -in $omitted) { continue }
                    [byte[]] $bytes = $blobs[$digest]
                    if ($digest -in $corrupt) { $bytes = ConvertTo-TestBytes 'corrupted' }
                    Add-TestTarEntry $writer "${prefix}blobs/sha256/$($digest.Substring(7))" $bytes
                }
                if ($DuplicateBlob) {
                    $first = @($blobs.Keys)[0]
                    Add-TestTarEntry $writer "${prefix}blobs/sha256/$($first.Substring(7))" $blobs[$first]
                }
                foreach ($name in $ExtraEntries.Keys) {
                    Add-TestTarEntry $writer $name $ExtraEntries[$name]
                }
                if ($Symlink) {
                    Add-TestTarEntry $writer 'link' $null 'SymbolicLink' 'index.json'
                }
            }
            finally {
                $writer.Dispose()
            }
        }
        finally {
            $stream.Dispose()
        }

        [pscustomobject]@{ Path = $Path; IndexDigest = (Get-TestDigest $indexBytes); Roles = $roles; Blobs = $blobs }
    }

    function New-TestNativeInputs {
        param([Parameter(Mandatory)][string] $Root, [string] $Version = '0.1.0', [string] $Targets = $script:SixRuntimes)
        Mock Get-SoveraignGitRevision -ModuleName SoveraignRelease { $script:Rev }
        $env:GITHUB_RUN_ID = '4242'
        $env:GITHUB_RUN_ATTEMPT = '1'
        foreach ($arch in 'amd64', 'arm64') {
            $dir = Join-Path $Root "soveraign-native-$arch"
            $archive = New-TestOciArchive -Path (Join-Path $dir "soveraign.$arch.oci.tar") -Architectures @($arch) -Version $Version
            $null = Invoke-SoveraignRecordNative -Architecture $arch -ArchivePath $archive.Path -Version $Version -RecordPath (Join-Path $dir "soveraign.$arch.json") -RuntimeSmokeTargets $Targets
        }
    }

    function Set-TestRecordField {
        param([string] $Path, [scriptblock] $Change)
        $record = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $Path -Raw) -AsHashtable -Depth 100
        & $Change $record
        ConvertTo-Json -InputObject $record -Depth 64 | Set-Content -LiteralPath $Path -Encoding utf8NoBOM
    }

    function New-TestNativeResult {
        param([int] $ExitCode = 0, [string] $StdOut = '', [string] $StdErr = '')
        [pscustomobject]@{ ExitCode = $ExitCode; StdOut = [System.Text.UTF8Encoding]::new($false).GetBytes($StdOut); StdErr = $StdErr }
    }
}

AfterAll {
    Remove-Item Env:GITHUB_RUN_ID, Env:GITHUB_RUN_ATTEMPT, Env:GITHUB_OUTPUT, Env:GITHUB_STEP_SUMMARY, Env:RUNNER_ARCH -ErrorAction SilentlyContinue
}

Describe 'Semantic versioning and OCI tag policy' {
    It 'parses stable and prerelease versions and rejects invalid input' {
        $stable = ConvertTo-SoveraignSemVer -Version '1.2.3'
        $stable.IsPrerelease | Should -BeFalse
        $stable.Major | Should -Be 1
        $pre = ConvertTo-SoveraignSemVer -Version '0.2.0-rc.1'
        $pre.IsPrerelease | Should -BeTrue
        $pre.Prerelease | Should -Be 'rc.1'
        { ConvertTo-SoveraignSemVer -Version '01.2.3' } | Should -Throw '*not valid Semantic Versioning*'
        { ConvertTo-SoveraignSemVer -Version '1.2.3+build.5' } | Should -Throw '*build metadata*'
        (ConvertTo-SoveraignSemVer -Version '1.2.3+build.5' -AllowBuildMetadata).Version | Should -Be '1.2.3'
    }

    It 'compares stable versions by major, minor, and patch' -ForEach @(
        @{ Left = '1.0.0'; Right = '0.9.9'; Expected = 1 }
        @{ Left = '0.1.0'; Right = '0.2.0'; Expected = -1 }
        @{ Left = '0.1.2'; Right = '0.1.1'; Expected = 1 }
        @{ Left = '0.1.1'; Right = '0.1.2'; Expected = -1 }
        @{ Left = '0.1.1'; Right = '0.1.1'; Expected = 0 }
    ) {
        Compare-SoveraignStableVersion -Left (ConvertTo-SoveraignSemVer $Left) -Right (ConvertTo-SoveraignSemVer $Right) | Should -Be $Expected
    }

    It 'validates release tags' {
        (Resolve-SoveraignReleaseTag -Tag 'v0.1.0').Version | Should -Be '0.1.0'
        { Resolve-SoveraignReleaseTag -Tag '0.1.0' } | Should -Throw "*'v' prefix*"
        { Resolve-SoveraignReleaseTag -Tag 'v0.1' } | Should -Throw '*not ''v'' followed by a Semantic Version*'
        { Resolve-SoveraignReleaseTag -Tag 'v0.1.0+meta' } | Should -Throw '*build metadata*'
    }

    It 'publishes exact, minor, and major tags for stable releases' -ForEach @(
        @{ Version = '0.1.0'; Tags = @('0.1.0', '0.1', '0') }
        @{ Version = '0.1.1'; Tags = @('0.1.1', '0.1', '0') }
        @{ Version = '0.1.2'; Tags = @('0.1.2', '0.1', '0') }
        @{ Version = '0.2.0'; Tags = @('0.2.0', '0.2', '0') }
        @{ Version = '1.0.0'; Tags = @('1.0.0', '1.0', '1') }
    ) {
        $plan = Get-SoveraignTagPlan -Version $Version
        $plan.Repository | Should -Be $script:Repo
        $plan.TagNames | Should -Be $Tags
        $plan.ExactTag | Should -Be "$($script:Repo):$($Tags[0])"
        $plan.Tags | Should -Be @($Tags | ForEach-Object { "$($script:Repo):$_" })
        $plan.Tags | Should -Not -Contain "$($script:Repo):latest"
    }

    It 'publishes only the complete prerelease version and never floating tags' {
        $plan = Get-SoveraignTagPlan -Version '0.2.0-rc.1'
        $plan.IsPrerelease | Should -BeTrue
        $plan.TagNames | Should -Be @('0.2.0-rc.1')
        $plan.FloatingTags | Should -BeNullOrEmpty
    }

    It 'strips build metadata, rejects invalid repositories, and rejects overlong tags' {
        (Get-SoveraignTagPlan -Version '1.2.3+build.42').OciVersionTag | Should -Be '1.2.3'
        { Get-SoveraignTagPlan -Version '1.0.0' -Repository 'Docker.io/Bad' } | Should -Throw '*Invalid OCI repository*'
        { Get-SoveraignTagPlan -Version "1.0.0-$('a' * 130)" } | Should -Throw '*not a valid OCI tag*'
    }

    It 'keeps exact version tags immutable while allowing idempotent recovery' {
        Resolve-SoveraignExactTagAction -Tag 't' -ExpectedDigest 'sha256:a' -ExistingDigest $null | Should -Be 'Publish'
        Resolve-SoveraignExactTagAction -Tag 't' -ExpectedDigest 'sha256:a' -ExistingDigest 'sha256:a' | Should -Be 'Current'
        { Resolve-SoveraignExactTagAction -Tag 't' -ExpectedDigest 'sha256:a' -ExistingDigest 'sha256:b' } | Should -Throw '*immutable*'
    }

    It 'protects floating tags from regression and prerelease updates' {
        $params = @{ Tag = 'repo:0'; ExpectedDigest = 'sha256:new' }
        Resolve-SoveraignFloatingTagAction @params -Version '0.1.0' -ExistingDigest $null | Should -Be 'Publish'
        Resolve-SoveraignFloatingTagAction @params -Version '0.1.0' -ExistingDigest 'sha256:new' | Should -Be 'Current'
        Resolve-SoveraignFloatingTagAction @params -Version '0.1.3' -ExistingDigest 'sha256:old' -ExistingVersion '0.2.0' | Should -Be 'Retain'
        Resolve-SoveraignFloatingTagAction @params -Version '0.2.1' -ExistingDigest 'sha256:old' -ExistingVersion '0.2.0' | Should -Be 'Publish'
        { Resolve-SoveraignFloatingTagAction @params -Version '0.2.0-rc.1' -ExistingDigest $null } | Should -Throw '*Prerelease*must never*'
        { Resolve-SoveraignFloatingTagAction @params -Version '0.2.0' -ExistingDigest 'sha256:old' -ExistingVersion '' } | Should -Throw '*unidentified*'
        { Resolve-SoveraignFloatingTagAction @params -Version '0.2.0' -ExistingDigest 'sha256:old' -ExistingVersion 'garbage' } | Should -Throw '*unrecognized version*'
        { Resolve-SoveraignFloatingTagAction @params -Version '0.2.0' -ExistingDigest 'sha256:old' -ExistingVersion '0.3.0-rc.1' } | Should -Throw '*prerelease*'
        { Resolve-SoveraignFloatingTagAction @params -Version '0.2.0' -ExistingDigest 'sha256:old' -ExistingVersion '0.2.0' } | Should -Throw '*immutable*'
    }

    It 'resolves the tag plan through Resolve-OciTagPlan.ps1 with Docker Hub as the default repository' {
        $plan = & (Join-Path $script:RepoRoot 'scripts/Resolve-OciTagPlan.ps1') -Version '0.1.0'
        $plan.Tags | Should -Be @("$($script:Repo):0.1.0", "$($script:Repo):0.1", "$($script:Repo):0")
    }
}

Describe 'Process, GitHub, and registry primitives' {
    It 'runs native commands capturing exact stdout bytes, stderr, and exit codes' {
        $pwsh = (Get-Process -Id $PID).Path
        $result = Invoke-SoveraignNativeCommand -FilePath $pwsh -ArgumentList @('-NoProfile', '-Command', '[Console]::Out.Write(''out''); [Console]::Error.Write(''err''); exit 3')
        $result.ExitCode | Should -Be 3
        [System.Text.Encoding]::UTF8.GetString($result.StdOut) | Should -Be 'out'
        $result.StdErr | Should -Be 'err'
    }

    Context 'gh wrappers' {
        It 'returns gh output and fails with context' {
            Mock Invoke-SoveraignNativeCommand -ModuleName SoveraignRelease { New-TestNativeResult -StdOut 'ok' }
            Invoke-SoveraignGh -Arguments @('release', 'view') | Should -Be 'ok'
            Mock Invoke-SoveraignNativeCommand -ModuleName SoveraignRelease { New-TestNativeResult -ExitCode 1 -StdErr 'boom' }
            { Invoke-SoveraignGh -Arguments @('attestation') } | Should -Throw '*gh attestation failed (exit 1): boom*'
        }

        It 'parses API JSON, passes methods and fields, and handles not found' {
            Mock Invoke-SoveraignNativeCommand -ModuleName SoveraignRelease { New-TestNativeResult -StdOut '[{"a":1}]' }
            $result = Invoke-SoveraignGitHubApi -Endpoint 'repos/x/releases' -Method PATCH -Field @('prerelease=true')
            @($result).Count | Should -Be 1
            Should -Invoke Invoke-SoveraignNativeCommand -ModuleName SoveraignRelease -ParameterFilter { ($ArgumentList -join ' ') -eq 'api repos/x/releases --method PATCH -F prerelease=true' }

            Mock Invoke-SoveraignNativeCommand -ModuleName SoveraignRelease { New-TestNativeResult -StdOut '' }
            Invoke-SoveraignGitHubApi -Endpoint 'x' | Should -BeNullOrEmpty

            Mock Invoke-SoveraignNativeCommand -ModuleName SoveraignRelease { New-TestNativeResult -ExitCode 1 -StdErr 'gh: Not Found (HTTP 404)' }
            Invoke-SoveraignGitHubApi -Endpoint 'x' -AllowNotFound | Should -BeNullOrEmpty
            { Invoke-SoveraignGitHubApi -Endpoint 'x' } | Should -Throw '*gh api x failed*'
        }
    }

    Context 'skopeo wrappers' {
        It 'returns skopeo output and fails closed' {
            Mock Invoke-SoveraignNativeCommand -ModuleName SoveraignRelease { New-TestNativeResult -StdOut 'copied' }
            Mock Write-Host -ModuleName SoveraignRelease {}
            [System.Text.Encoding]::UTF8.GetString((Invoke-Skopeo -Arguments @('copy'))) | Should -Be 'copied'
            Mock Invoke-SoveraignNativeCommand -ModuleName SoveraignRelease { New-TestNativeResult }
            $null = Invoke-Skopeo -Arguments @('copy')
            Should -Invoke Write-Host -ModuleName SoveraignRelease -Times 1 -Exactly
            Mock Invoke-SoveraignNativeCommand -ModuleName SoveraignRelease { New-TestNativeResult -ExitCode 1 -StdErr 'denied' }
            { Invoke-Skopeo -Arguments @('copy') } | Should -Throw '*skopeo copy failed (exit 1): denied*'
        }

        It 'computes the digest of the exact raw manifest bytes' {
            Mock Invoke-SoveraignNativeCommand -ModuleName SoveraignRelease { New-TestNativeResult -StdOut '{"mediaType":"x"}' }
            $manifest = Get-SoveraignRegistryManifest -Reference 'docker.io/a/b:1'
            $manifest.Digest | Should -Be (Get-TestDigest (ConvertTo-TestBytes '{"mediaType":"x"}'))
            $manifest.Document['mediaType'] | Should -Be 'x'
        }

        It 'treats unknown manifests as absent and fails closed on other errors' {
            Mock Invoke-SoveraignNativeCommand -ModuleName SoveraignRelease { New-TestNativeResult -ExitCode 1 -StdErr 'reading manifest 9 in x: manifest unknown' }
            Get-SoveraignRegistryManifest -Reference 'x:9' | Should -BeNullOrEmpty
            Mock Invoke-SoveraignNativeCommand -ModuleName SoveraignRelease { New-TestNativeResult -ExitCode 1 -StdErr 'unauthorized: authentication required' }
            { Get-SoveraignRegistryManifest -Reference 'x:9' } | Should -Throw '*failing closed*'
        }
    }

    Context 'Docker Hub credentials for promotion and attestation' {
        It 'accepts inline Docker Hub credentials written by docker login' {
            $path = Join-Path $TestDrive 'docker-ok.json'
            '{"auths":{"https://index.docker.io/v1/":{"auth":"dXNlcjpwYXNz"}}}' | Set-Content -LiteralPath $path
            Assert-SoveraignDockerHubCredential -ConfigPath $path | Should -Be 'https://index.docker.io/v1/'
        }

        It 'rejects missing, foreign, credential-store-only, and malformed configurations' -ForEach @(
            @{ Json = $null; Expected = '*not available*' }
            @{ Json = '{"auths":{"ghcr.io":{"auth":"eDp5"}}}'; Expected = '*No inline Docker Hub credential*' }
            @{ Json = '{"auths":{},"credsStore":"desktop"}'; Expected = "*credsStore 'desktop'*" }
            @{ Json = '[]'; Expected = '*No inline Docker Hub credential*' }
        ) {
            $path = Join-Path $TestDrive "docker-$([guid]::NewGuid().ToString('N')).json"
            if ($Json) { $Json | Set-Content -LiteralPath $path }
            { Assert-SoveraignDockerHubCredential -ConfigPath $path } | Should -Throw $Expected
        }

        It 'defaults to ~/.docker/config.json, which actions/attest reads' {
            Mock Test-Path -ModuleName SoveraignRelease { $false }
            { Assert-SoveraignDockerHubCredential } | Should -Throw "*$([IO.Path]::Combine('.docker', 'config.json').Replace('\', '?'))*"
        }
    }
}

Describe 'OCI archive verification' {
    It 'verifies a native platform archive with SBOM and provenance attestations' {
        $fixture = New-TestOciArchive -Path (Join-Path $TestDrive 'ok/amd64.oci.tar') -Directories -DotSlash -SbomPadding 1100000
        $result = Test-SoveraignPlatformArchive -Path $fixture.Path -Architecture amd64 -Version '0.1.0' -Revision $script:Rev
        $result.Platform.ManifestDigest | Should -Be $fixture.Roles['amd64/manifest']
        $result.Platform.ConfigDigest | Should -Be $fixture.Roles['amd64/config']
        $result.Platform.SbomDigest | Should -Be $fixture.Roles['amd64/sbom']
        $result.Report.IndexDigest | Should -Be $fixture.IndexDigest
        $result.Archive.Blobs[$fixture.Roles['amd64/sbom']].Content | Should -BeNullOrEmpty
    }

    It 'accepts SLSA v0.2 provenance and additional custom in-toto predicates' {
        $custom = {
            param($attestation)
            $subjectHex = $attestation['subject']['digest'].Substring(7)
            $bytes = ConvertTo-TestBytes ('{"_type":"https://in-toto.io/Statement/v1","predicateType":"https://example.invalid/custom","subject":[{"digest":{"sha256":"' + $subjectHex + '"}}]}')
            $blobs[(Get-TestDigest $bytes)] = $bytes
            $layers = [System.Collections.Generic.List[object]]::new($attestation['layers'])
            $layers.Add((New-TestDescriptor 'application/vnd.in-toto+json' $bytes @{ annotations = [ordered]@{ 'in-toto.io/predicate-type' = 'https://example.invalid/custom' } }))
            $attestation['layers'] = $layers.ToArray()
        }
        $fixture = New-TestOciArchive -Path (Join-Path $TestDrive 'v02/arm64.oci.tar') -Architectures @('arm64') -ProvenanceType 'https://slsa.dev/provenance/v0.2'
        (Test-SoveraignPlatformArchive -Path $fixture.Path -Architecture arm64 -Version '0.1.0' -Revision $script:Rev).Platform.ProvenanceDigest | Should -Be $fixture.Roles['arm64/provenance']

        $customFixture = New-TestOciArchive -Path (Join-Path $TestDrive 'custom/amd64.oci.tar') -Mutate @{ Attestation = $custom }
        (Test-SoveraignPlatformArchive -Path $customFixture.Path -Architecture amd64 -Version '0.1.0' -Revision $script:Rev).Platform.SbomDigest | Should -Be $customFixture.Roles['amd64/sbom']
    }

    It 'rejects malformed archives: <Name>' -ForEach @(
        @{ Name = 'missing file'; Params = @{ NoFile = $true }; Expected = '*does not exist*' }
        @{ Name = 'symbolic link entry'; Params = @{ Symlink = $true }; Expected = '*unsupported type*' }
        @{ Name = 'duplicate oci-layout'; Params = @{ DuplicateLayout = $true }; Expected = "*duplicate entry 'oci-layout'*" }
        @{ Name = 'duplicate index.json'; Params = @{ DuplicateIndex = $true }; Expected = "*duplicate entry 'index.json'*" }
        @{ Name = 'duplicate blob'; Params = @{ DuplicateBlob = $true }; Expected = '*duplicate blob*' }
        @{ Name = 'corrupt small blob'; Params = @{ CorruptBlobs = @('amd64/layer') }; Expected = '*does not match its digest*' }
        @{ Name = 'corrupt large blob'; Params = @{ CorruptBlobs = @('amd64/sbom'); SbomPadding = 1100000 }; Expected = '*does not match its digest*' }
        @{ Name = 'unexpected entry'; Params = @{ ExtraEntries = @{ 'notes.txt' = [byte[]]@(1) } }; Expected = "*Unexpected OCI archive entry 'notes.txt'*" }
        @{ Name = 'missing oci-layout'; Params = @{ NoLayout = $true }; Expected = "*missing 'oci-layout'*" }
        @{ Name = 'missing index.json'; Params = @{ NoIndex = $true }; Expected = "*missing 'index.json'*" }
        @{ Name = 'unsupported layout version'; Params = @{ LayoutVersion = '2.0.0' }; Expected = '*unsupported oci-layout version*' }
        @{ Name = 'unreferenced blob'; Params = @{ ExtraBlobs = @('stray') }; Expected = '*unreferenced blob*' }
    ) {
        $path = Join-Path $TestDrive "malformed/$([guid]::NewGuid().ToString('N')).oci.tar"
        if (-not $Params.ContainsKey('NoFile')) {
            $null = New-TestOciArchive -Path $path @Params
        }
        { Test-SoveraignPlatformArchive -Path $path -Architecture amd64 -Version '0.1.0' -Revision $script:Rev } | Should -Throw $Expected
    }

    It 'rejects invalid OCI structure: <Name>' -ForEach @(
        @{ Name = 'layout not an index'; Mutate = @{ Layout = { param($o) $o['mediaType'] = 'x' } }; Expected = '*not a valid OCI image layout index*' }
        @{ Name = 'layout with two entries'; Mutate = @{ Layout = { param($o) $o['manifests'] = @($o['manifests'][0], $o['manifests'][0]) } }; Expected = '*exactly one image index; found 2*' }
        @{ Name = 'layout entry not an index'; Mutate = @{ Layout = { param($o) $o['manifests'][0]['mediaType'] = 'x' } }; Expected = '*must reference an OCI image index*' }
        @{ Name = 'layout ref name mismatch'; Mutate = @{ Layout = { param($o) $o['manifests'][0]['annotations'] = $null } }; Expected = '*reference name*does not match*' }
        @{ Name = 'layout descriptor not an object'; Mutate = @{ Layout = { param($o) $o['manifests'] = @('text') } }; Expected = '*descriptor is missing or malformed*' }
        @{ Name = 'invalid descriptor digest'; Mutate = @{ Layout = { param($o) $o['manifests'][0]['digest'] = 'md5:1' } }; Expected = '*invalid digest*' }
        @{ Name = 'invalid descriptor size'; Mutate = @{ Layout = { param($o) $o['manifests'][0]['size'] = 'big' } }; Expected = '*invalid size*' }
        @{ Name = 'descriptor size mismatch'; Mutate = @{ Layout = { param($o) $o['manifests'][0]['size'] = 1 } }; Expected = '*does not match descriptor size*' }
        @{ Name = 'image index media type'; Mutate = @{ Index = { param($o) $o['mediaType'] = 'x' } }; Expected = '*not an OCI image index*' }
        @{ Name = 'index entry not a manifest'; Mutate = @{ Index = { param($o) $o['manifests'][0]['mediaType'] = 'x' } }; Expected = '*is not an OCI image manifest*' }
        @{ Name = 'attestation with platform'; Mutate = @{ Index = { param($o) $o['manifests'][1]['platform']['os'] = 'linux' } }; Expected = '*unknown/unknown platform*' }
        @{ Name = 'duplicate attestation'; Mutate = @{ Index = { param($o) $o['manifests'] = @($o['manifests'][0], $o['manifests'][1], $o['manifests'][1]) } }; Expected = '*more than one attestation manifest*' }
        @{ Name = 'duplicate platform'; Mutate = @{ Index = { param($o) $o['manifests'] = @($o['manifests'][0], $o['manifests'][0], $o['manifests'][1]) } }; Expected = '*more than one linux/amd64 manifest*' }
        @{ Name = 'unexpected runtime manifest'; Mutate = @{ Index = { param($o) $o['manifests'][0].Remove('platform') } }; Expected = '*Unexpected runtime or unattached*' }
        @{ Name = 'variant manifest'; Mutate = @{ Index = { param($o) $o['manifests'][0]['platform']['variant'] = 'v8' } }; Expected = '*Unexpected runtime or unattached*' }
        @{ Name = 'unattached attestation'; Mutate = @{ Index = { param($o) $o['manifests'][1]['annotations']['vnd.docker.reference.digest'] = 'sha256:' + ('0' * 64) } }; Expected = '*No attestation manifest references*' }
        @{ Name = 'extra unattached attestation'; Mutate = @{ Index = { param($o) $extra = [ordered]@{}; foreach ($k in $o['manifests'][1].Keys) { $extra[$k] = $o['manifests'][1][$k] }; $extra['annotations'] = [ordered]@{ 'vnd.docker.reference.digest' = 'sha256:' + ('1' * 64); 'vnd.docker.reference.type' = 'attestation-manifest' }; $o['manifests'] = @($o['manifests'] + $extra) } }; Expected = '*do not reference a platform manifest*' }
        @{ Name = 'image manifest media type'; Mutate = @{ Manifest = { param($o) $o['mediaType'] = 'x' } }; Expected = '*image manifest is not an OCI image manifest*' }
        @{ Name = 'config media type'; Mutate = @{ Manifest = { param($o) $o['config']['mediaType'] = 'x' } }; Expected = '*unexpected media type*' }
        @{ Name = 'config architecture'; Mutate = @{ Config = { param($o) $o['architecture'] = 'arm64' } }; Expected = "*declares 'linux/arm64'*" }
        @{ Name = 'config without labels'; Mutate = @{ Config = { param($o) $o['config'] = [ordered]@{} } }; Expected = '*has no OCI labels*' }
        @{ Name = 'config without config section'; Mutate = @{ Config = { param($o) $o.Remove('config') } }; Expected = '*has no OCI labels*' }
        @{ Name = 'version label mismatch'; Mutate = @{ Config = { param($o) $o['config']['Labels']['org.opencontainers.image.version'] = '9.9.9' } }; Expected = '*org.opencontainers.image.version*' }
        @{ Name = 'source label mismatch'; Mutate = @{ Config = { param($o) $o['config']['Labels']['org.opencontainers.image.source'] = 'https://example.invalid' } }; Expected = '*org.opencontainers.image.source*' }
        @{ Name = 'no layers'; Mutate = @{ Manifest = { param($o) $o['layers'] = @() } }; Expected = '*has no layers*' }
        @{ Name = 'layer size mismatch'; Mutate = @{ Manifest = { param($o) $o['layers'][0]['size'] = 999 } }; Expected = '*size does not match its descriptor*' }
        @{ Name = 'attestation media type'; Mutate = @{ Attestation = { param($o) $o['mediaType'] = 'x' } }; Expected = '*attestation manifest is not an OCI image manifest*' }
        @{ Name = 'attestation subject'; Mutate = @{ Attestation = { param($o) $o['subject']['digest'] = 'sha256:' + ('2' * 64) } }; Expected = '*subject does not reference*' }
        @{ Name = 'attestation layer media type'; Mutate = @{ Attestation = { param($o) $o['layers'][0]['mediaType'] = 'application/json' } }; Expected = '*not an annotated in-toto statement*' }
        @{ Name = 'attestation layer annotation'; Mutate = @{ Attestation = { param($o) $o['layers'][0].Remove('annotations') } }; Expected = '*not an annotated in-toto statement*' }
        @{ Name = 'attestation layer size'; Mutate = @{ Attestation = { param($o) $o['layers'][0]['size'] = 3 } }; Expected = '*missing or has a mismatched size*' }
        @{ Name = 'statement type'; Mutate = @{ Sbom = { param($o) $o['_type'] = 'x' } }; Expected = '*is not an in-toto statement*' }
        @{ Name = 'statement predicate type'; Mutate = @{ Sbom = { param($o) $o['predicateType'] = 'https://spdx.dev/Other' } }; Expected = '*does not match its annotation*' }
        @{ Name = 'statement subject mismatch'; Mutate = @{ Sbom = { param($o) $o['subject'][0]['digest']['sha256'] = '3' * 64 } }; Expected = '*Attestation subject mismatch*' }
        @{ Name = 'statement subject not array'; Mutate = @{ Provenance = { param($o) $o['subject'] = 'none' } }; Expected = '*Attestation subject mismatch*' }
        @{ Name = 'empty SBOM'; Mutate = @{ Sbom = { param($o) $o['predicate']['packages'] = @() } }; Expected = '*Empty SBOM*' }
        @{ Name = 'SBOM without version'; Mutate = @{ Sbom = { param($o) $o['predicate'].Remove('spdxVersion') } }; Expected = '*Empty SBOM*' }
        @{ Name = 'provenance identity'; Mutate = @{ Provenance = { param($o) $o['predicate']['buildDefinition']['externalParameters']['request']['args']['build-arg:SOVERAIGN_REVISION'] = 'x' } }; Expected = '*Provenance build identity mismatch*' }
        @{ Name = 'provenance without args'; Mutate = @{ Provenance = { param($o) $o['predicate'] = 'text' } }; Expected = '*Provenance build identity mismatch*' }
        @{ Name = 'missing provenance'; Mutate = @{ Attestation = { param($o) $o['layers'] = @($o['layers'][0]) } }; Expected = '*SBOM or provenance missing*' }
    ) {
        $path = Join-Path $TestDrive "invalid/$([guid]::NewGuid().ToString('N')).oci.tar"
        $null = New-TestOciArchive -Path $path -Mutate $Mutate
        { Test-SoveraignPlatformArchive -Path $path -Architecture amd64 -Version '0.1.0' -Revision $script:Rev } | Should -Throw $Expected
    }

    It 'rejects missing blobs: <Role>' -ForEach @(
        @{ Role = 'amd64/manifest'; Expected = '*image manifest blob*missing*' }
        @{ Role = 'amd64/layer'; Expected = '*layer*missing from the OCI archive*' }
        @{ Role = 'amd64/attconfig'; Expected = '*attestation manifest config blob*missing*' }
        @{ Role = 'amd64/sbom'; Expected = '*missing or has a mismatched size*' }
    ) {
        $path = Join-Path $TestDrive "missing/$([guid]::NewGuid().ToString('N')).oci.tar"
        $null = New-TestOciArchive -Path $path -OmitBlobs @($Role)
        { Test-SoveraignPlatformArchive -Path $path -Architecture amd64 -Version '0.1.0' -Revision $script:Rev } | Should -Throw $Expected
    }

    It 'refuses metadata blobs above the in-memory metadata limit' {
        $path = Join-Path $TestDrive 'largeconfig/amd64.oci.tar'
        $null = New-TestOciArchive -Path $path -Mutate @{ Config = { param($o) $o['padding'] = 'p' * 1100000 } }
        { Test-SoveraignPlatformArchive -Path $path -Architecture amd64 -Version '0.1.0' -Revision $script:Rev } | Should -Throw '*exceeds the metadata size limit*'
    }

    It 'rejects platform coverage that differs from the expected architectures' {
        $fixture = New-TestOciArchive -Path (Join-Path $TestDrive 'coverage/amd64.oci.tar')
        { Test-SoveraignPlatformArchive -Path $fixture.Path -Architecture arm64 -Version '0.1.0' -Revision $script:Rev } | Should -Throw "*platforms 'amd64' do not match the required 'arm64'*"
    }

    It 'detects blobs that change or disappear between reads' {
        $path = Join-Path $TestDrive 'changing/amd64.oci.tar'
        $fixture = New-TestOciArchive -Path $path -SbomPadding 1100000
        $archive = Read-SoveraignOciArchive -Path $path
        $sbom = $fixture.Roles['amd64/sbom']

        $null = New-TestOciArchive -Path $path -SbomPadding 1100000 -CorruptBlobs @('amd64/sbom')
        { Export-SoveraignSbom -Archive $archive -SbomDigest $sbom -Destination (Join-Path $TestDrive 'changing/sbom.json') } | Should -Throw '*changed while it was being read*'

        $null = New-TestOciArchive -Path $path -SbomPadding 1100000 -OmitBlobs @('amd64/sbom')
        { Export-SoveraignSbom -Archive $archive -SbomDigest $sbom -Destination (Join-Path $TestDrive 'changing/sbom.json') } | Should -Throw '*disappeared*'
        { Export-SoveraignSbom -Archive $archive -SbomDigest ('sha256:' + ('9' * 64)) -Destination (Join-Path $TestDrive 'changing/sbom.json') } | Should -Throw '*missing from the archive*'
    }
}

Describe 'Build-once multi-architecture assembly' {
    BeforeAll {
        $script:AmdFixture = New-TestOciArchive -Path (Join-Path $TestDrive 'asm/amd64.oci.tar') -Architectures @('amd64') -SbomPadding 1100000
        $script:ArmFixture = New-TestOciArchive -Path (Join-Path $TestDrive 'asm/arm64.oci.tar') -Architectures @('arm64')
        $script:AmdInput = Test-SoveraignPlatformArchive -Path $script:AmdFixture.Path -Architecture amd64 -Version '0.1.0' -Revision $script:Rev
        $script:ArmInput = Test-SoveraignPlatformArchive -Path $script:ArmFixture.Path -Architecture arm64 -Version '0.1.0' -Revision $script:Rev
    }

    It 'preserves native manifest digests and produces a deterministic, verifiable index' {
        $first = New-SoveraignReleaseArchive -Inputs @($script:ArmInput, $script:AmdInput) -OutputPath (Join-Path $TestDrive 'asm/out1/soveraign.oci.tar') -Version '0.1.0' -Revision $script:Rev
        $second = New-SoveraignReleaseArchive -Inputs @($script:AmdInput, $script:ArmInput) -OutputPath (Join-Path $TestDrive 'asm/out2/soveraign.oci.tar') -Version '0.1.0' -Revision $script:Rev
        $first.IndexDigest | Should -Be $second.IndexDigest
        $first.Sha256 | Should -Be $second.Sha256
        (Get-Content -LiteralPath $first.ChecksumPath -Raw).Trim() | Should -Be "$($first.Sha256)  soveraign.oci.tar"

        $final = Test-SoveraignReleaseArchive -Path $first.Path -Version '0.1.0' -Revision $script:Rev -ExpectedIndexDigest $first.IndexDigest -ExpectedSha256 $first.Sha256
        $final.Platforms['linux/amd64'].ManifestDigest | Should -Be $script:AmdFixture.Roles['amd64/manifest']
        $final.Platforms['linux/arm64'].ManifestDigest | Should -Be $script:ArmFixture.Roles['arm64/manifest']
        $final.Platforms['linux/amd64'].AttestationDigest | Should -Be $script:AmdFixture.Roles['amd64/attestation']
        $final.Archive.Blobs.ContainsKey($script:AmdFixture.IndexDigest) | Should -BeFalse

        $sbom = Export-SoveraignSbom -Archive $final.Archive -SbomDigest $final.Platforms['linux/amd64'].SbomDigest -Destination (Join-Path $TestDrive 'asm/sbom.spdx.json')
        (Get-Content -LiteralPath (Join-Path $TestDrive 'asm/sbom.spdx.json') -Raw | ConvertFrom-Json).spdxVersion | Should -Be 'SPDX-2.3'
        $sbom.Name | Should -Be 'sbom.spdx.json'
    }

    It 'rejects wrong checksums, digests, and release annotations' {
        $built = New-SoveraignReleaseArchive -Inputs @($script:AmdInput, $script:ArmInput) -OutputPath (Join-Path $TestDrive 'asm/out3/soveraign.oci.tar') -Version '0.1.0' -Revision $script:Rev
        { Test-SoveraignReleaseArchive -Path $built.Path -Version '0.1.0' -Revision $script:Rev -ExpectedSha256 ('0' * 64) } | Should -Throw '*SHA-256*does not match*'
        { Test-SoveraignReleaseArchive -Path $built.Path -Version '0.1.0' -Revision $script:Rev -ExpectedIndexDigest ('sha256:' + ('0' * 64)) } | Should -Throw '*index digest*does not match*'
        $bad = New-TestOciArchive -Path (Join-Path $TestDrive 'asm/bad.oci.tar') -Architectures @('amd64', 'arm64') -Release -Mutate @{ Index = { param($o) $o['annotations']['org.opencontainers.image.revision'] = 'x' } }
        { Test-SoveraignReleaseArchive -Path $bad.Path -Version '0.1.0' -Revision $script:Rev } | Should -Throw '*release annotations*'
        $none = New-TestOciArchive -Path (Join-Path $TestDrive 'asm/none.oci.tar') -Architectures @('amd64', 'arm64')
        { Test-SoveraignReleaseArchive -Path $none.Path -Version '0.1.0' -Revision $script:Rev } | Should -Throw '*release annotations*'
    }

    It 'requires exactly one verified archive per architecture and every verified blob' {
        { New-SoveraignReleaseArchive -Inputs @($script:AmdInput) -OutputPath (Join-Path $TestDrive 'asm/x.oci.tar') -Version '0.1.0' -Revision $script:Rev } | Should -Throw '*exactly one verified archive per architecture*'
        $broken = Test-SoveraignPlatformArchive -Path $script:ArmFixture.Path -Architecture arm64 -Version '0.1.0' -Revision $script:Rev
        $null = $broken.Report.Reachable.Add('sha256:' + ('4' * 64))
        { New-SoveraignReleaseArchive -Inputs @($script:AmdInput, $broken) -OutputPath (Join-Path $TestDrive 'asm/y.oci.tar') -Version '0.1.0' -Revision $script:Rev } | Should -Throw '*was not found*during assembly*'
    }
}

Describe 'Workflow helpers' {
    It 'writes outputs and summaries only inside GitHub Actions' {
        Remove-Item Env:GITHUB_OUTPUT, Env:GITHUB_STEP_SUMMARY -ErrorAction SilentlyContinue
        InModuleScope SoveraignRelease { Write-SoveraignOutput -Name 'a' -Value 'b'; Write-SoveraignSummary -Lines @('x') }
        $env:GITHUB_OUTPUT = Join-Path $TestDrive 'output.txt'
        $env:GITHUB_STEP_SUMMARY = Join-Path $TestDrive 'summary.md'
        InModuleScope SoveraignRelease { Write-SoveraignOutput -Name 'a' -Value 'b'; Write-SoveraignSummary -Lines @('x') }
        Get-Content -LiteralPath $env:GITHUB_OUTPUT | Should -Be 'a=b'
        Get-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Raw | Should -Match 'x'
    }

    It 'reads JSON files, normalizes runtime targets, and resolves Git revisions' {
        InModuleScope SoveraignRelease -Parameters @{ Root = $TestDrive } {
            param($Root)
            { Read-SoveraignJsonFile -Path (Join-Path $Root 'absent.json') -Purpose 'Thing' } | Should -Throw "*Thing*is missing*"
            (ConvertTo-SoveraignRuntimeTargets -Value 'none').Count | Should -Be 0
            (ConvertTo-SoveraignRuntimeTargets -Value '').Count | Should -Be 0
            (ConvertTo-SoveraignRuntimeTargets -Value ' codex , claude,,') -join ',' | Should -Be 'claude,codex'
            Get-SoveraignGitRevision | Should -Match '^[0-9a-f]{40}$'
            $plain = Join-Path $Root 'not-a-repo'
            New-Item -ItemType Directory -Path $plain -Force | Out-Null
            { Get-SoveraignGitRevision -RepoRoot $plain } | Should -Throw '*Unable to determine the Git commit SHA*'
            Get-SoveraignMinVerVersion | Should -Match '^\d+\.\d+\.\d+'
            ConvertFrom-SoveraignUtf8 -Bytes $null | Should -Be ''
            Get-SoveraignReleaseAssetNames | Should -Be @('soveraign-release.json', 'soveraign.oci.tar.sha256', 'soveraign.amd64.spdx.json', 'soveraign.arm64.spdx.json')
        }
    }
}

Describe 'Tagged release lifecycle' {
    Context 'Tag validation' {
        BeforeEach {
            Mock Write-Host -ModuleName SoveraignRelease {}
            Mock Get-SoveraignMinVerVersion -ModuleName SoveraignRelease { '0.1.0' }
            Mock Get-SoveraignGitRevision -ModuleName SoveraignRelease { $script:Rev }
            $env:GITHUB_OUTPUT = Join-Path $TestDrive "tag-output-$([guid]::NewGuid().ToString('N')).txt"
        }

        It 'accepts a tag that matches MinVer and the tagged revision' {
            (Invoke-SoveraignValidateTag -Tag 'v0.1.0' -ExpectedRevision $script:Rev).Version | Should -Be '0.1.0'
            Get-Content -LiteralPath $env:GITHUB_OUTPUT | Should -Be @('version=0.1.0', 'is-prerelease=false')
        }

        It 'rejects MinVer and revision mismatches' {
            { Invoke-SoveraignValidateTag -Tag 'v0.1.1' -ExpectedRevision $script:Rev } | Should -Throw "*does not match the MinVer calculated version '0.1.0'*"
            { Invoke-SoveraignValidateTag -Tag 'v0.1.0' -ExpectedRevision $script:OtherRev } | Should -Throw '*does not match the tagged revision*'
        }
    }

    Context 'Native verification records' {
        BeforeEach {
            Mock Write-Host -ModuleName SoveraignRelease {}
            Mock Get-SoveraignGitRevision -ModuleName SoveraignRelease { $script:Rev }
            Remove-Item Env:RUNNER_ARCH -ErrorAction SilentlyContinue
        }
        AfterEach { Remove-Item Env:RUNNER_ARCH -ErrorAction SilentlyContinue }

        It 'records verified native content on matching runners' -ForEach @(
            @{ Runner = 'X64'; Arch = 'amd64' }
            @{ Runner = 'ARM64'; Arch = 'arm64' }
            @{ Runner = $null; Arch = 'amd64' }
        ) {
            if ($Runner) { $env:RUNNER_ARCH = $Runner }
            $fixture = New-TestOciArchive -Path (Join-Path $TestDrive "native/$Arch/soveraign.$Arch.oci.tar") -Architectures @($Arch)
            $record = Invoke-SoveraignRecordNative -Architecture $Arch -ArchivePath $fixture.Path -Version '0.1.0' -RecordPath (Join-Path $TestDrive "native/$Arch/soveraign.$Arch.json") -RuntimeSmokeTargets $script:SixRuntimes
            $record.manifestDigest | Should -Be $fixture.Roles["$Arch/manifest"]
            $record.nativeVerified | Should -BeTrue
            @($record.runtimeSmokeTargets).Count | Should -Be 6
        }

        It 'refuses emulated verification' -ForEach @(@{ Runner = 'ARM64' }, @{ Runner = 'S390X' }) {
            $env:RUNNER_ARCH = $Runner
            { Invoke-SoveraignRecordNative -Architecture amd64 -ArchivePath 'x' -Version '0.1.0' -RecordPath 'y' } | Should -Throw '*emulated verification is not accepted*'
        }
    }

    Context 'Assembly' {
        BeforeEach {
            Mock Write-Host -ModuleName SoveraignRelease {}
            $script:Inputs = Join-Path $TestDrive "inputs-$([guid]::NewGuid().ToString('N'))"
            New-TestNativeInputs -Root $script:Inputs
            $script:Out = Join-Path $TestDrive "out-$([guid]::NewGuid().ToString('N'))"
            $env:GITHUB_OUTPUT = Join-Path $script:Out 'output.txt'
            $env:GITHUB_STEP_SUMMARY = Join-Path $script:Out 'summary.md'
            New-Item -ItemType Directory -Path $script:Out -Force | Out-Null
        }

        It 'assembles verified evidence and a complete release record' {
            $record = Invoke-SoveraignAssemble -Tag 'v0.1.0' -InputsDir $script:Inputs -OutDir $script:Out -Revision $script:Rev -RunId '777' -RunAttempt '2'
            $record.exactTag | Should -Be '0.1.0'
            $record.floatingTags | Should -Be @('0.1', '0')
            $record.releaseRun.id | Should -Be '777'
            foreach ($name in 'soveraign.oci.tar', 'soveraign.oci.tar.sha256', 'soveraign-release.json', 'soveraign.amd64.spdx.json', 'soveraign.arm64.spdx.json') {
                Test-Path -LiteralPath (Join-Path $script:Out $name) | Should -BeTrue
            }
            Get-Content -LiteralPath $env:GITHUB_OUTPUT | Should -Contain "index-digest=$($record.indexDigest)"
            Get-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Raw | Should -Match '`0.1.0`, `0.1`, `0`'
            Assert-SoveraignReleaseRecord -Record (ConvertFrom-Json (Get-Content -LiteralPath (Join-Path $script:Out 'soveraign-release.json') -Raw) -AsHashtable) -Tag 'v0.1.0' -Commit $script:Rev
        }

        It 'requires run identity and a full revision' {
            { Invoke-SoveraignAssemble -Tag 'v0.1.0' -InputsDir $script:Inputs -OutDir $script:Out -Revision 'abc' -RunId '1' -RunAttempt '1' } | Should -Throw '*not a full commit SHA*'
            { Invoke-SoveraignAssemble -Tag 'v0.1.0' -InputsDir $script:Inputs -OutDir $script:Out -Revision $script:Rev -RunId '' -RunAttempt '1' } | Should -Throw '*run ID and attempt*'
        }

        It 'rejects inconsistent native evidence: <Name>' -ForEach @(
            @{ Name = 'missing record'; Change = { param($root) Remove-Item (Join-Path $root 'soveraign-native-arm64/soveraign.arm64.json') }; Expected = '*found 1*' }
            @{ Name = 'malformed record'; Change = { param($root) Set-TestRecordField (Join-Path $root 'soveraign-native-arm64/soveraign.arm64.json') { param($r) $r['architecture'] = 'amd64' } }; Expected = '*is malformed*' }
            @{ Name = 'duplicate architecture'; Change = { param($root) Remove-Item (Join-Path $root 'soveraign-native-arm64/soveraign.arm64.json'); New-Item -ItemType Directory (Join-Path $root 'dup') | Out-Null; Copy-Item (Join-Path $root 'soveraign-native-amd64/*') (Join-Path $root 'dup') }; Expected = '*Duplicate native verification record*' }
            @{ Name = 'unverified'; Change = { param($root) Set-TestRecordField (Join-Path $root 'soveraign-native-amd64/soveraign.amd64.json') { param($r) $r['nativeVerified'] = $false } }; Expected = '*is not verified*' }
            @{ Name = 'other revision'; Change = { param($root) Set-TestRecordField (Join-Path $root 'soveraign-native-amd64/soveraign.amd64.json') { param($r) $r['revision'] = $script:OtherRev } }; Expected = '*does not match release*' }
            @{ Name = 'partial runtime coverage'; Change = { param($root) Set-TestRecordField (Join-Path $root 'soveraign-native-amd64/soveraign.amd64.json') { param($r) $r['runtimeSmokeTargets'] = @('codex') } }; Expected = '*all six official runtimes*' }
            @{ Name = 'archive checksum'; Change = { param($root) Set-TestRecordField (Join-Path $root 'soveraign-native-amd64/soveraign.amd64.json') { param($r) $r['archive']['sha256'] = '0' * 64 } }; Expected = '*checksum or size*' }
            @{ Name = 'manifest digest'; Change = { param($root) Set-TestRecordField (Join-Path $root 'soveraign-native-amd64/soveraign.amd64.json') { param($r) $r['manifestDigest'] = 'sha256:' + ('0' * 64) } }; Expected = "*'manifestDigest'*does not match*" }
        ) {
            & $Change $script:Inputs
            { Invoke-SoveraignAssemble -Tag 'v0.1.0' -InputsDir $script:Inputs -OutDir $script:Out -Revision $script:Rev -RunId '1' -RunAttempt '1' } | Should -Throw $Expected
        }

        It 'refuses to release content that differs from the natively verified content' {
            Mock Test-SoveraignReleaseArchive -ModuleName SoveraignRelease {
                [pscustomobject]@{ Platforms = @{ 'linux/amd64' = [pscustomobject]@{ ManifestDigest = 'sha256:' + ('5' * 64); AttestationDigest = 'x' } } }
            }
            { Invoke-SoveraignAssemble -Tag 'v0.1.0' -InputsDir $script:Inputs -OutDir $script:Out -Revision $script:Rev -RunId '1' -RunAttempt '1' } | Should -Throw '*differs from the natively verified content*'
        }
    }

    Context 'Draft GitHub Release reconciliation' {
        BeforeAll {
            $script:Assets = Join-Path $TestDrive 'assets'
            New-Item -ItemType Directory -Path $script:Assets -Force | Out-Null
            foreach ($name in Get-SoveraignReleaseAssetNames) { "content of $name" | Set-Content -LiteralPath (Join-Path $script:Assets $name) }

            function Get-TestAssetState {
                @(Get-ChildItem -LiteralPath $script:Assets -File | ForEach-Object {
                        @{ id = $_.Name.GetHashCode(); name = $_.Name; size = $_.Length; digest = 'sha256:' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
                    })
            }
        }

        BeforeEach {
            Remove-Item Env:GITHUB_OUTPUT, Env:GITHUB_STEP_SUMMARY -ErrorAction SilentlyContinue
            Mock Write-Host -ModuleName SoveraignRelease {}
            $script:GhCalls = [System.Collections.Generic.List[string]]::new()
            $script:ApiCalls = [System.Collections.Generic.List[string]]::new()
            $script:ReleaseState = @()
            Mock Invoke-SoveraignGitHubApi -ModuleName SoveraignRelease {
                $boundMethod = Get-Variable -Name Method -ValueOnly -ErrorAction SilentlyContinue
                $method = if ($boundMethod) { $boundMethod } else { 'GET' }
                $fields = (@(Get-Variable -Name Field -ValueOnly -ErrorAction SilentlyContinue) | Where-Object { $_ }) -join ','
                $script:ApiCalls.Add("$method $Endpoint $fields")
                if ($method -eq 'GET') { return , @($script:ReleaseState) }
                if ($method -eq 'PATCH') { $script:ReleaseState[0]['prerelease'] = -not $script:ReleaseState[0]['prerelease'] }
                if ($method -eq 'DELETE') { $script:ReleaseState[0]['assets'] = @($script:ReleaseState[0]['assets'] | Where-Object { $_['name'] -ne 'stale.txt' }) }
            }
            Mock Invoke-SoveraignGh -ModuleName SoveraignRelease {
                $script:GhCalls.Add($Arguments -join ' ')
                if ($Arguments[1] -eq 'create') { $script:ReleaseState = @(@{ id = 1; tag_name = $Arguments[2]; draft = $true; prerelease = ($Arguments -contains '--prerelease'); assets = (Get-TestAssetState) }) }
                if ($Arguments[1] -eq 'upload') { $script:ReleaseState[0]['assets'] = @((Get-TestAssetState) + @($script:ReleaseState[0]['assets'] | Where-Object { $_['name'] -eq 'stale.txt' })) }
            }
        }

        It 'creates a new draft with verified evidence' -ForEach @(@{ Tag = 'v0.1.0'; Pre = $false }, @{ Tag = 'v0.2.0-rc.1'; Pre = $true }) {
            Invoke-SoveraignDraftRelease -Tag $Tag -AssetsDir $script:Assets -Repository 'codebeltnet/soveraign'
            $script:GhCalls[0] | Should -Match "^release create $([regex]::Escape($Tag)) .* --verify-tag --draft --generate-notes"
            ($script:GhCalls[0] -match '--prerelease') | Should -Be $Pre
        }

        It 'reconciles an existing draft from an earlier attempt' {
            $script:ReleaseState = @(@{ id = 7; tag_name = 'v0.1.0'; draft = $true; prerelease = $true; assets = @(@{ id = 99; name = 'stale.txt'; size = 1; digest = 'sha256:x' }) })
            Invoke-SoveraignDraftRelease -Tag 'v0.1.0' -AssetsDir $script:Assets -Repository 'codebeltnet/soveraign'
            $script:GhCalls[0] | Should -Match '^release upload v0.1.0 .* --clobber$'
            $script:ApiCalls | Should -Contain 'DELETE repos/codebeltnet/soveraign/releases/assets/99 '
            $script:ApiCalls | Should -Contain 'PATCH repos/codebeltnet/soveraign/releases/7 prerelease=false'
        }

        It 'refuses published releases, ambiguous releases, and incomplete evidence' {
            $script:ReleaseState = @(@{ id = 1; tag_name = 'v0.1.0'; draft = $false; prerelease = $false; assets = @() })
            { Invoke-SoveraignDraftRelease -Tag 'v0.1.0' -AssetsDir $script:Assets -Repository 'r' } | Should -Throw '*already published*'
            $script:ReleaseState = @(@{ tag_name = 'v0.1.0' }, @{ tag_name = 'v0.1.0' }, $null)
            { Invoke-SoveraignDraftRelease -Tag 'v0.1.0' -AssetsDir $script:Assets -Repository 'r' } | Should -Throw '*manual reconciliation*'
            $empty = Join-Path $TestDrive 'empty-assets'
            New-Item -ItemType Directory -Path $empty -Force | Out-Null
            { Invoke-SoveraignDraftRelease -Tag 'v0.1.0' -AssetsDir $empty -Repository 'r' } | Should -Throw '*must contain exactly*'
        }

        It 'fails when the attached draft does not match the evidence: <Name>' -ForEach @(
            @{ Name = 'missing draft'; Mutation = { $script:ReleaseState = @() }; Expected = '*exactly one draft*' }
            @{ Name = 'prerelease flag'; Mutation = { $script:ReleaseState[0]['prerelease'] = $true }; Expected = '*prerelease flag*' }
            @{ Name = 'asset names'; Mutation = { $script:ReleaseState[0]['assets'] = @($script:ReleaseState[0]['assets'] | Select-Object -Skip 1) }; Expected = '*do not match the verified evidence*' }
            @{ Name = 'asset digest'; Mutation = { $script:ReleaseState[0]['assets'][0]['digest'] = 'sha256:bad' }; Expected = '*does not match the verified evidence*' }
        ) {
            Mock Invoke-SoveraignGh -ModuleName SoveraignRelease {
                $script:ReleaseState = @(@{ id = 1; tag_name = 'v0.1.0'; draft = $true; prerelease = $false; assets = (Get-TestAssetState) })
                & $Mutation
            }
            { Invoke-SoveraignDraftRelease -Tag 'v0.1.0' -AssetsDir $script:Assets -Repository 'r' } | Should -Throw $Expected
        }
    }
}

Describe 'Approved publication lifecycle' {
    BeforeAll {
        Mock Write-Host -ModuleName SoveraignRelease {}
        $script:Inputs = Join-Path $TestDrive 'pub-inputs'
        New-TestNativeInputs -Root $script:Inputs
        $script:Artifact = Join-Path $TestDrive 'artifact'
        Remove-Item Env:GITHUB_STEP_SUMMARY -ErrorAction SilentlyContinue
        $env:GITHUB_OUTPUT = Join-Path $TestDrive 'pub-output.txt'
        $script:Record = Invoke-SoveraignAssemble -Tag 'v0.1.0' -InputsDir $script:Inputs -OutDir $script:Artifact -Revision $script:Rev -RunId '777' -RunAttempt '1'
        $script:RecordPath = Join-Path $script:Artifact 'soveraign-release.json'
        $script:RecordDigest = 'sha256:' + (Get-FileHash -LiteralPath $script:RecordPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $archive = Read-SoveraignOciArchive -Path (Join-Path $script:Artifact 'soveraign.oci.tar')
        $script:IndexDocument = ConvertFrom-Json ([System.Text.Encoding]::UTF8.GetString($archive.Blobs[$script:Record.indexDigest].Content)) -AsHashtable
        $script:EventPath = Join-Path $TestDrive 'event.json'

        function Reset-TestGitHub {
            $script:Api = @{
                'repos/codebeltnet/soveraign/releases/tags/v0.1.0'                                    = @{ id = 11; draft = $false; prerelease = $false; published_at = '2026-12-02T00:00:00Z'; assets = @(@{ name = 'soveraign-release.json'; digest = $script:RecordDigest; size = (Get-Item $script:RecordPath).Length }) }
                'repos/codebeltnet/soveraign/commits/v0.1.0'                                          = @{ sha = $script:Rev }
                "repos/codebeltnet/soveraign/compare/$($script:Rev)...main"                            = @{ status = 'identical' }
                'repos/codebeltnet/soveraign/actions/runs/777'                                         = @{ path = '.github/workflows/release.yml'; event = 'push'; head_sha = $script:Rev; head_branch = 'v0.1.0'; status = 'completed'; conclusion = 'success' }
                'repos/codebeltnet/soveraign/actions/runs/777/artifacts?name=soveraign-release'        = @{ artifacts = @(@{ id = 5; name = 'soveraign-release'; expired = $false }) }
            }
            '{"action":"published","release":{"id":11,"tag_name":"v0.1.0"}}' | Set-Content -LiteralPath $script:EventPath
        }

        function Invoke-TestResolve {
            param([string] $EventName = 'release', [string] $Ref = 'refs/tags/v0.1.0', [string] $Repository = 'codebeltnet/soveraign')
            $dir = Join-Path $TestDrive "resolved-$([guid]::NewGuid().ToString('N'))"
            $null = Invoke-SoveraignResolve -Tag 'v0.1.0' -ResolvedDir $dir -Repository $Repository -EventName $EventName -EventPath $script:EventPath -Ref $Ref
            $dir
        }

        function Initialize-TestRegistry {
            $script:Registry = @{}
            $script:SkopeoCalls = [System.Collections.Generic.List[string]]::new()
            foreach ($platform in $script:Record.platforms) {
                foreach ($digest in $platform.manifestDigest, $platform.attestationDigest) {
                    $script:Registry["$($script:Repo)@$digest"] = [pscustomobject]@{ Digest = $digest; Document = @{} }
                }
            }
        }

        function Get-TestPublishedEntry {
            [pscustomobject]@{ Digest = $script:Record.indexDigest; Document = $script:IndexDocument }
        }
    }

    BeforeEach {
        Mock Write-Host -ModuleName SoveraignRelease {}
        Reset-TestGitHub
        Mock Invoke-SoveraignGitHubApi -ModuleName SoveraignRelease {
            if ($script:Api.ContainsKey($Endpoint)) { return , $script:Api[$Endpoint] }
            if ($AllowNotFound) { return $null }
            throw "unexpected endpoint $Endpoint"
        }
        Mock Invoke-SoveraignGh -ModuleName SoveraignRelease {
            if ($Arguments[0] -eq 'release' -and $Arguments[1] -eq 'download') {
                $dir = $Arguments[$Arguments.IndexOf('--dir') + 1]
                Copy-Item -LiteralPath $script:RecordPath -Destination (Join-Path $dir 'soveraign-release.json')
            }
            ''
        }
    }

    Context 'Resolve' {
        It 'resolves a published release from release events and main-branch recovery' {
            $dir = Invoke-TestResolve
            $identity = ConvertFrom-Json (Get-Content -LiteralPath (Join-Path $dir 'identity.json') -Raw) -AsHashtable
            $identity['runId'] | Should -Be '777'
            $identity['sha'] | Should -Be $script:Rev
            $null = Invoke-TestResolve -EventName 'workflow_dispatch' -Ref 'refs/heads/main'
        }

        It 'refuses unsafe triggers and stale or unverified evidence: <Name>' -ForEach @(
            @{ Name = 'fork repository'; Run = @{ Repository = 'someone/soveraign' }; Change = {}; Expected = '*restricted to*' }
            @{ Name = 'dispatch outside main'; Run = @{ EventName = 'workflow_dispatch'; Ref = 'refs/heads/feature' }; Change = {}; Expected = "*dispatched from 'refs/heads/main'*" }
            @{ Name = 'unsupported trigger'; Run = @{ EventName = 'push' }; Change = {}; Expected = "*Unsupported deployment trigger 'push'*" }
            @{ Name = 'unexpected payload'; Run = @{}; Change = { '{"action":"created","release":{"id":11,"tag_name":"v0.1.0"}}' | Set-Content -LiteralPath $script:EventPath }; Expected = '*Unexpected release event payload*' }
            @{ Name = 'no published release'; Run = @{}; Change = { $script:Api.Remove('repos/codebeltnet/soveraign/releases/tags/v0.1.0') }; Expected = '*No published GitHub Release*' }
            @{ Name = 'draft release'; Run = @{}; Change = { $script:Api['repos/codebeltnet/soveraign/releases/tags/v0.1.0']['draft'] = $true }; Expected = '*is not published*' }
            @{ Name = 'prerelease mismatch'; Run = @{}; Change = { $script:Api['repos/codebeltnet/soveraign/releases/tags/v0.1.0']['prerelease'] = $true }; Expected = '*prerelease flag*' }
            @{ Name = 'release id changed'; Run = @{}; Change = { $script:Api['repos/codebeltnet/soveraign/releases/tags/v0.1.0']['id'] = 12 }; Expected = '*release ID changed*' }
            @{ Name = 'unresolvable commit'; Run = @{}; Change = { $script:Api['repos/codebeltnet/soveraign/commits/v0.1.0'] = @{ sha = 'x' } }; Expected = '*Unable to resolve the commit*' }
            @{ Name = 'not on main'; Run = @{}; Change = { $script:Api["repos/codebeltnet/soveraign/compare/$($script:Rev)...main"] = @{ status = 'diverged' } }; Expected = '*not in main branch history*' }
            @{ Name = 'missing evidence asset'; Run = @{}; Change = { $script:Api['repos/codebeltnet/soveraign/releases/tags/v0.1.0']['assets'] = @() }; Expected = '*missing the authoritative*' }
            @{ Name = 'tampered evidence'; Run = @{}; Change = { $script:Api['repos/codebeltnet/soveraign/releases/tags/v0.1.0']['assets'][0]['digest'] = 'sha256:' + ('0' * 64) }; Expected = '*does not match the published asset digest*' }
            @{ Name = 'stale release run'; Run = @{}; Change = { $script:Api['repos/codebeltnet/soveraign/actions/runs/777']['head_sha'] = $script:OtherRev }; Expected = '*refusing stale or unverified evidence*' }
            @{ Name = 'failed release run'; Run = @{}; Change = { $script:Api['repos/codebeltnet/soveraign/actions/runs/777']['conclusion'] = 'failure' }; Expected = '*refusing stale or unverified evidence*' }
            @{ Name = 'expired artifact'; Run = @{}; Change = { $script:Api['repos/codebeltnet/soveraign/actions/runs/777/artifacts?name=soveraign-release']['artifacts'][0]['expired'] = $true }; Expected = '*expired or unavailable*never rebuilds*' }
        ) {
            & $Change
            { Invoke-TestResolve @Run } | Should -Throw $Expected
        }

        It 'fails when the evidence asset cannot be downloaded' {
            Mock Invoke-SoveraignGh -ModuleName SoveraignRelease { '' }
            { Invoke-TestResolve } | Should -Throw '*could not be downloaded*'
        }

        It 'rejects release records that do not match the resolved identity' {
            $record = ConvertFrom-Json (Get-Content -LiteralPath $script:RecordPath -Raw) -AsHashtable
            { Assert-SoveraignReleaseRecord -Record $record -Tag 'v0.1.0' -Commit $script:OtherRev } | Should -Throw '*(sourceCommit)*'
            $record['platforms'][0]['manifestDigest'] = 'bad'
            { Assert-SoveraignReleaseRecord -Record $record -Tag 'v0.1.0' -Commit $script:Rev } | Should -Throw '*(platforms)*'
        }
    }

    Context 'Verify retained artifact' {
        BeforeEach { $script:Resolved = Invoke-TestResolve }

        It 'verifies the retained archive against the published evidence' {
            Invoke-SoveraignVerifyRelease -ResolvedDir $script:Resolved -ArtifactDir $script:Artifact | Should -Be $script:Record.indexDigest
        }

        It 'refuses substituted or corrupted artifacts' {
            $copy = Join-Path $TestDrive "artifact-copy-$([guid]::NewGuid().ToString('N'))"
            Copy-Item -LiteralPath $script:Artifact -Destination $copy -Recurse
            'tampered' | Set-Content -LiteralPath (Join-Path $copy 'soveraign.amd64.spdx.json')
            { Invoke-SoveraignVerifyRelease -ResolvedDir $script:Resolved -ArtifactDir $copy } | Should -Throw '*SBOM evidence for linux/amd64*'
            'bad  soveraign.oci.tar' | Set-Content -LiteralPath (Join-Path $copy 'soveraign.oci.tar.sha256')
            { Invoke-SoveraignVerifyRelease -ResolvedDir $script:Resolved -ArtifactDir $copy } | Should -Throw '*checksum file does not match*'
            '{}' | Set-Content -LiteralPath (Join-Path $copy 'soveraign-release.json')
            { Invoke-SoveraignVerifyRelease -ResolvedDir $script:Resolved -ArtifactDir $copy } | Should -Throw '*differs from the published release evidence*'
            '{}' | Set-Content -LiteralPath (Join-Path $script:Resolved 'soveraign-release.json')
            { Invoke-SoveraignVerifyRelease -ResolvedDir $script:Resolved -ArtifactDir $script:Artifact } | Should -Throw '*changed after resolution*'
        }

        It 'refuses archive content that differs from the release record' {
            Mock Test-SoveraignReleaseArchive -ModuleName SoveraignRelease {
                [pscustomobject]@{ IndexDigest = 'x'; Platforms = @{ 'linux/amd64' = [pscustomobject]@{ ManifestDigest = 'other'; ConfigDigest = ''; AttestationDigest = '' } } }
            }
            { Invoke-SoveraignVerifyRelease -ResolvedDir $script:Resolved -ArtifactDir $script:Artifact } | Should -Throw '*differs from the release record*'
        }
    }

    Context 'Promotion and published verification' {
        BeforeEach {
            $script:Resolved = Invoke-TestResolve
            $script:Out = Join-Path $TestDrive "pub-out-$([guid]::NewGuid().ToString('N'))"
            $script:DockerConfig = Join-Path $TestDrive 'docker-config.json'
            '{"auths":{"https://index.docker.io/v1/":{"auth":"dTpw"}}}' | Set-Content -LiteralPath $script:DockerConfig
            Initialize-TestRegistry
            Mock Get-SoveraignRegistryManifest -ModuleName SoveraignRelease {
                if ($script:Registry.ContainsKey($Reference)) { $script:Registry[$Reference] } else { $null }
            }
            Mock Invoke-Skopeo -ModuleName SoveraignRelease {
                $script:SkopeoCalls.Add($Arguments -join ' ')
                $destination = $Arguments[4] -replace '^docker://', ''
                if ($Arguments[3] -like 'oci-archive:*') {
                    $entry = Get-TestPublishedEntry
                    $script:Registry["$($script:Repo)@$($entry.Digest)"] = $entry
                }
                else {
                    $entry = $script:Registry[$Arguments[3] -replace '^docker://', '']
                }
                $script:Registry[$destination] = $entry
                , [byte[]]@()
            }
            $script:AttestationCalls = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-SoveraignGh -ModuleName SoveraignRelease { $script:AttestationCalls.Add($Arguments -join ' '); '' }
            $env:GITHUB_OUTPUT = Join-Path $TestDrive "publish-output-$([guid]::NewGuid().ToString('N')).txt"
        }

        It 'promotes exact before floating tags, verifies publication, and verifies attestations' {
            $published = Invoke-SoveraignPublish -ResolvedDir $script:Resolved -ArtifactDir $script:Artifact -OutDir $script:Out -DockerConfigPath $script:DockerConfig
            @($published | ForEach-Object tag) | Should -Be @('0.1.0', '0.1', '0')
            @($published | ForEach-Object action) | Should -Be @('Publish', 'Publish', 'Publish')
            $script:SkopeoCalls[0] | Should -Be "copy --all --preserve-digests oci-archive:$([IO.Path]::GetFullPath((Join-Path $script:Artifact 'soveraign.oci.tar'))):0.1.0 docker://$($script:Repo):0.1.0"
            $script:SkopeoCalls[1] | Should -Be "copy --all --preserve-digests docker://$($script:Repo)@$($script:Record.indexDigest) docker://$($script:Repo):0.1"
            Get-Content -LiteralPath $env:GITHUB_OUTPUT | Should -Contain "amd64-digest=$($script:Record.platforms[0].manifestDigest)"

            Invoke-SoveraignVerifyPublished -ResolvedDir $script:Resolved -OutDir $script:Out
            $script:AttestationCalls.Count | Should -Be 6
            $script:AttestationCalls[0] | Should -Be "attestation verify oci://$($script:Repo)@$($script:Record.indexDigest) --repo codebeltnet/soveraign --signer-workflow codebeltnet/soveraign/.github/workflows/deploy.yml --bundle-from-oci"
        }

        It 'recovers idempotently and never regresses floating tags that reference newer releases' {
            $script:Registry["$($script:Repo):0.1.0"] = Get-TestPublishedEntry
            $script:Registry["$($script:Repo):0.1"] = Get-TestPublishedEntry
            $script:Registry["$($script:Repo):0"] = [pscustomobject]@{ Digest = 'sha256:' + ('6' * 64); Document = @{ annotations = @{ 'org.opencontainers.image.version' = '0.2.0' } } }
            $published = Invoke-SoveraignPublish -ResolvedDir $script:Resolved -ArtifactDir $script:Artifact -OutDir $script:Out -DockerConfigPath $script:DockerConfig
            @($published | ForEach-Object action) | Should -Be @('Current', 'Current', 'Retain')
            $script:SkopeoCalls.Count | Should -Be 0
            Invoke-SoveraignVerifyPublished -ResolvedDir $script:Resolved -OutDir $script:Out

            $script:Registry["$($script:Repo):0"] = Get-TestPublishedEntry
            { Invoke-SoveraignVerifyPublished -ResolvedDir $script:Resolved -OutDir $script:Out } | Should -Throw '*no longer references a newer release*'
            $script:Registry.Remove("$($script:Repo):0")
            { Invoke-SoveraignVerifyPublished -ResolvedDir $script:Resolved -OutDir $script:Out } | Should -Throw '*no longer references a newer release*'
        }

        It 'fails closed on conflicts, unidentified floating content, and digest drift' {
            $script:Registry["$($script:Repo):0.1.0"] = [pscustomobject]@{ Digest = 'sha256:' + ('7' * 64); Document = @{} }
            { Invoke-SoveraignPublish -ResolvedDir $script:Resolved -ArtifactDir $script:Artifact -OutDir $script:Out -DockerConfigPath $script:DockerConfig } | Should -Throw '*immutable*'

            Initialize-TestRegistry
            $script:Registry["$($script:Repo):0.1"] = [pscustomobject]@{ Digest = 'sha256:' + ('8' * 64); Document = @{ annotations = 'none' } }
            { Invoke-SoveraignPublish -ResolvedDir $script:Resolved -ArtifactDir $script:Artifact -OutDir $script:Out -DockerConfigPath $script:DockerConfig } | Should -Throw '*unidentified content*'

            Initialize-TestRegistry
            Mock Invoke-Skopeo -ModuleName SoveraignRelease { , [byte[]]@() }
            { Publish-SoveraignImage -ArchivePath 'a' -Version '0.1.0' -IndexDigest $script:Record.indexDigest } | Should -Throw "*:0.1.0' does not reference the verified index*"

            $script:Registry["$($script:Repo):0.1.0"] = Get-TestPublishedEntry
            { Publish-SoveraignImage -ArchivePath 'a' -Version '0.1.0' -IndexDigest $script:Record.indexDigest } | Should -Throw "*:0.1' does not reference the verified index*"
        }

        It 'refuses promotion without credentials or with a mismatched archive' {
            { Invoke-SoveraignPublish -ResolvedDir $script:Resolved -ArtifactDir $script:Artifact -OutDir $script:Out -DockerConfigPath (Join-Path $TestDrive 'absent.json') } | Should -Throw '*credentials are not available*'
            Mock Get-SoveraignDockerConfigPath -ModuleName SoveraignRelease { Join-Path $TestDrive 'absent-default.json' }
            { Invoke-SoveraignPublish -ResolvedDir $script:Resolved -ArtifactDir $script:Artifact -OutDir $script:Out } | Should -Throw '*absent-default.json*'
            { Invoke-SoveraignPublish -ResolvedDir $script:Resolved -ArtifactDir $TestDrive -OutDir $script:Out -DockerConfigPath $script:DockerConfig } | Should -Throw '*does not match the verified release record*'
        }

        It 'rejects published content that differs from the release: <Name>' -ForEach @(
            @{ Name = 'exact tag'; Change = { $script:Registry.Remove("$($script:Repo):0.1.0") }; Expected = "*exact tag '0.1.0'*" }
            @{ Name = 'floating tag'; Change = { $script:Registry["$($script:Repo):0"] = [pscustomobject]@{ Digest = 'sha256:x'; Document = @{} } }; Expected = "*floating tag '0'*" }
            @{ Name = 'missing decision'; Change = { Set-TestRecordField (Join-Path $script:Out 'published.json') { param($r) $r['tags'] = @($r['tags'][0]) } }; Expected = "*'0.1' has no publication decision*" }
            @{ Name = 'index metadata'; Change = { $entry = Get-TestPublishedEntry; $doc = ConvertFrom-Json (ConvertTo-Json $entry.Document -Depth 20) -AsHashtable; $doc['annotations'] = 'x'; $script:Registry["$($script:Repo):0.1.0"] = [pscustomobject]@{ Digest = $entry.Digest; Document = $doc } }; Expected = '*index metadata*' }
            @{ Name = 'platform coverage'; Change = { $entry = Get-TestPublishedEntry; $doc = ConvertFrom-Json (ConvertTo-Json $entry.Document -Depth 20) -AsHashtable; $doc['manifests'] = @($doc['manifests'][1..3]); $script:Registry["$($script:Repo):0.1.0"] = [pscustomobject]@{ Digest = $entry.Digest; Document = $doc } }; Expected = '*does not contain the verified linux/amd64*' }
            @{ Name = 'extra manifests'; Change = { $entry = Get-TestPublishedEntry; $doc = ConvertFrom-Json (ConvertTo-Json $entry.Document -Depth 20) -AsHashtable; $doc['manifests'] = @($doc['manifests'] + @(@{ digest = 'sha256:z' })); $script:Registry["$($script:Repo):0.1.0"] = [pscustomobject]@{ Digest = $entry.Digest; Document = $doc } }; Expected = '*contains 5 manifests*' }
            @{ Name = 'rewritten child'; Change = { $script:Registry.Remove("$($script:Repo)@$($script:Record.platforms[1].attestationDigest)") }; Expected = '*missing or was rewritten*' }
            @{ Name = 'attestation verification'; Change = { Mock Invoke-SoveraignGh -ModuleName SoveraignRelease { throw 'gh attestation failed' } }; Expected = '*gh attestation failed*' }
        ) {
            $null = Invoke-SoveraignPublish -ResolvedDir $script:Resolved -ArtifactDir $script:Artifact -OutDir $script:Out -DockerConfigPath $script:DockerConfig
            & $Change
            { Invoke-SoveraignVerifyPublished -ResolvedDir $script:Resolved -OutDir $script:Out } | Should -Throw $Expected
        }
    }
}

Describe 'Workflow entry point' {
    It 'dispatches <Command> to the release module' -ForEach @(
        @{ Command = 'ValidateTag'; Function = 'Invoke-SoveraignValidateTag' }
        @{ Command = 'RecordNative'; Function = 'Invoke-SoveraignRecordNative' }
        @{ Command = 'Assemble'; Function = 'Invoke-SoveraignAssemble' }
        @{ Command = 'DraftRelease'; Function = 'Invoke-SoveraignDraftRelease' }
        @{ Command = 'Resolve'; Function = 'Invoke-SoveraignResolve' }
        @{ Command = 'Verify'; Function = 'Invoke-SoveraignVerifyRelease' }
        @{ Command = 'Publish'; Function = 'Invoke-SoveraignPublish' }
        @{ Command = 'VerifyPublished'; Function = 'Invoke-SoveraignVerifyPublished' }
    ) {
        Mock $Function {}
        & (Join-Path $script:RepoRoot 'scripts/Invoke-SoveraignRelease.ps1') -Command $Command -Tag 'v0.1.0' -Architecture amd64 -ArchivePath 'a' -Version '0.1.0' -RecordPath 'r'
        Should -Invoke $Function -Times 1 -Exactly
    }
}

Describe 'Native image build script' {
    BeforeAll {
        $script:BuildScript = Join-Path $script:RepoRoot 'scripts/Build-SoveraignImage.ps1'
    }

    BeforeEach {
        $global:SoveraignTestDocker = @{ Args = $null }
        $global:SoveraignTestDocker.Args = $null
        $global:SoveraignTestDocker.Arch = 'x86_64'
        $global:SoveraignTestDocker.Exit = 0
        Mock Write-Host {}
        Mock docker {
            if ($args[0] -eq 'info') { $global:LASTEXITCODE = if ($global:SoveraignTestDocker.Arch) { 0 } else { 1 }; return $global:SoveraignTestDocker.Arch }
            $global:SoveraignTestDocker.Args = @($args)
            $output = @($args) | Where-Object { $_ -like 'type=oci,dest=*' }
            if ($output) {
                $dest = ($output -replace '^type=oci,dest=', '').Split(',')[0]
                [System.IO.File]::WriteAllBytes($dest, [byte[]]@(1, 2, 3))
            }
            $global:LASTEXITCODE = $global:SoveraignTestDocker.Exit
        }
    }

    It 'exports one OCI archive with SBOM, provenance, and the Docker Hub exact tag' {
        $archive = Join-Path $TestDrive 'build/soveraign.amd64.oci.tar'
        $metadata = Join-Path $TestDrive 'build/meta.json'
        $result = & $script:BuildScript -Version '0.1.0' -ArchivePath $archive -MetadataFile $metadata -PassThru
        $result.ImageTag | Should -Be "$($script:Repo):0.1.0"
        $result.NativeBuild | Should -BeTrue
        $result.ArchiveBytes | Should -Be 3
        $global:SoveraignTestDocker.Args | Should -Contain '--sbom=true'
        $global:SoveraignTestDocker.Args | Should -Contain '--provenance=mode=max'
        $global:SoveraignTestDocker.Args | Should -Contain "type=oci,dest=$archive,name=$($script:Repo):0.1.0"
        (Get-Content -LiteralPath "$archive.sha256" -Raw) | Should -Match 'soveraign.amd64.oci.tar'
        Test-Path -LiteralPath $metadata | Should -BeTrue
    }

    It 'loads into Docker by default using MinVer and maps native architectures' -ForEach @(
        @{ Arch = 'amd64'; Platform = 'linux/amd64' }
        @{ Arch = 'aarch64'; Platform = 'linux/arm64' }
        @{ Arch = 'arm64'; Platform = 'linux/arm64' }
    ) {
        $global:SoveraignTestDocker.Arch = $Arch
        $result = & $script:BuildScript -PassThru
        $result.Platform | Should -Be $Platform
        $result.Version | Should -Match '^\d+\.\d+\.\d+'
        $global:SoveraignTestDocker.Args | Should -Contain '--load'
        $global:SoveraignTestDocker.Args | Should -Not -Contain '--sbom=true'
        $null = & $script:BuildScript -Version '0.1.0'
    }

    It 'refuses emulation, unknown hosts, Docker failures, and Git failures' {
        { & $script:BuildScript -Version '0.1.0' -Platform 'linux/arm64' } | Should -Throw '*Refusing non-native build*'
        $global:SoveraignTestDocker.Arch = 's390x'
        { & $script:BuildScript -Version '0.1.0' } | Should -Throw '*Unsupported Docker host architecture*'
        $global:SoveraignTestDocker.Arch = ''
        { & $script:BuildScript -Version '0.1.0' } | Should -Throw '*Unable to inspect Docker engine architecture*'
        $global:SoveraignTestDocker.Arch = 'x86_64'
        $global:SoveraignTestDocker.Exit = 1
        { & $script:BuildScript -Version '0.1.0' -Platform 'linux/arm64' -AllowEmulated } | Should -Throw '*docker buildx build failed*'
        Mock git { $global:LASTEXITCODE = 128; 'fatal' }
        { & $script:BuildScript -Version '0.1.0' } | Should -Throw '*Unable to determine Git commit SHA*'
    }


    AfterAll {
        Remove-Variable -Name SoveraignTestDocker -Scope Global -ErrorAction SilentlyContinue
    }
}
