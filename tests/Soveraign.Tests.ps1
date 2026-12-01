#requires -Version 7.0

BeforeAll {
    $script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
    $script:GetVersionScript = Join-Path $script:RepoRoot 'scripts/Get-SoveraignVersion.ps1'
    $script:TagPlanScript = Join-Path $script:RepoRoot 'scripts/Resolve-OciTagPlan.ps1'
    $script:DockerfilePath = Join-Path $script:RepoRoot 'docker/Dockerfile'
    $script:ComposePath = Join-Path $script:RepoRoot 'docker/compose.yaml'
    $script:EntrypointPath = Join-Path $script:RepoRoot 'docker/entrypoint.sh'
    $script:ToolManifestPath = Join-Path $script:RepoRoot '.config/dotnet-tools.json'
}

Describe 'MinVer standalone versioning' {
    It 'pins minver-cli in .config/dotnet-tools.json without any placeholder .csproj at repo root' {
        Test-Path -LiteralPath $script:ToolManifestPath | Should -BeTrue
        $manifest = Get-Content -LiteralPath $script:ToolManifestPath -Raw | ConvertFrom-Json
        $manifest.tools.'minver-cli'.version | Should -Match '^\d+\.\d+\.\d+'
        @(Get-ChildItem -LiteralPath $script:RepoRoot -Filter '*.csproj').Count | Should -Be 0
    }

    It 'calculates a valid SemVer 2.0 version from Git history' {
        $info = & $script:GetVersionScript -RepoRoot $script:RepoRoot -AsObject
        $info.Version | Should -Match '^\d+\.\d+\.\d+'
        $info.Major | Should -BeGreaterOrEqual 0
    }
}

Describe 'OCI image tag plan policy' {
    It 'emits only exact version tag by default for stable releases and never emits :latest' {
        $plan = & $script:TagPlanScript -Version '0.1.0' -Repository 'ghcr.io/codebeltnet/soveraign'
        $plan.IsPrerelease | Should -BeFalse
        $plan.ExactTags | Should -Be @('ghcr.io/codebeltnet/soveraign:0.1.0')
        $plan.ConvenienceTags | Should -BeNullOrEmpty
        $plan.Tags | Should -Not -Contain 'ghcr.io/codebeltnet/soveraign:latest'
    }

    It 'emits major convenience tag when explicitly enabled for stable releases' {
        $plan = & $script:TagPlanScript -Version '0.1.0' -Repository 'codebeltnet/soveraign' -IncludeMajorConvenienceTag
        $plan.ExactTags | Should -Be @('codebeltnet/soveraign:0.1.0')
        $plan.ConvenienceTags | Should -Be @('codebeltnet/soveraign:0')
        $plan.Tags | Should -Be @('codebeltnet/soveraign:0.1.0', 'codebeltnet/soveraign:0')
    }

    It 'never emits convenience or stable tags for prereleases even when -IncludeMajorConvenienceTag is passed' {
        $plan = & $script:TagPlanScript -Version '0.1.0-alpha.0.3' -Repository 'ghcr.io/codebeltnet/soveraign' -IncludeMajorConvenienceTag
        $plan.IsPrerelease | Should -BeTrue
        $plan.ExactTags | Should -Be @('ghcr.io/codebeltnet/soveraign:0.1.0-alpha.0.3')
        $plan.ConvenienceTags | Should -BeNullOrEmpty
        $plan.Tags | Should -Be @('ghcr.io/codebeltnet/soveraign:0.1.0-alpha.0.3')
    }

    It 'strips SemVer build metadata from OCI tags' {
        $plan = & $script:TagPlanScript -Version '1.2.3+build.42' -Repository 'ghcr.io/codebeltnet/soveraign'
        $plan.OciVersionTag | Should -Be '1.2.3'
    }

    It 'rejects invalid SemVer input' {
        { & $script:TagPlanScript -Version 'not-a-version' } | Should -Throw
    }
}

Describe 'Dockerfile architecture, security, and licensing invariants' {
    BeforeAll {
        $script:Dockerfile = Get-Content -LiteralPath $script:DockerfilePath -Raw
    }

    It 'uses official Ubuntu 26.04 LTS foundation and .NET 10 LTS + 11 STS Resolute SDKs' {
        $script:Dockerfile | Should -Match 'ARG UBUNTU_VERSION=26\.04'
        $script:Dockerfile | Should -Match 'FROM ubuntu:\$\{UBUNTU_VERSION\}'
        $script:Dockerfile | Should -Match 'ARG DOTNET_LTS_CHANNEL=10\.0'
        $script:Dockerfile | Should -Match 'ARG DOTNET_STS_CHANNEL=11\.0'
    }

    It 'runs as dedicated non-root user with tini entrypoint' {
        $script:Dockerfile | Should -Match 'USER \$\{AGENT_UID\}:\$\{AGENT_GID\}'
        $script:Dockerfile | Should -Match 'ENTRYPOINT \["/usr/bin/tini", "--", "/usr/local/bin/soveraign-entrypoint"\]'
    }

    It 'does not install proprietary redistribution-restricted runtimes into the image' {
        $script:Dockerfile | Should -Not -Match '@anthropic-ai/claude-code'
        $script:Dockerfile | Should -Not -Match 'antigravity\.google'
    }

    It 'does not install a Docker daemon inside the image' {
        $script:Dockerfile | Should -Match 'docker-ce-cli'
        $script:Dockerfile | Should -Not -Match '(?m)^\s+docker-ce\s*\\?$'
    }

    It 'uses Unix LF line endings in entrypoint script' {
        $bytes = [System.IO.File]::ReadAllBytes($script:EntrypointPath)
        ($bytes -contains 13) | Should -BeFalse
    }
}

Describe 'Docker Compose least-privilege and persistence defaults' {
    BeforeAll {
        $script:Compose = Get-Content -LiteralPath $script:ComposePath -Raw
    }

    It 'enforces non-privileged execution, no-new-privileges, and cap_drop ALL' {
        $script:Compose | Should -Match 'privileged:\s*false'
        $script:Compose | Should -Match 'no-new-privileges:true'
        $script:Compose | Should -Match 'cap_drop:\s*\r?\n\s*-\s*ALL'
    }

    It 'does not mount host rootful Docker socket or expose public ports by default' {
        $script:Compose | Should -Not -Match '/var/run/docker\.sock'
        $script:Compose | Should -Not -Match '(?m)^\s+ports:'
    }

    It 'defines persistent volumes, init, and explicit restart policy without :latest' {
        $script:Compose | Should -Match 'restart:\s*unless-stopped'
        $script:Compose | Should -Match 'init:\s*true'
        $script:Compose | Should -Match 'soveraign_home:/home/agent'
        $script:Compose | Should -Match 'soveraign_workspace:/workspace'
        $script:Compose | Should -Not -Match ':latest'
    }
}
