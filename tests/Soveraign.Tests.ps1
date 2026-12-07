#requires -Version 7.0

BeforeAll {
    $script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
    $script:GetVersionScript = Join-Path $script:RepoRoot 'scripts/Get-SoveraignVersion.ps1'
    $script:TagPlanScript = Join-Path $script:RepoRoot 'scripts/Resolve-OciTagPlan.ps1'
    $script:DockerfilePath = Join-Path $script:RepoRoot 'docker/Dockerfile'
    $script:ComposePath = Join-Path $script:RepoRoot 'docker/compose.yaml'
    $script:EntrypointPath = Join-Path $script:RepoRoot 'docker/entrypoint.sh'
    $script:RuntimeInstallerPath = Join-Path $script:RepoRoot 'docker/scripts/soveraign-install-runtime'
    $script:ToolManifestPath = Join-Path $script:RepoRoot '.config/dotnet-tools.json'
    $script:WorkflowsDir = Join-Path $script:RepoRoot '.github/workflows'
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
    It 'publishes v0.1.0 to Docker Hub as 0, 0.1, and 0.1.0 and never emits :latest' {
        $plan = & $script:TagPlanScript -Version '0.1.0'
        $plan.IsPrerelease | Should -BeFalse
        $plan.Repository | Should -Be 'docker.io/codebeltnet/soveraign'
        $plan.ExactTag | Should -Be 'docker.io/codebeltnet/soveraign:0.1.0'
        $plan.FloatingTags | Should -Be @('docker.io/codebeltnet/soveraign:0.1', 'docker.io/codebeltnet/soveraign:0')
        $plan.Tags | Should -Not -Contain 'docker.io/codebeltnet/soveraign:latest'
    }

    It 'publishes only the complete prerelease version for prereleases' {
        $plan = & $script:TagPlanScript -Version '0.1.0-alpha.0.3'
        $plan.IsPrerelease | Should -BeTrue
        $plan.Tags | Should -Be @('docker.io/codebeltnet/soveraign:0.1.0-alpha.0.3')
    }

    It 'rejects invalid SemVer input' {
        { & $script:TagPlanScript -Version 'not-a-version' } | Should -Throw
    }
}

Describe 'Release engineering and distribution policy invariants' {
    BeforeAll {
        $script:Workflow = @{}
        foreach ($name in 'pr', 'container', 'release', 'deploy') {
            $script:Workflow[$name] = Get-Content -LiteralPath (Join-Path $script:WorkflowsDir "$name.yml") -Raw
        }
    }

    It 'uses the four Codebelt lifecycle workflows and no separate promotion workflow' {
        @(Get-ChildItem -LiteralPath $script:WorkflowsDir -Filter '*.yml' | ForEach-Object Name | Sort-Object) | Should -Be @('container.yml', 'deploy.yml', 'pr.yml', 'release.yml')
    }

    It 'never references GHCR, latest, or hash-based product tags in the release lifecycle and consumer configuration' {
        $paths = @(
            Get-ChildItem -LiteralPath $script:WorkflowsDir -Filter '*.yml'
            Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'scripts') -File
            Get-Item -LiteralPath $script:ComposePath
            Get-Item -LiteralPath (Join-Path $script:RepoRoot 'examples/agent.env.example')
        )
        foreach ($file in $paths) {
            $content = Get-Content -LiteralPath $file.FullName -Raw
            $content | Should -Not -Match '(?i)ghcr\.io' -Because $file.Name
            $content | Should -Not -Match 'soveraign:latest' -Because $file.Name
            $content | Should -Not -Match 'build-\$\{?\{?\s*(RUN_ID|github\.run_id)' -Because $file.Name
        }
    }

    It 'keeps registry credentials out of pull request, container, and release workflows' {
        foreach ($name in 'pr', 'container', 'release') {
            $script:Workflow[$name] | Should -Not -Match 'DOCKERHUB_' -Because "$name.yml"
            $script:Workflow[$name] | Should -Not -Match 'packages:\s*write' -Because "$name.yml"
            $script:Workflow[$name] | Should -Not -Match 'docker login' -Because "$name.yml"
        }
    }

    It 'uploads large OCI archives only for tagged releases and only as short-lived transfer artifacts' {
        $script:Workflow['container'] | Should -Match "if: \$\{\{ github.event_name == 'push' && github.ref_type == 'tag' \}\}"
        $script:Workflow['container'] | Should -Match 'soveraign-native-metadata-'
        $script:Workflow['release'] | Should -Match 'codebeltnet/oci-artifact-verify@v1'
        $script:Workflow['release'] | Should -Not -Match 'retention-days: (?!1\b)\d+'
    }

    It 'attaches the split OCI archive durably to the draft release and verifies it before removing transient artifacts' {
        $release = $script:Workflow['release']
        $split = $release.IndexOf('-Command Split')
        $draft = $release.IndexOf('-Command DraftRelease')
        $cleanup = $release.IndexOf('--method DELETE "repos/$GH_REPO/actions/artifacts/')
        $split | Should -BeGreaterThan 0
        $draft | Should -BeGreaterThan $split
        $cleanup | Should -BeGreaterThan $draft
        $draftJob = $release.Substring($release.IndexOf('  draft-release:'))
        $draftJob | Should -Match 'actions: write'
        $draftJob | Should -Match 'contents: write'
        $draftJob | Should -Match 'continue-on-error: true'
    }

    It 'signs build provenance in the originating release workflow without registry credentials' {
        $release = $script:Workflow['release']
        @([regex]::Matches($release, 'actions/attest@')).Count | Should -Be 3
        @([regex]::Matches($release, 'push-to-registry: false')).Count | Should -Be 3
        $release | Should -Match 'id-token: write'
        $release | Should -Match 'attestations: write'
        $release | Should -Match 'subject-digest: \$\{\{ steps\.assemble\.outputs\.(index|amd64|arm64)-digest \}\}'
        $release.IndexOf('-Command VerifyProvenance') | Should -BeGreaterThan $release.LastIndexOf('actions/attest@')
        $release | Should -Not -Match 'predicate-type'
        $release | Should -Not -Match 'sbom-path'
    }

    It 'recovers only from durable release assets, never from Actions artifacts of the release run' {
        $deploy = $script:Workflow['deploy']
        $deploy | Should -Not -Match 'run-id: \$\{\{ needs\.'
        $deploy | Should -Not -Match 'name: soveraign-release\b'
        @([regex]::Matches($deploy, '-Command Restore')).Count | Should -Be 2
        $deploy | Should -Match 'attestations: read'
    }

    It 'publishes to Docker Hub only from the approved Production deployment with credentials kept alive through attestation' {
        $deploy = $script:Workflow['deploy']
        $deploy | Should -Match 'types: \[published\]'
        $deploy | Should -Match 'environment: Production'
        $deploy | Should -Match 'secrets\.DOCKERHUB_USERNAME'
        $deploy | Should -Match 'secrets\.DOCKERHUB_TOKEN'
        $deploy | Should -Match 'subject-name: \$\{\{ env\.IMAGE_REPOSITORY \}\}'
        $deploy | Should -Match 'IMAGE_REPOSITORY: docker\.io/codebeltnet/soveraign'
        # Deployment records publication evidence only; it never re-signs build provenance.
        @([regex]::Matches($deploy, 'actions/attest@')).Count | Should -Be 1
        @([regex]::Matches($deploy, 'push-to-registry: true')).Count | Should -Be 1
        $deploy | Should -Match 'predicate-type: https://in-toto\.io/attestation/release/v0\.1'
        $login = $deploy.IndexOf('docker login docker.io')
        $verify = $deploy.IndexOf('-Command VerifyPublished')
        $logout = $deploy.IndexOf('docker logout docker.io')
        $login | Should -BeGreaterThan 0
        $deploy.LastIndexOf('actions/attest@') | Should -BeGreaterThan $login
        $verify | Should -BeGreaterThan $deploy.LastIndexOf('actions/attest@')
        $logout | Should -BeGreaterThan $verify
        $deploy.Substring($logout - 200, 200) | Should -Match 'if: \$\{\{ always\(\) \}\}'
    }

    It 'pins the reference Compose deployment and example to an exact Docker Hub release' {
        Get-Content -LiteralPath $script:ComposePath -Raw | Should -Match 'image: \$\{SOVERAIGN_IMAGE:-docker\.io/codebeltnet/soveraign:0\.1\.1\}'
        Get-Content -LiteralPath (Join-Path $script:RepoRoot 'examples/agent.env.example') -Raw | Should -Match '(?m)^SOVERAIGN_IMAGE=docker\.io/codebeltnet/soveraign:0\.1\.1$'
    }
}

Describe 'Dockerfile architecture, autonomy, and runtime separation invariants' {
    BeforeAll {
        $script:Dockerfile = Get-Content -LiteralPath $script:DockerfilePath -Raw
    }

    It 'uses official Ubuntu 26.04 LTS foundation and .NET 10 LTS + 11 STS Resolute SDKs' {
        $script:Dockerfile | Should -Match 'ARG UBUNTU_VERSION=26\.04'
        $script:Dockerfile | Should -Match 'FROM ubuntu:\$\{UBUNTU_VERSION\}'
        $script:Dockerfile | Should -Match 'ARG DOTNET_LTS_CHANNEL=10\.0'
        $script:Dockerfile | Should -Match 'ARG DOTNET_STS_CHANNEL=11\.0'
    }

    It 'runs as dedicated non-root agent user with passwordless in-container sudo and tini entrypoint' {
        $script:Dockerfile | Should -Match '(?m)^\s+sudo\s*\\$'
        $script:Dockerfile | Should -Match 'NOPASSWD:ALL'
        $script:Dockerfile | Should -Match 'visudo -cf'
        $script:Dockerfile | Should -Match 'USER \$\{AGENT_UID\}:\$\{AGENT_GID\}'
        $script:Dockerfile | Should -Match 'ENTRYPOINT \["/usr/bin/tini", "--", "/usr/local/bin/soveraign-entrypoint"\]'
    }

    It 'keeps all AI agent runtimes out of the distributable base image' {
        $script:Dockerfile | Should -Not -Match '@openai/codex'
        $script:Dockerfile | Should -Not -Match 'opencode-ai'
        $script:Dockerfile | Should -Not -Match '@opencode/cli'
        $script:Dockerfile | Should -Not -Match '@github/copilot'
        $script:Dockerfile | Should -Not -Match 'freebuff'
        $script:Dockerfile | Should -Not -Match '@anthropic-ai/claude-code'
        $script:Dockerfile | Should -Not -Match 'claude\.ai/install\.sh'
        $script:Dockerfile | Should -Not -Match 'antigravity\.google'
        $script:Dockerfile | Should -Not -Match 'gh\.io/copilot-install'
    }

    It 'does not install a Docker daemon inside the image' {
        $script:Dockerfile | Should -Match 'docker-ce-cli'
        $script:Dockerfile | Should -Not -Match '(?m)^\s+docker-ce\s*\\?$'
    }

    It 'uses Unix LF line endings in entrypoint, runtime installer, skills sync, and Kubernetes render scripts' {
        foreach ($relPath in @(
                'docker/entrypoint.sh',
                'docker/scripts/soveraign-install-runtime',
                'docker/scripts/soveraign-sync-skills',
                'kubernetes/render-manifests.sh'
            )) {
            $bytes = [System.IO.File]::ReadAllBytes((Join-Path $script:RepoRoot $relPath))
            ($bytes -contains 13) | Should -BeFalse -Because $relPath
        }
    }

    It 'includes openssh-server, iproute2, and pinned skills CLI while excluding build-time SSH host keys, VPN tools, and bubblewrap' {
        $script:Dockerfile | Should -Match '(?m)^\s+openssh-server\s*\\$'
        $script:Dockerfile | Should -Match '(?m)^\s+iproute2\s*\\$'
        $script:Dockerfile | Should -Match 'ARG SKILLS_CLI_VERSION='
        $script:Dockerfile | Should -Match 'rm -f /etc/ssh/ssh_host_\*'
        $script:Dockerfile | Should -Not -Match '(?m)^\s+bubblewrap\s*\\?$'
        $script:Dockerfile | Should -Not -Match '(?i)tailscale'
        $script:Dockerfile | Should -Not -Match '(?i)wireguard'
    }
}

Describe 'Codebelt Agentic skills provisioning contract' {
    BeforeAll {
        $script:SkillsSyncPath = Join-Path $script:RepoRoot 'docker/scripts/soveraign-sync-skills'
        $script:SkillsSync = Get-Content -LiteralPath $script:SkillsSyncPath -Raw
    }

    It 'tracks the authoritative upstream repository, excludes deprecated skills, and preserves opt-out and locking' {
        $script:SkillsSync | Should -Match 'https://github\.com/codebeltnet/agentic'
        $script:SkillsSync | Should -Match 'skill-creator-agnostic'
        $script:SkillsSync | Should -Match 'SOVERAIGN_CODEBELT_SKILLS_ENABLED'
        $script:SkillsSync | Should -Match 'SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS'
        $script:SkillsSync | Should -Match '\bflock\b'
        $script:SkillsSync | Should -Match 'has_active_runtime_process'
        $script:SkillsSync | Should -Match 'skills add'
        $script:SkillsSync | Should -Match 'read_adoptable_lockfile_skills'
        $script:SkillsSync | Should -Match 'symlink_targets_canonical_skill'
        $script:SkillsSync | Should -Not -Match '(?i)aicia'
    }
}

Describe 'Declarative Git identity and git-visual-commits contract' {
    BeforeAll {
        $script:Entrypoint = Get-Content -LiteralPath $script:EntrypointPath -Raw
    }

    It 'reconciles global Git user.name, user.email, and alias.bot directly in ~/.gitconfig with conflict detection' {
        $script:Entrypoint | Should -Match 'reconcile_git_identity'
        $script:Entrypoint | Should -Match 'alias\.bot'
        $script:Entrypoint | Should -Match 'GIT_AUTHOR_NAME'
        $script:Entrypoint | Should -Match 'GIT_COMMITTER_EMAIL'
        $script:Entrypoint | Should -Match 'Conflicting global Git identity'
        $script:Entrypoint | Should -Match 'Incomplete declarative Git identity'
        $script:Entrypoint | Should -Not -Match '(?i)aicia'
    }
}

Describe 'Declarative Kubernetes manifests and render script contract' {
    BeforeAll {
        $script:K8sDir = Join-Path $script:RepoRoot 'kubernetes'
        $script:RenderPs1 = Join-Path $script:K8sDir 'render-manifests.ps1'
        $script:SoveraignYml = Get-Content -LiteralPath (Join-Path $script:K8sDir 'soveraign.yml') -Raw
        $script:LocalStorageYml = Get-Content -LiteralPath (Join-Path $script:K8sDir 'local-storage.yml') -Raw
        $script:ConfigMapYml = Get-Content -LiteralPath (Join-Path $script:K8sDir 'configmap.yml') -Raw
        $script:SshServiceYml = Get-Content -LiteralPath (Join-Path $script:K8sDir 'ssh-service.yml') -Raw
        $script:TailscaleServiceYml = Get-Content -LiteralPath (Join-Path $script:K8sDir 'ssh-service-tailscale.yml') -Raw
        $script:ComposeSshYml = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'examples/compose.ssh.yml') -Raw
    }

    It 'uses .yml for newly authored Kubernetes and Compose override YAML files' {
        foreach ($name in 'configmap.yml', 'local-storage.yml', 'soveraign.yml', 'ssh-service.yml', 'ssh-service-tailscale.yml', 'README.md', 'render-manifests.ps1', 'render-manifests.sh') {
            Test-Path -LiteralPath (Join-Path $script:K8sDir $name) -PathType Leaf | Should -BeTrue -Because $name
        }
        @(Get-ChildItem -LiteralPath $script:K8sDir -Filter '*.yaml').Count | Should -Be 0
    }

    It 'enforces single-instance Recreate strategy, ndots 1 DNS, disabled SA token, Retain storage, private SSH Services, and loopback Compose SSH default' {
        $script:SoveraignYml | Should -Match 'replicas:\s*1'
        $script:SoveraignYml | Should -Match 'type:\s*Recreate'
        $script:SoveraignYml | Should -Match 'automountServiceAccountToken:\s*false'
        $script:SoveraignYml | Should -Match 'name:\s*ndots'
        $script:SoveraignYml | Should -Match 'value:\s*"1"'
        $script:SoveraignYml | Should -Match 'privileged:\s*false'
        $script:SoveraignYml | Should -Not -Match '/var/run/docker\.sock'
        $script:LocalStorageYml | Should -Match 'persistentVolumeReclaimPolicy:\s*Retain'
        $script:SshServiceYml | Should -Match 'kind:\s*Service'
        $script:TailscaleServiceYml | Should -Match 'loadBalancerClass:\s*tailscale'
        $script:TailscaleServiceYml | Should -Not -Match 'tailscale\.com/funnel'
        $script:ComposeSshYml | Should -Match '\$\{SOVERAIGN_SSH_BIND_ADDRESS:-127\.0\.0\.1\}:\$\{SOVERAIGN_SSH_HOST_PORT:-\$\{SOVERAIGN_SSH_PORT:-2222\}\}:\$\{SOVERAIGN_SSH_PORT:-2222\}'
        $script:ComposeSshYml | Should -Match 'SYS_CHROOT'
        $script:ComposeSshYml | Should -Match 'AUDIT_WRITE'
    }

    It 'renders valid SSH-disabled manifests by default without extra capabilities or unresolved placeholders' {
        $outDir = Join-Path $TestDrive 'k8s-default'
        & $script:RenderPs1 -OutputDir $outDir -Namespace 'soveraign-test' -InstanceName 'colleague-01' -TargetArch 'arm64' -ImageVersion '0.1.1'
        Test-Path -LiteralPath (Join-Path $outDir 'configmap.yml') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $outDir 'soveraign.yml') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $outDir 'local-storage.yml') | Should -BeFalse

        $cm = Get-Content -LiteralPath (Join-Path $outDir 'configmap.yml') -Raw
        $dep = Get-Content -LiteralPath (Join-Path $outDir 'soveraign.yml') -Raw
        $cm | Should -Not -Match '\{\{[A-Z0-9_]+\}\}'
        $dep | Should -Not -Match '\{\{[A-Z0-9_]+\}\}'
        $cm | Should -Match 'SOVERAIGN_SSH_ENABLED:\s*"false"'
        $cm | Should -Match 'SOVERAIGN_CODEBELT_SKILLS_ENABLED:\s*"true"'
        $dep | Should -Match 'image:\s*docker\.io/codebeltnet/soveraign:0\.1\.1'
        $dep | Should -Not -Match '(?m)^\s*-\s*SYS_CHROOT\b'
        $dep | Should -Not -Match '(?m)^\s*-\s*AUDIT_WRITE\b'
    }

    It 'renders SSH-enabled manifests with SYS_CHROOT, AUDIT_WRITE, local storage, and safely quoted values' {
        $outDir = Join-Path $TestDrive 'k8s-ssh'
        $pubKeyFile = Join-Path $TestDrive 'operator.pub'
        'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl operator@workstation' | Set-Content -LiteralPath $pubKeyFile -Encoding utf8NoBOM

        & $script:RenderPs1 `
            -OutputDir $outDir `
            -Namespace 'soveraign-test' `
            -InstanceName 'colleague-ssh' `
            -TargetArch 'amd64' `
            -NodeName 'node-01' `
            -ImageVersion '0.1.1' `
            -AgentDisplayName 'Digital: Colleague "Test" & Co' `
            -GitUserName 'Digital Colleague (Bot)' `
            -GitUserEmail 'colleague@example.invalid' `
            -EnableSsh `
            -SshAuthorizedKeysFile $pubKeyFile `
            -IncludeLocalStorage `
            -HostDataRoot '/srv/soveraign/colleague-ssh'

        $cm = Get-Content -LiteralPath (Join-Path $outDir 'configmap.yml') -Raw
        $ls = Get-Content -LiteralPath (Join-Path $outDir 'local-storage.yml') -Raw
        $dep = Get-Content -LiteralPath (Join-Path $outDir 'soveraign.yml') -Raw

        foreach ($doc in @($cm, $ls, $dep)) {
            $doc | Should -Not -Match '\{\{[A-Z0-9_]+\}\}'
        }
        $cm | Should -Match 'SOVERAIGN_SSH_ENABLED:\s*"true"'
        $cm | Should -Match 'SOVERAIGN_AGENT_DISPLAY_NAME:\s*"Digital: Colleague \\"Test\\" & Co"'
        $cm | Should -Match 'ssh-ed25519 AAAA'
        $dep | Should -Match 'SYS_CHROOT'
        $dep | Should -Match 'AUDIT_WRITE'
        $dep | Should -Match 'kubernetes\.io/hostname:\s*"node-01"'
        $ls | Should -Match 'path:\s*"/srv/soveraign/colleague-ssh/home"'
        $ls | Should -Match 'path:\s*"/srv/soveraign/colleague-ssh/workspace"'
    }

    It 'renders optional generic and Tailscale Kubernetes SSH Services with explicit network-accessible binding' {
        $pubKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl operator@workstation'

        $genericOut = Join-Path $TestDrive 'k8s-svc-generic'
        & $script:RenderPs1 `
            -OutputDir $genericOut `
            -Namespace 'soveraign-test' `
            -InstanceName 'colleague-lb' `
            -TargetArch 'amd64' `
            -ImageVersion '0.1.1' `
            -EnableSsh `
            -SshPort 2222 `
            -SshListenAddress '0.0.0.0' `
            -SshAuthorizedKeys $pubKey `
            -IncludeSshService `
            -SshServiceType 'LoadBalancer' `
            -SshServicePort 22022 `
            -SshLoadBalancerClass 'metallb.universe.tf/private'

        Test-Path -LiteralPath (Join-Path $genericOut 'ssh-service.yml') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $genericOut 'ssh-service-tailscale.yml') | Should -BeFalse
        $svc = Get-Content -LiteralPath (Join-Path $genericOut 'ssh-service.yml') -Raw
        $dep = Get-Content -LiteralPath (Join-Path $genericOut 'soveraign.yml') -Raw
        $cm = Get-Content -LiteralPath (Join-Path $genericOut 'configmap.yml') -Raw
        $svc | Should -Not -Match '\{\{[A-Z0-9_]+\}\}'
        $svc | Should -Match 'type:\s*LoadBalancer'
        $svc | Should -Match 'loadBalancerClass:\s*"metallb\.universe\.tf/private"'
        $svc | Should -Match 'port:\s*22022'
        $svc | Should -Match 'targetPort:\s*2222'
        $dep | Should -Match 'containerPort:\s*2222'
        $cm | Should -Match 'SOVERAIGN_SSH_LISTEN_ADDRESS:\s*"0\.0\.0\.0"'

        $tsOut = Join-Path $TestDrive 'k8s-svc-tailscale'
        & $script:RenderPs1 `
            -OutputDir $tsOut `
            -Namespace 'soveraign-test' `
            -InstanceName 'colleague-ts' `
            -TargetArch 'arm64' `
            -ImageVersion '0.1.1' `
            -EnableSsh `
            -SshListenAddress '0.0.0.0' `
            -SshAuthorizedKeys $pubKey `
            -IncludeTailscaleSshService `
            -TailscaleHostname 'colleague-dev' `
            -TailscaleTags 'tag:soveraign-ssh'

        Test-Path -LiteralPath (Join-Path $tsOut 'ssh-service-tailscale.yml') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $tsOut 'ssh-service.yml') | Should -BeFalse
        $tsSvc = Get-Content -LiteralPath (Join-Path $tsOut 'ssh-service-tailscale.yml') -Raw
        $tsSvc | Should -Not -Match '\{\{[A-Z0-9_]+\}\}'
        $tsSvc | Should -Match 'loadBalancerClass:\s*tailscale'
        $tsSvc | Should -Match 'tailscale\.com/hostname:\s*"colleague-dev"'
        $tsSvc | Should -Match 'tailscale\.com/tags:\s*"tag:soveraign-ssh"'
    }

    It 'rejects invalid parameters, partial Git identity, unsafe Service binding, floating tags, private SSH keys, path traversal, and unresolved placeholders' {
        $badOut = Join-Path $TestDrive 'k8s-bad'
        { & $script:RenderPs1 -OutputDir $badOut -Namespace 'UPPER_BAD' } | Should -Throw '*DNS-1123*'
        { & $script:RenderPs1 -OutputDir $badOut -ImageVersion 'latest' } | Should -Throw '*exact semantic version*'
        { & $script:RenderPs1 -OutputDir $badOut -GitUserName 'Only Name' } | Should -Throw '*Both GitUserName and GitUserEmail*'
        { & $script:RenderPs1 -OutputDir $badOut -GitUserEmail 'only@example.invalid' } | Should -Throw '*Both GitUserName and GitUserEmail*'
        { & $script:RenderPs1 -OutputDir $badOut -IncludeSshService -SshListenAddress '0.0.0.0' } | Should -Throw '*requires -EnableSsh*'
        { & $script:RenderPs1 -OutputDir $badOut -EnableSsh -IncludeSshService } | Should -Throw '*cannot reach loopback*'
        { & $script:RenderPs1 -OutputDir $badOut -EnableSsh -IncludeTailscaleSshService -SshListenAddress '127.0.0.1' } | Should -Throw '*cannot reach loopback*'
        { & $script:RenderPs1 -OutputDir $badOut -EnableSsh -IncludeSshService -IncludeTailscaleSshService -SshListenAddress '0.0.0.0' } | Should -Throw '*mutually exclusive*'
        { & $script:RenderPs1 -OutputDir $badOut -EnableSsh -IncludeSshService -SshListenAddress '0.0.0.0' -SshServiceType 'ClusterIP' -SshLoadBalancerClass 'lb' } | Should -Throw '*SshLoadBalancerClass*'
        { & $script:RenderPs1 -OutputDir $badOut -EnableSsh -IncludeTailscaleSshService -SshListenAddress '0.0.0.0' -TailscaleTags 'not-a-tag' } | Should -Throw '*Invalid TailscaleTags*'
        { & $script:RenderPs1 -OutputDir $badOut -SshAuthorizedKeys '-----BEGIN OPENSSH PRIVATE KEY-----' } | Should -Throw '*private SSH key*'
        { & $script:RenderPs1 -OutputDir $badOut -SshAuthorizedKeys 'not-a-valid-key' } | Should -Throw '*Invalid SSH public key*'
        { & $script:RenderPs1 -OutputDir $badOut -IncludeLocalStorage -HostDataRoot '/srv/soveraign/a' } | Should -Throw '*requires -NodeName*'
        { & $script:RenderPs1 -OutputDir $badOut -IncludeLocalStorage -NodeName 'n1' -HostDataRoot '/srv/../etc' } | Should -Throw '*Invalid HostDataRoot*'
        foreach ($root in '/', '//', '///', '/.', '/./', '/srv/./x') {
            { & $script:RenderPs1 -OutputDir $badOut -IncludeLocalStorage -NodeName 'n1' -HostDataRoot $root } | Should -Throw '*Invalid HostDataRoot*' -Because $root
        }
        foreach ($address in '999.999.999.999', '256.1.1.1', '01.2.3.4', '127.1', '1.2.3', 'abc', '1::2::3', '12345::', ':1', '1:2:3:4:5:6:7:8:9', '::ffff:01.2.3.4') {
            { & $script:RenderPs1 -OutputDir $badOut -SshListenAddress $address } | Should -Throw '*Invalid SshListenAddress*' -Because $address
        }
        foreach ($address in '127.5.5.5', '0:0:0:0:0:0:0:1', '0000::0001', '::ffff:127.0.0.1', '::ffff:7f00:1') {
            { & $script:RenderPs1 -OutputDir $badOut -EnableSsh -IncludeSshService -SshListenAddress $address } | Should -Throw '*cannot reach loopback*' -Because $address
        }
        foreach ($quantity in '1e', 'e3', '-1', '1x', '1KiB', '1.5.5') {
            { & $script:RenderPs1 -OutputDir $badOut -CpuLimit $quantity } | Should -Throw '*Invalid CpuLimit*' -Because $quantity
        }
        foreach ($version in '0.1.1-01', '0.1.1-alpha.', '0.1.1-.a', '0.1.1-', '0.1.1-a..b') {
            { & $script:RenderPs1 -OutputDir $badOut -ImageVersion $version } | Should -Throw '*exact semantic version*' -Because $version
        }
        foreach ($class in '.a', 'a.', 'a..b', 'A.b', 'a.-b', "$('a' * 64).b") {
            { & $script:RenderPs1 -OutputDir $badOut -IncludeLocalStorage -NodeName 'n1' -HostDataRoot '/srv/a' -StorageClassName $class } | Should -Throw '*DNS-1123 subdomain*' -Because $class
        }
        { & $script:RenderPs1 -OutputDir $badOut -NodeName 'a..b' } | Should -Throw '*DNS-1123 subdomain*'
        { & $script:RenderPs1 -OutputDir $script:K8sDir } | Should -Throw '*separate from SourceDir*'

        $tamperedSrc = Join-Path $TestDrive 'k8s-tampered-src'
        Copy-Item -LiteralPath $script:K8sDir -Destination $tamperedSrc -Recurse
        Add-Content -LiteralPath (Join-Path $tamperedSrc 'configmap.yml') -Value '  EXTRA: {{UNKNOWN_TOKEN}}'
        { & $script:RenderPs1 -SourceDir $tamperedSrc -OutputDir (Join-Path $TestDrive 'k8s-tampered-out') } | Should -Throw '*Unresolved placeholder*UNKNOWN_TOKEN*'
    }

    It 'accepts IPv6 listen addresses, exponent quantities, SemVer prereleases, dotted StorageClass names, and normalizes HostDataRoot' {
        $outDir = Join-Path $TestDrive 'k8s-valid-forms'
        & $script:RenderPs1 `
            -OutputDir $outDir `
            -ImageVersion '0.1.1-rc.1' `
            -SshListenAddress '::' `
            -CpuLimit '1.5e3' `
            -MemoryLimit '1e9' `
            -IncludeLocalStorage `
            -NodeName 'worker-01.example.internal' `
            -HostDataRoot '/srv/soveraign/a//' `
            -StorageClassName 'nfs.csi.k8s.io'

        $cm = Get-Content -LiteralPath (Join-Path $outDir 'configmap.yml') -Raw
        $dep = Get-Content -LiteralPath (Join-Path $outDir 'soveraign.yml') -Raw
        $ls = Get-Content -LiteralPath (Join-Path $outDir 'local-storage.yml') -Raw
        $cm | Should -Match 'SOVERAIGN_SSH_LISTEN_ADDRESS:\s*"::"'
        $dep | Should -Match 'image:\s*docker\.io/codebeltnet/soveraign:0\.1\.1-rc\.1'
        $ls | Should -Match 'storageClassName:\s*"nfs\.csi\.k8s\.io"'
        $ls | Should -Match 'path:\s*"/srv/soveraign/a/home"'

        foreach ($quantity in '1n', '250000000n', '1u', '500000u', '500m', '1k') {
            & $script:RenderPs1 -OutputDir (Join-Path $TestDrive 'k8s-valid-quantity') -CpuRequest $quantity | Out-Null
            (Get-Content -LiteralPath (Join-Path $TestDrive 'k8s-valid-quantity/soveraign.yml') -Raw) | Should -Match ('cpu:\s*"{0}"' -f [regex]::Escape($quantity)) -Because $quantity
        }

        foreach ($address in '0.0.0.0', '::', '::2', '::ffff:10.0.0.1', '2001:db8::1', '1::1.2.3.4') {
            & $script:RenderPs1 -OutputDir (Join-Path $TestDrive 'k8s-valid-listen') -EnableSsh -IncludeSshService -SshListenAddress $address | Out-Null
        }
    }

    It 'removes only stale renderer-managed manifests from a reused OutputDir and leaves unrelated files intact' {
        $outDir = Join-Path $TestDrive 'k8s-reused'
        $pubKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl operator@workstation'
        & $script:RenderPs1 -OutputDir $outDir -EnableSsh -SshListenAddress '0.0.0.0' -SshAuthorizedKeys $pubKey -IncludeSshService -IncludeLocalStorage -NodeName 'n1' -HostDataRoot '/srv/a'
        Set-Content -LiteralPath (Join-Path $outDir 'ssh-service-tailscale.yml') -Value 'stale'
        Set-Content -LiteralPath (Join-Path $outDir 'operator-notes.txt') -Value 'keep'

        $preexisting = @('configmap.yml', 'local-storage.yml', 'operator-notes.txt', 'soveraign.yml', 'ssh-service-tailscale.yml', 'ssh-service.yml')
        @(Get-ChildItem -LiteralPath $outDir -File -Force | ForEach-Object Name | Sort-Object) | Should -Be $preexisting
        $preexistingHashes = @(Get-ChildItem -LiteralPath $outDir -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object Hash)

        # A failed render must not remove, alter, or leave staged files behind.
        { & $script:RenderPs1 -OutputDir $outDir -ImageVersion '0.1.1-01' } | Should -Throw '*exact semantic version*'
        @(Get-ChildItem -LiteralPath $outDir -File -Force | ForEach-Object Name | Sort-Object) | Should -Be $preexisting
        @(Get-ChildItem -LiteralPath $outDir -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object Hash) | Should -Be $preexistingHashes

        & $script:RenderPs1 -OutputDir $outDir
        @(Get-ChildItem -LiteralPath $outDir -File -Force | ForEach-Object Name | Sort-Object) | Should -Be @('configmap.yml', 'operator-notes.txt', 'soveraign.yml')
    }

    It 'keeps every existing file when staging a rendered manifest fails' {
        $outDir = Join-Path $TestDrive 'k8s-staging-failure'
        $renderOut = & $script:RenderPs1 -OutputDir $outDir -EnableSsh -SshListenAddress '0.0.0.0' -IncludeSshService
        ($renderOut -join "`n") | Should -Match 'Rendered 3 Kubernetes manifest'
        $before = @(Get-ChildItem -LiteralPath $outDir -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f (Split-Path -Leaf $_.Path), $_.Hash })

        # The renderer runs in this process, so a directory squatting on the staged path of
        # soveraign.yml (written after configmap.yml) makes that staged write fail.
        New-Item -ItemType Directory -Path (Join-Path $outDir ".soveraign.yml.$PID.tmp") -Force | Out-Null

        { & $script:RenderPs1 -OutputDir $outDir } | Should -Throw
        @(Get-ChildItem -LiteralPath $outDir -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f (Split-Path -Leaf $_.Path), $_.Hash }) | Should -Be $before
    }

    It 'refuses pre-existing staging or backup files and preserves existing recovery copies' {
        $outDir = Join-Path $TestDrive 'k8s-existing-temp'
        & $script:RenderPs1 -OutputDir $outDir | Out-Null
        $existingBak = Join-Path $outDir ".soveraign.yml.$PID.bak"
        Set-Content -LiteralPath $existingBak -Value 'precious-recovery-copy' -NoNewline
        $before = @(Get-ChildItem -LiteralPath $outDir -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f (Split-Path -Leaf $_.Path), $_.Hash })

        { & $script:RenderPs1 -OutputDir $outDir } | Should -Throw '*already exists*'
        (Get-Content -LiteralPath $existingBak -Raw) | Should -BeExactly 'precious-recovery-copy'
        @(Get-ChildItem -LiteralPath $outDir -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f (Split-Path -Leaf $_.Path), $_.Hash }) | Should -Be $before

        Remove-Item -LiteralPath $existingBak -Force
        $existingTmp = Join-Path $outDir ".configmap.yml.$PID.tmp"
        Set-Content -LiteralPath $existingTmp -Value 'preexisting-tmp' -NoNewline
        { & $script:RenderPs1 -OutputDir $outDir } | Should -Throw '*already exists*'
        (Get-Content -LiteralPath $existingTmp -Raw) | Should -BeExactly 'preexisting-tmp'
    }

    It 'rejects destination directories without modifying existing files or moving staged files inside them' {
        $outDir = Join-Path $TestDrive 'k8s-dest-dir'
        & $script:RenderPs1 -OutputDir $outDir -EnableSsh -SshListenAddress '0.0.0.0' -IncludeSshService | Out-Null
        Remove-Item -LiteralPath (Join-Path $outDir 'soveraign.yml') -Force
        New-Item -ItemType Directory -Path (Join-Path $outDir 'soveraign.yml') -Force | Out-Null
        $before = @(Get-ChildItem -LiteralPath $outDir -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f (Split-Path -Leaf $_.Path), $_.Hash })

        { & $script:RenderPs1 -OutputDir $outDir } | Should -Throw '*is a directory*'
        @(Get-ChildItem -LiteralPath $outDir -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f (Split-Path -Leaf $_.Path), $_.Hash }) | Should -Be $before
        @(Get-ChildItem -LiteralPath (Join-Path $outDir 'soveraign.yml') -Force) | Should -BeNullOrEmpty
    }

    It 'rolls back already-committed manifests when a later commit step fails' -Skip:(-not $IsWindows) {
        $outDir = Join-Path $TestDrive 'k8s-commit-rollback'
        & $script:RenderPs1 -OutputDir $outDir -EnableSsh -SshListenAddress '0.0.0.0' -IncludeSshService | Out-Null
        $before = @(Get-ChildItem -LiteralPath $outDir -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f (Split-Path -Leaf $_.Path), $_.Hash })

        # Hold a read-share handle on soveraign.yml so backup copy succeeds, configmap.yml commits,
        # and then replacing soveraign.yml fails, forcing rollback of configmap.yml.
        $lock = [System.IO.File]::Open((Join-Path $outDir 'soveraign.yml'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try {
            { & $script:RenderPs1 -OutputDir $outDir } | Should -Throw '*Previous files were restored*'
        }
        finally {
            $lock.Dispose()
        }

        @(Get-ChildItem -LiteralPath $outDir -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f (Split-Path -Leaf $_.Path), $_.Hash }) | Should -Be $before
    }

    It 'keeps the Bash renderer behaviourally equivalent to the PowerShell renderer' -Skip:(-not ($IsLinux -or $IsMacOS)) {
        $renderSh = Join-Path $script:K8sDir 'render-manifests.sh'
        $pubKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl operator@workstation'

        $shOut = Join-Path $TestDrive 'parity-sh'
        $psOut = Join-Path $TestDrive 'parity-ps'
        & bash $renderSh --output-dir $shOut --enable-ssh --ssh-authorized-keys $pubKey --ssh-listen-address '::' --include-tailscale-ssh-service `
            --include-local-storage --node-name 'n1.example.com' --host-data-root '/srv/a//' --storage-class 'nfs.csi.k8s.io' --cpu-limit '1.5e3' --image-version '0.1.1-rc.1' | Out-Null
        $LASTEXITCODE | Should -Be 0
        & $script:RenderPs1 -OutputDir $psOut -EnableSsh -SshAuthorizedKeys $pubKey -SshListenAddress '::' -IncludeTailscaleSshService `
            -IncludeLocalStorage -NodeName 'n1.example.com' -HostDataRoot '/srv/a//' -StorageClassName 'nfs.csi.k8s.io' -CpuLimit '1.5e3' -ImageVersion '0.1.1-rc.1' | Out-Null
        foreach ($name in 'configmap.yml', 'local-storage.yml', 'soveraign.yml', 'ssh-service-tailscale.yml') {
            (Get-Content -LiteralPath (Join-Path $shOut $name) -Raw) | Should -BeExactly (Get-Content -LiteralPath (Join-Path $psOut $name) -Raw) -Because $name
        }

        # Stale managed manifests are removed from a reused output directory; unrelated files are kept.
        Set-Content -LiteralPath (Join-Path $shOut 'operator-notes.txt') -Value 'keep'
        & bash $renderSh --output-dir $shOut | Out-Null
        $LASTEXITCODE | Should -Be 0
        @(Get-ChildItem -LiteralPath $shOut -File -Force | ForEach-Object Name | Sort-Object) | Should -Be @('configmap.yml', 'operator-notes.txt', 'soveraign.yml')

        # Decimal SI suffixes n and u are valid Kubernetes quantities in both renderers.
        foreach ($quantity in '1n', '1u') {
            $shQ = Join-Path $TestDrive "parity-sh-$quantity"
            $psQ = Join-Path $TestDrive "parity-ps-$quantity"
            & bash $renderSh --output-dir $shQ --cpu-request $quantity | Out-Null
            $LASTEXITCODE | Should -Be 0 -Because $quantity
            & $script:RenderPs1 -OutputDir $psQ -CpuRequest $quantity | Out-Null
            (Get-Content -LiteralPath (Join-Path $shQ 'soveraign.yml') -Raw) | Should -BeExactly (Get-Content -LiteralPath (Join-Path $psQ 'soveraign.yml') -Raw) -Because $quantity
        }

        # A failed staged write (read-only output directory; root bypasses this, so skip there)
        # leaves every existing file unchanged instead of deleting stale manifests first.
        if ((& id -u) -ne '0') {
            $shFail = Join-Path $TestDrive 'parity-sh-staging-failure'
            & bash $renderSh --output-dir $shFail --enable-ssh --ssh-listen-address '0.0.0.0' --include-ssh-service | Out-Null
            $LASTEXITCODE | Should -Be 0
            $before = @(Get-ChildItem -LiteralPath $shFail -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f $_.Path, $_.Hash })
            & bash -c 'chmod a-w "$1" && bash "$2" --output-dir "$1" 2>/dev/null; status=$?; chmod u+w "$1"; exit $status' _ $shFail $renderSh | Out-Null
            $LASTEXITCODE | Should -Not -Be 0
            @(Get-ChildItem -LiteralPath $shFail -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f $_.Path, $_.Hash }) | Should -Be $before
        }

        # An existing directory at a destination manifest path must fail fast without modifying
        # earlier manifests or moving staged files inside the directory.
        $shDirDst = Join-Path $TestDrive 'parity-sh-dest-dir'
        & bash $renderSh --output-dir $shDirDst --enable-ssh --ssh-listen-address '0.0.0.0' --include-ssh-service | Out-Null
        $LASTEXITCODE | Should -Be 0
        Remove-Item -LiteralPath (Join-Path $shDirDst 'soveraign.yml') -Force
        New-Item -ItemType Directory -Path (Join-Path $shDirDst 'soveraign.yml') -Force | Out-Null
        $beforeDirDst = @(Get-ChildItem -LiteralPath $shDirDst -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f (Split-Path -Leaf $_.Path), $_.Hash })
        & bash $renderSh --output-dir $shDirDst 2>$null | Out-Null
        $LASTEXITCODE | Should -Not -Be 0
        @(Get-ChildItem -LiteralPath $shDirDst -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f (Split-Path -Leaf $_.Path), $_.Hash }) | Should -Be $beforeDirDst
        @(Get-ChildItem -LiteralPath (Join-Path $shDirDst 'soveraign.yml') -Force) | Should -BeNullOrEmpty

        # A mid-commit mv failure after configmap.yml is replaced must roll back configmap.yml,
        # keep stale manifests intact, and leave no temporary or backup files behind.
        $shRollback = Join-Path $TestDrive 'parity-sh-commit-rollback'
        & bash $renderSh --output-dir $shRollback --enable-ssh --ssh-listen-address '0.0.0.0' --include-ssh-service | Out-Null
        $LASTEXITCODE | Should -Be 0
        $beforeRollback = @(Get-ChildItem -LiteralPath $shRollback -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f (Split-Path -Leaf $_.Path), $_.Hash })

        $fakeBin = Join-Path $TestDrive 'parity-sh-fake-bin'
        New-Item -ItemType Directory -Path $fakeBin -Force | Out-Null
        $realMv = (& bash -c 'command -v mv').Trim()
        $mvWrapper = @"
#!/usr/bin/env bash
for arg in "`$@"; do
    case "`$arg" in
        *.soveraign.yml.*.tmp) exit 1 ;;
    esac
done
exec "$realMv" "`$@"
"@
        [System.IO.File]::WriteAllText((Join-Path $fakeBin 'mv'), ($mvWrapper -replace "`r`n", "`n"), [System.Text.UTF8Encoding]::new($false))
        & chmod +x (Join-Path $fakeBin 'mv')

        & bash -c 'PATH="$1:$PATH" bash "$2" --output-dir "$3" 2>/dev/null' _ $fakeBin $renderSh $shRollback | Out-Null
        $LASTEXITCODE | Should -Not -Be 0
        @(Get-ChildItem -LiteralPath $shRollback -File -Force | Sort-Object Name | Get-FileHash | ForEach-Object { '{0}={1}' -f (Split-Path -Leaf $_.Path), $_.Hash }) | Should -Be $beforeRollback

        # Mid-commit mv failure on a fresh output directory must remove newly committed files too.
        $shRollbackNew = Join-Path $TestDrive 'parity-sh-commit-rollback-new'
        & bash -c 'PATH="$1:$PATH" bash "$2" --output-dir "$3" 2>/dev/null' _ $fakeBin $renderSh $shRollbackNew | Out-Null
        $LASTEXITCODE | Should -Not -Be 0
        @(Get-ChildItem -LiteralPath $shRollbackNew -Force) | Should -BeNullOrEmpty

        # Unreadable existing manifest in a writable output directory succeeds via rename-based backup.
        if ((& id -u) -ne '0') {
            $shUnreadable = Join-Path $TestDrive 'parity-sh-unreadable'
            & bash $renderSh --output-dir $shUnreadable | Out-Null
            $LASTEXITCODE | Should -Be 0
            & chmod 000 (Join-Path $shUnreadable 'soveraign.yml')
            & bash $renderSh --output-dir $shUnreadable --instance-name 'agent-rerender' | Out-Null
            $LASTEXITCODE | Should -Be 0
            (Get-Content -LiteralPath (Join-Path $shUnreadable 'soveraign.yml') -Raw) | Should -Match 'name:\s*agent-rerender'
        }

        # Pre-existing staging symlink must be refused without following it outside --output-dir.
        $shSymlinkOut = Join-Path $TestDrive 'parity-sh-symlink'
        $outsideTarget = Join-Path $TestDrive 'outside-target.txt'
        Set-Content -LiteralPath $outsideTarget -Value 'do-not-overwrite' -NoNewline
        New-Item -ItemType Directory -Path $shSymlinkOut -Force | Out-Null
        & bash -c 'ln -s "$1" "$2/.configmap.yml.$$.tmp" && exec bash "$3" --output-dir "$2" 2>/dev/null' _ $outsideTarget $shSymlinkOut $renderSh | Out-Null
        $LASTEXITCODE | Should -Not -Be 0
        (Get-Content -LiteralPath $outsideTarget -Raw) | Should -BeExactly 'do-not-overwrite'

        $rejected = @(
            @('--ssh-listen-address', '999.999.999.999'),
            @('--ssh-listen-address', '127.1'),
            @('--ssh-listen-address', '1::2::3'),
            @('--enable-ssh', '--include-ssh-service', '--ssh-listen-address', '0:0:0:0:0:0:0:1'),
            @('--enable-ssh', '--include-ssh-service', '--ssh-listen-address', '::ffff:127.0.0.1'),
            @('--include-local-storage', '--node-name', 'n1', '--host-data-root', '//'),
            @('--include-local-storage', '--node-name', 'n1', '--host-data-root', '/srv/a', '--storage-class', 'a..b'),
            @('--cpu-limit', '1e'),
            @('--image-version', '0.1.1-01'),
            @('--image-version', '0.1.1-alpha.')
        )
        foreach ($arguments in $rejected) {
            & bash $renderSh --output-dir (Join-Path $TestDrive 'parity-bad') @arguments 2>$null | Out-Null
            $LASTEXITCODE | Should -Not -Be 0 -Because ($arguments -join ' ')
        }
    }

    It 'documents all five remote connectivity patterns and replacement session boundaries in docs/remote-connectivity.md' {
        $connDoc = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'docs/remote-connectivity.md') -Raw
        $connDoc | Should -Match 'kubectl port-forward'
        $connDoc | Should -Match 'LoadBalancer'
        $connDoc | Should -Match 'WireGuard'
        $connDoc | Should -Match 'Tailscale'
        $connDoc | Should -Match 'Never enable Tailscale Funnel'
        $connDoc | Should -Match 'Orca'
        $connDoc | Should -Match 'Existing live SSH sessions do not survive Pod or container replacement'
    }

    It 'documents non-destructive v0.1.0 single-PVC subPath and legacy-selector migration and rollback in kubernetes/README.md' {
        $k8sReadme = Get-Content -LiteralPath (Join-Path $script:K8sDir 'README.md') -Raw
        $k8sReadme | Should -Match 'Non-Destructive Migration from a v0\.1\.0 Single-PVC'
        $k8sReadme | Should -Match 'subPath: home'
        $k8sReadme | Should -Match 'field is immutable'
        $k8sReadme | Should -Match 'Path A: Static Local `Retain` PV'
        $k8sReadme | Should -Match 'Path B: Dynamic / Non-Local Single `subPath` PVC'
        $k8sReadme | Should -Match 'sshd_host_\*_key'
        $k8sReadme | Should -Match 'Deterministic Rollback'
        $k8sReadme | Should -Not -Match '(?i)aicia'
    }
}

Describe 'Post-deployment official runtime installer contract' {
    BeforeAll {
        $script:Installer = Get-Content -LiteralPath $script:RuntimeInstallerPath -Raw
    }

    It 'supports all six official runtimes plus list and update commands' {
        $script:Installer | Should -Match 'SUPPORTED_RUNTIMES=\(codex claude antigravity opencode copilot freebuff\)'
        $script:Installer | Should -Match '(?m)^\s+list\)'
        $script:Installer | Should -Match '(?m)^\s+update\)'
    }

    It 'uses verified official upstream channels and persistent user directories' {
        $script:Installer | Should -Match '@openai/codex'
        $script:Installer | Should -Match 'https://claude\.ai/install\.sh'
        $script:Installer | Should -Match 'https://antigravity\.google/cli/install\.sh'
        $script:Installer | Should -Match '@opencode/cli'
        $script:Installer | Should -Match 'https://gh\.io/copilot-install'
        $script:Installer | Should -Match 'install_npm_runtime "freebuff" "freebuff" "freebuff"'
    }

    It 'enforces non-root execution, native architecture checks, and binary resolution verification' {
        $script:Installer | Should -Match 'id -u'
        $script:Installer | Should -Match 'x86_64\|aarch64'
        $script:Installer | Should -Match 'verify_installed'
    }

    It 'verifies all six supported runtimes by default in container smoke tests including post-replacement execution' {
        $smokeScript = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'scripts/Test-SoveraignContainer.ps1') -Raw
        $smokeScript | Should -Match "@\('codex', 'claude', 'antigravity', 'opencode', 'copilot', 'freebuff'\)"
        $smokeScript | Should -Match 'Test-RuntimeExecutable'
        $smokeScript | Should -Match 'Test-RuntimeAttribution'
        $smokeScript | Should -Match "-Phase 'post-replacement'"
    }
}

Describe 'Identity-first attribution principle and provisioning contract' {
    BeforeAll {
        $script:AgentsMd = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'AGENTS.md') -Raw
        $script:ReadmeMd = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'README.md') -Raw
        $script:ArchMd = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'docs/architecture.md') -Raw
        $script:RuntimesMd = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'docs/runtimes.md') -Raw
        $script:Installer = Get-Content -LiteralPath $script:RuntimeInstallerPath -Raw
    }

    It 'consolidates the fifth foundational principle into AGENTS.md, README.md, and docs/architecture.md' {
        foreach ($doc in @($script:AgentsMd, $script:ReadmeMd, $script:ArchMd)) {
            $doc | Should -Match 'Attribute the identity, not the intelligence\.'
            $doc | Should -Not -Match '(?i)\bfour foundational principles\b'
        }
        $script:AgentsMd | Should -Match 'five foundational principles'
        $script:ArchMd | Should -Match 'Five foundational principles'
        $script:ArchMd | Should -Match '### ADR-007:'
    }

    It 'documents runtime attribution configuration, limitations, and separation from Codebelt Agentic in docs/runtimes.md' {
        $script:RuntimesMd | Should -Match 'Identity-First Attribution Configuration'
        $script:RuntimesMd | Should -Match 'Codebelt Agentic'
        $script:RuntimesMd | Should -Match 'validate-commit-trailers\.ps1'
        $script:RuntimesMd | Should -Match 'git-remote-release'
        $script:RuntimesMd | Should -Match 'commit_attribution_enabled'
        $script:RuntimesMd | Should -Match 'core\.hooksPath'
    }

    It 'integrates safe, idempotent attribution provisioning for all six runtimes without global Git hooks' {
        foreach ($rt in @('codex', 'claude', 'antigravity', 'opencode', 'copilot', 'freebuff')) {
            $script:Installer | Should -Match "configure_runtime_attribution `"$rt`""
        }
        $script:Installer | Should -Match 'ATTRIBUTION_BLOCK_START="<!-- soveraign:identity-first-attribution:start -->"'
        $script:Installer | Should -Match 'ATTRIBUTION_BLOCK_END="<!-- soveraign:identity-first-attribution:end -->"'
        $script:Installer | Should -Match 'sessionUrl: false'
        $script:Installer | Should -Match 'includeCoAuthoredBy: false'
        $script:Installer | Should -Match 'trigger: always_on'
        $script:Installer | Should -Match 'soveraign-attribution\.md'
        $script:Installer | Should -Not -Match 'core\.hooksPath'
        $script:Installer | Should -Not -Match 'aicia'
    }
}

Describe 'Docker Compose autonomy, host isolation, and instance-scoped persistence defaults' {
    BeforeAll {
        $script:Compose = Get-Content -LiteralPath $script:ComposePath -Raw
    }

    It 'preserves privileged false without blocking legitimate in-container sudo' {
        $script:Compose | Should -Match 'privileged:\s*false'
        $script:Compose | Should -Not -Match 'no-new-privileges:true'
        $script:Compose | Should -Not -Match 'cap_drop:\s*\r?\n\s*-\s*ALL'
    }

    It 'does not mount host rootful Docker socket or expose public ports by default' {
        $script:Compose | Should -Not -Match '/var/run/docker\.sock'
        $script:Compose | Should -Not -Match '(?m)^\s+ports:'
    }

    It 'scopes Compose project name and volumes per instance rather than a fixed project name' {
        $script:Compose | Should -Not -Match '(?m)^name:\s*soveraign\s*$'
        $script:Compose | Should -Match '(?m)^name:\s*\$\{COMPOSE_PROJECT_NAME:-\$\{SOVERAIGN_INSTANCE_NAME:-soveraign-agent\}\}'
    }

    It 'defines persistent volumes and explicit restart policy without redundant init or :latest' {
        $script:Compose | Should -Match 'restart:\s*unless-stopped'
        $script:Compose | Should -Not -Match '(?m)^\s*init:\s*true\b'
        $script:Compose | Should -Match 'soveraign_home:/home/agent'
        $script:Compose | Should -Match 'soveraign_workspace:/workspace'
        $script:Compose | Should -Match 'soveraign_cache:/home/agent/\.cache'
        $script:Compose | Should -Not -Match ':latest'
    }
}

Describe 'GitHub Actions workflow policy invariants' {
    It 'uses fixed runner labels, release tags for Codebelt actions, and full commit SHAs for third-party actions' {
        $workflowFiles = Get-ChildItem -LiteralPath $script:WorkflowsDir -Filter '*.yml'
        $workflowFiles.Count | Should -BeGreaterThan 0

        foreach ($file in $workflowFiles) {
            $content = Get-Content -LiteralPath $file.FullName -Raw
            $content | Should -Not -Match 'ubuntu-latest'
            $content | Should -Not -Match 'windows-latest'

            $usesMatches = [regex]::Matches($content, '(?m)^\s*uses:\s*([^\s#]+)')
            foreach ($match in $usesMatches) {
                $actionRef = $match.Groups[1].Value
                if ($actionRef.StartsWith('./')) {
                    continue
                }
                if ($actionRef.StartsWith('codebeltnet/')) {
                    $actionRef | Should -Match '^codebeltnet/[^@]+@v\d+(\.\d+)*$'
                }
                else {
                    $actionRef | Should -Match '^[^@]+@[0-9a-f]{40}$'
                }
            }
        }
    }
}
