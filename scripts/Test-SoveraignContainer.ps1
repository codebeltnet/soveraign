#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $ImageTag,
    [ValidateSet('amd64', 'arm64')]
    [string] $ExpectedArch,
    [string] $ExternalDockerHost
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$fixtureDir = Join-Path $repoRoot 'tests/fixtures/dotnet-smoke'
$runId = [guid]::NewGuid().ToString('N').Substring(0, 8)
$homeVol = "soveraign-smoke-home-$runId"
$workVol = "soveraign-smoke-work-$runId"
$c1 = "soveraign-smoke-1-$runId"
$c2 = "soveraign-smoke-2-$runId"

function Invoke-CheckedDocker {
    param([Parameter(Mandatory)][string[]] $Args)
    $output = & docker @Args 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "docker $($Args -join ' ') failed (exit $LASTEXITCODE):`n$($output -join "`n")"
    }
    $output
}

function Assert-Condition {
    param(
        [Parameter(Mandatory)][bool] $Condition,
        [Parameter(Mandatory)][string] $Message
    )
    if (-not $Condition) {
        throw "SMOKE TEST FAILED: $Message"
    }
    Write-Host "  [PASS] $Message"
}

try {
    Write-Host "=== Soveraign Native Container Smoke Tests ($ImageTag) ==="

    # 1. Inspect image metadata & user
    $imageUser = (Invoke-CheckedDocker @('image', 'inspect', '--format', '{{.Config.User}}', $ImageTag) | Select-Object -Last 1).ToString().Trim()
    Assert-Condition ($imageUser -ceq '1000:1000') "Image configured for non-root user 1000:1000 (got '$imageUser')"

    $imageArch = (Invoke-CheckedDocker @('image', 'inspect', '--format', '{{.Architecture}}', $ImageTag) | Select-Object -Last 1).ToString().Trim()
    if ($ExpectedArch) {
        Assert-Condition ($imageArch -ceq $ExpectedArch) "Image architecture matches expected '$ExpectedArch' (got '$imageArch')"
    }

    $ubuntuLabel = (Invoke-CheckedDocker @('image', 'inspect', '--format', '{{index .Config.Labels "net.codebelt.soveraign.ubuntu.version"}}', $ImageTag) | Select-Object -Last 1).ToString().Trim()
    $dotnetLabel = (Invoke-CheckedDocker @('image', 'inspect', '--format', '{{index .Config.Labels "net.codebelt.soveraign.dotnet.channels"}}', $ImageTag) | Select-Object -Last 1).ToString().Trim()
    Assert-Condition ($ubuntuLabel -ceq '26.04') "OCI label net.codebelt.soveraign.ubuntu.version is '26.04' (got '$ubuntuLabel')"
    Assert-Condition ($dotnetLabel -ceq '10.0,11.0') "OCI label net.codebelt.soveraign.dotnet.channels is '10.0,11.0' (got '$dotnetLabel')"

    # 2. Clean image hygiene check (no embedded credentials or personal data)
    $hygieneOut = Invoke-CheckedDocker @(
        'run', '--rm', $ImageTag, 'bash', '-lc',
        'set -e; test ! -e "$HOME/.ssh/id_rsa"; test ! -e "$HOME/.ssh/id_ed25519"; test ! -e "$HOME/.netrc"; test ! -e "$HOME/.npmrc"; test ! -e "$HOME/.config/gh/hosts.yml"; test ! -e "$HOME/.codex/auth.json"; echo CLEAN'
    )
    Assert-Condition (($hygieneOut -join "`n") -match 'CLEAN') 'Fresh image contains no embedded credentials or personal auth state'

    # 3. Create persistent volumes and launch container 1 with runtime identity config
    $null = Invoke-CheckedDocker @('volume', 'create', $homeVol)
    $null = Invoke-CheckedDocker @('volume', 'create', $workVol)

    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $c1,
        '--hostname', 'soveraign-smoke',
        '--security-opt', 'no-new-privileges:true',
        '--cap-drop', 'ALL',
        '-e', 'SOVERAIGN_AGENT_NAME=smoke-agent',
        '-e', 'SOVERAIGN_AGENT_DISPLAY_NAME=Smoke Test Agent',
        '-e', 'SOVERAIGN_INSTANCE_NAME=smoke-01',
        '-e', 'SOVERAIGN_GIT_USER_NAME=Smoke Agent (Bot)',
        '-e', 'SOVERAIGN_GIT_USER_EMAIL=smoke-agent@example.invalid',
        '-v', "${homeVol}:/home/agent",
        '-v', "${workVol}:/workspace",
        $ImageTag
    )

    # Wait briefly for entrypoint initialization
    Start-Sleep -Seconds 2

    # 4. Non-root runtime, PID 1 tini, UTF-8 locale, architecture
    $sysCheck = (Invoke-CheckedDocker @(
        'exec', $c1, 'bash', '-lc',
        'echo "UID=$(id -u)"; echo "GID=$(id -g)"; echo "USER=$(whoami)"; echo "ARCH=$(uname -m)"; echo "LANG=$LANG"; echo "PID1=$(cat /proc/1/comm)"'
    )) -join "`n"
    Assert-Condition ($sysCheck -match 'UID=1000' -and $sysCheck -match 'GID=1000' -and $sysCheck -match 'USER=agent') 'Container executes as non-root agent (1000:1000)'
    Assert-Condition ($sysCheck -match 'LANG=en_US\.UTF-8') 'UTF-8 locale en_US.UTF-8 is active'
    Assert-Condition ($sysCheck -match 'PID1=tini') 'tini is PID 1 for signal handling and process reaping'
    if ($ExpectedArch -ceq 'amd64') {
        Assert-Condition ($sysCheck -match 'ARCH=x86_64') 'Runtime kernel/userland architecture is native x86_64'
    } elseif ($ExpectedArch -ceq 'arm64') {
        Assert-Condition ($sysCheck -match 'ARCH=aarch64') 'Runtime kernel/userland architecture is native aarch64'
    }

    # 5. Runtime agent identity applied without rebuilding image
    $idCheck = (Invoke-CheckedDocker @(
        'exec', $c1, 'bash', '-lc',
        'echo "GIT_NAME=$(git config user.name)"; echo "GIT_EMAIL=$(git config user.email)"; grep -E "^SOVERAIGN_AGENT_NAME=" "$HOME/.config/soveraign/identity.env"'
    )) -join "`n"
    Assert-Condition ($idCheck -match 'GIT_NAME=Smoke Agent \(Bot\)' -and $idCheck -match 'GIT_EMAIL=smoke-agent@example\.invalid') 'Runtime Git identity configured via environment variables'
    Assert-Condition ($idCheck -match 'SOVERAIGN_AGENT_NAME=smoke-agent') 'Runtime agent identity metadata persisted to ~/.config/soveraign/identity.env'

    # 6. Primary stack: .NET 10 LTS + .NET 11 STS + PowerShell 7
    $dotnetSdks = (Invoke-CheckedDocker @('exec', $c1, 'dotnet', '--list-sdks')) -join "`n"
    Assert-Condition ($dotnetSdks -match '(?m)^10\.0\.') '.NET 10 LTS SDK is installed'
    Assert-Condition ($dotnetSdks -match '(?m)^11\.0\.') '.NET 11 STS SDK is installed'

    $pwshVer = (Invoke-CheckedDocker @('exec', $c1, 'pwsh', '-NoProfile', '-Command', '$PSVersionTable.PSVersion.ToString()')) -join ''
    Assert-Condition ($pwshVer.Trim() -match '^7\.') "PowerShell 7 is operational ($($pwshVer.Trim()))"

    # 7. Complementary stacks & developer/infrastructure tools
    $toolCmd = @'
set -e
node --version
npm --version
python3 --version
uv --version
go version
gcc --version | head -n 1
cmake --version | head -n 1
git --version
gh --version | head -n 1
ssh -V 2>&1
tmux -V
curl --version | head -n 1
wget --version | head -n 1
jq --version
yq --version
rg --version | head -n 1
fd --version
fzf --version
bat --version
eza --version | head -n 2
nvim --version | head -n 1
lazygit --version
btop --version
starship --version
docker --version
docker buildx version
docker compose version
kubectl version --client
helm version --short
'@ -replace "`r", ''
    $null = Invoke-CheckedDocker @('exec', $c1, 'bash', '-lc', $toolCmd)
    Assert-Condition $true 'All complementary stacks, developer tools, and infrastructure CLIs operate natively'

    # 8. Agent runtimes (no credentials or billable inference)
    $runtimeCmd = @'
set -e
codex --version
opencode --version
copilot --version
test -x "$(command -v freebuff)"
soveraign-install-runtime list
test ! -x /usr/local/bin/claude
test ! -x /usr/local/bin/agy
'@ -replace "`r", ''
    $runtimeOut = (Invoke-CheckedDocker @('exec', $c1, 'bash', '-lc', $runtimeCmd)) -join "`n"
    Assert-Condition ($runtimeOut -match 'claude' -and $runtimeOut -match 'antigravity') 'Pre-installed agent runtimes operational and proprietary runtimes excluded from base image'

    # 9. tmux session persistence across client disconnection
    $null = Invoke-CheckedDocker @('exec', $c1, 'tmux', 'new-session', '-d', '-s', 'soveraign-test', 'sleep 300')
    $tmuxSessions = (Invoke-CheckedDocker @('exec', $c1, 'tmux', 'list-sessions', '-F', '#{session_name}')) -join "`n"
    Assert-Condition ($tmuxSessions -match '(?m)^soveraign-test$') 'tmux session survives client detachment and docker exec reconnection'
    $null = Invoke-CheckedDocker @('exec', $c1, 'tmux', 'kill-session', '-t', 'soveraign-test')

    # 10. Representative .NET 10 + .NET 11 native build and execution
    $null = Invoke-CheckedDocker @('cp', $fixtureDir, "${c1}:/tmp/dotnet-smoke")
    $dotnetRunOut = (Invoke-CheckedDocker @(
        'exec', $c1, 'bash', '-lc',
        'set -e; cp -r /tmp/dotnet-smoke /workspace/dotnet-smoke; cd /workspace/dotnet-smoke; dotnet build -c Release --nologo; dotnet run -c Release --no-build --framework net10.0; dotnet run -c Release --no-build --framework net11.0'
    )) -join "`n"
    Assert-Condition ($dotnetRunOut -match 'SMOKE_OK\|net10\.0' -and $dotnetRunOut -match 'SMOKE_OK\|net11\.0') 'Representative .NET 10 and .NET 11 project builds and executes natively'

    # 11. Persistent state survives container replacement without overwriting user customizations
    $null = Invoke-CheckedDocker @(
        'exec', $c1, 'bash', '-lc',
        'echo "persisted-home-state" > "$HOME/.agent/marker.txt"; echo "# user-custom-marker" >> "$HOME/.bashrc"; echo "persisted-work-state" > /workspace/work-marker.txt'
    )
    $null = Invoke-CheckedDocker @('rm', '-f', $c1)

    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $c2,
        '--security-opt', 'no-new-privileges:true',
        '--cap-drop', 'ALL',
        '-e', 'SOVERAIGN_AGENT_NAME=smoke-agent-v2',
        '-v', "${homeVol}:/home/agent",
        '-v', "${workVol}:/workspace",
        $ImageTag
    )
    Start-Sleep -Seconds 2

    $persistOut = (Invoke-CheckedDocker @(
        'exec', $c2, 'bash', '-lc',
        'set -e; cat "$HOME/.agent/marker.txt"; grep -F "# user-custom-marker" "$HOME/.bashrc"; cat /workspace/work-marker.txt'
    )) -join "`n"
    Assert-Condition ($persistOut -match 'persisted-home-state' -and $persistOut -match '# user-custom-marker' -and $persistOut -match 'persisted-work-state') 'Persistent home, user customizations, and workspace survive container replacement'

    # 12. Optional external Docker engine check (when explicitly authorized)
    if ($ExternalDockerHost) {
        $extDockerOut = (Invoke-CheckedDocker @(
            'exec', '-e', "DOCKER_HOST=$ExternalDockerHost", $c2, 'docker', 'version', '--format', '{{.Server.Version}}'
        )) -join ''
        Assert-Condition ($extDockerOut.Trim() -ne '') "External Docker engine reachable via DOCKER_HOST ($($extDockerOut.Trim()))"
    }

    Write-Host '=== All Soveraign container smoke tests PASSED ==='
}
finally {
    & docker rm -f $c1 $c2 2>$null | Out-Null
    & docker volume rm -f $homeVol $workVol 2>$null | Out-Null
}
