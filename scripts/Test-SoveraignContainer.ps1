#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $ImageTag,
    [ValidateSet('amd64', 'arm64')]
    [string] $ExpectedArch,
    [string[]] $RuntimeSmokeTargets = @('codex', 'claude', 'antigravity', 'opencode', 'copilot', 'freebuff'),
    [switch] $SkipRuntimeInstall,
    [string] $ExternalDockerHost
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$fixtureDir = Join-Path $repoRoot 'tests/fixtures/dotnet-smoke'
$k8sDir = Join-Path $repoRoot 'kubernetes'
$composeFile = Join-Path $repoRoot 'docker/compose.yaml'
$composeSshFile = Join-Path $repoRoot 'examples/compose.ssh.yml'
$runId = [guid]::NewGuid().ToString('N').Substring(0, 8)
$homeVol = "soveraign-smoke-home-$runId"
$workVol = "soveraign-smoke-work-$runId"
$sshHomeVol = "soveraign-smoke-ssh-home-$runId"
$sshWorkVol = "soveraign-smoke-ssh-work-$runId"
$sshNetHomeVol = "soveraign-smoke-sshnet-home-$runId"
$sshNetWorkVol = "soveraign-smoke-sshnet-work-$runId"
$sshNetName = "soveraign-smoke-net-$runId"
$legacyHomeVol = "soveraign-smoke-legacy-home-$runId"
$upgradeHomeVol = "soveraign-smoke-upg-home-$runId"
$upgradeWorkVol = "soveraign-smoke-upg-work-$runId"
$restoreHomeVol = "soveraign-smoke-rst-home-$runId"
$restoreWorkVol = "soveraign-smoke-rst-work-$runId"
$gitTestVol = "soveraign-smoke-git-$runId"
$c1 = "soveraign-smoke-1-$runId"
$c2 = "soveraign-smoke-2-$runId"
$cNetProbe = "soveraign-smoke-netprobe-$runId"
$cSsh1 = "soveraign-smoke-ssh1-$runId"
$cSsh2 = "soveraign-smoke-ssh2-$runId"
$cSshNet1 = "soveraign-smoke-sshnet1-$runId"
$cSshNet2 = "soveraign-smoke-sshnet2-$runId"
$cSshLegacy = "soveraign-smoke-sshl-$runId"
$cSshBad = "soveraign-smoke-sshb-$runId"
$cSshOffline = "soveraign-smoke-sshoff-$runId"
$cUpgrade = "soveraign-smoke-upg-$runId"
$cRestore = "soveraign-smoke-rst-$runId"
$cRootMount = "soveraign-smoke-rootmnt-$runId"
$composeEnvFile = Join-Path ([System.IO.Path]::GetTempPath()) "soveraign-smoke-compose-$runId.env"
$composeInstance = "soveraign-cmp-$runId"
$composeSshKeyFile = Join-Path ([System.IO.Path]::GetTempPath()) "soveraign-smoke-compose-$runId.key"
$composeKnownHostsFile = Join-Path ([System.IO.Path]::GetTempPath()) "soveraign-smoke-compose-$runId.known_hosts"

function Invoke-CheckedDocker {
    param([Parameter(Mandatory)][string[]] $Args)
    $output = & docker @Args 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "docker $($Args -join ' ') failed (exit $LASTEXITCODE):`n$($output -join "`n")"
    }
    $output
}

function Invoke-ContainerBash {
    param(
        [Parameter(Mandatory)][string] $ContainerName,
        [Parameter(Mandatory)][string] $Script
    )
    $normalized = $Script -replace "`r", ''
    $b64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($normalized))
    $runner = "f=`$(mktemp); trap 'rm -f `"`$f`"' EXIT; printf '%s' '$b64' | base64 -d > `"`$f`"; bash -l `"`$f`""
    Invoke-CheckedDocker @('exec', $ContainerName, 'bash', '-lc', $runner)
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

    # 2. Clean image hygiene check (no embedded credentials and no pre-bundled vendor agent runtimes)
    $hygieneScript = @'
set -e
test ! -e "$HOME/.ssh/id_rsa"
test ! -e "$HOME/.ssh/id_ed25519"
test ! -e "$HOME/.netrc"
test ! -e "$HOME/.npmrc"
test ! -e "$HOME/.config/gh/hosts.yml"
test ! -e "$HOME/.codex/auth.json"
for bin in codex claude agy opencode copilot freebuff; do
    if command -v "$bin" >/dev/null 2>&1; then
        echo "UNEXPECTED_PREINSTALLED_RUNTIME=$bin" >&2
        exit 1
    fi
done
echo CLEAN
'@ -replace "`r", ''
    $hygieneOut = Invoke-CheckedDocker @('run', '--rm', $ImageTag, 'bash', '-lc', $hygieneScript)
    Assert-Condition (($hygieneOut -join "`n") -match 'CLEAN') 'Fresh image contains no embedded credentials and no pre-bundled vendor agent runtimes'

    # 3. Verify independent Docker Compose instance scoping (even with the same logical agent identity)
    $prevInst = $env:SOVERAIGN_INSTANCE_NAME
    $prevProj = $env:COMPOSE_PROJECT_NAME
    $prevAgent = $env:SOVERAIGN_AGENT_NAME
    try {
        Remove-Item Env:COMPOSE_PROJECT_NAME -ErrorAction SilentlyContinue
        $env:SOVERAIGN_AGENT_NAME = 'shared-logical-agent'

        $env:SOVERAIGN_INSTANCE_NAME = "smoke-inst-a-$runId"
        $cfgA = (Invoke-CheckedDocker @('compose', '-f', $composeFile, 'config')) -join "`n"

        $env:SOVERAIGN_INSTANCE_NAME = "smoke-inst-b-$runId"
        $cfgB = (Invoke-CheckedDocker @('compose', '-f', $composeFile, 'config')) -join "`n"

        Assert-Condition (
            $cfgA -match "(?m)^name:\s*smoke-inst-a-$runId\b" -and
            $cfgA -match "smoke-inst-a-${runId}_soveraign_home" -and
            $cfgB -match "(?m)^name:\s*smoke-inst-b-$runId\b" -and
            $cfgB -match "smoke-inst-b-${runId}_soveraign_home"
        ) 'Independently configured Compose instances resolve to independently scoped projects and persistent volumes'
    }
    finally {
        if ($null -eq $prevInst) { Remove-Item Env:SOVERAIGN_INSTANCE_NAME -ErrorAction SilentlyContinue } else { $env:SOVERAIGN_INSTANCE_NAME = $prevInst }
        if ($null -eq $prevProj) { Remove-Item Env:COMPOSE_PROJECT_NAME -ErrorAction SilentlyContinue } else { $env:COMPOSE_PROJECT_NAME = $prevProj }
        if ($null -eq $prevAgent) { Remove-Item Env:SOVERAIGN_AGENT_NAME -ErrorAction SilentlyContinue } else { $env:SOVERAIGN_AGENT_NAME = $prevAgent }
    }

    # 4. Create persistent volumes and launch container 1 (non-privileged with default Docker confinement)
    $null = Invoke-CheckedDocker @('volume', 'create', $homeVol)
    $null = Invoke-CheckedDocker @('volume', 'create', $workVol)

    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $c1,
        '--hostname', 'soveraign-smoke',
        '-e', 'SOVERAIGN_AGENT_NAME=smoke-agent',
        '-e', 'SOVERAIGN_AGENT_DISPLAY_NAME=Smoke Test Agent',
        '-e', 'SOVERAIGN_INSTANCE_NAME=smoke-01',
        '-e', 'SOVERAIGN_GIT_USER_NAME=Smoke Agent (Bot)',
        '-e', 'SOVERAIGN_GIT_USER_EMAIL=smoke-agent@example.invalid',
        '-v', "${homeVol}:/home/agent",
        '-v', "${workVol}:/workspace",
        $ImageTag
    )

    # Wait for initial container startup (including decoupled initial Codebelt Agentic skills sync into empty persistent home)
    $ready = $false
    for ($i = 0; $i -lt 45; $i++) {
        $probe = & docker exec $c1 bash -lc 'test -f "$HOME/.config/soveraign/identity.env" && soveraign-sync-skills verify >/dev/null 2>&1 && echo READY' 2>$null
        if (($probe -join "`n") -match 'READY') {
            $ready = $true
            break
        }
        Start-Sleep -Seconds 2
    }
    Assert-Condition $ready 'Container initialized runtime identity and initial Codebelt Agentic skills into empty persistent home'

    # 5. Non-root runtime, PID 1 tini, UTF-8 locale, architecture, host isolation, and SSH disabled by default
    $isPrivileged = (Invoke-CheckedDocker @('inspect', '--format', '{{.HostConfig.Privileged}}', $c1) | Select-Object -Last 1).ToString().Trim()
    Assert-Condition ($isPrivileged -ceq 'false') 'Container runs non-privileged (HostConfig.Privileged=false)'

    $sysCheck = (Invoke-CheckedDocker @(
        'exec', $c1, 'bash', '-lc',
        'echo "UID=$(id -u)"; echo "GID=$(id -g)"; echo "USER=$(whoami)"; echo "ARCH=$(uname -m)"; echo "LANG=$LANG"; echo "PID1=$(cat /proc/1/comm)"; test ! -e /var/run/docker.sock && echo "NO_DOCKER_SOCK=1"; ! pgrep -x sshd >/dev/null 2>&1 && echo "SSH_DISABLED_BY_DEFAULT=1"; ! command -v bwrap >/dev/null 2>&1 && echo "NO_BWRAP=1"'
    )) -join "`n"
    Assert-Condition ($sysCheck -match 'UID=1000' -and $sysCheck -match 'GID=1000' -and $sysCheck -match 'USER=agent') 'Container executes as dedicated non-root agent (1000:1000)'
    Assert-Condition ($sysCheck -match 'LANG=en_US\.UTF-8') 'UTF-8 locale en_US.UTF-8 is active'
    Assert-Condition ($sysCheck -match 'PID1=tini') 'tini is PID 1 for signal handling and process reaping'
    Assert-Condition ($sysCheck -match 'NO_DOCKER_SOCK=1') 'Host Docker socket is not exposed inside the container'
    Assert-Condition ($sysCheck -match 'SSH_DISABLED_BY_DEFAULT=1') 'OpenSSH Server is disabled by default when SOVERAIGN_SSH_ENABLED is not enabled'
    Assert-Condition ($sysCheck -match 'NO_BWRAP=1') 'Base image omits system bubblewrap per empirical unprivileged container seccomp verification'
    if ($ExpectedArch -ceq 'amd64') {
        Assert-Condition ($sysCheck -match 'ARCH=x86_64') 'Runtime kernel/userland architecture is native x86_64'
    } elseif ($ExpectedArch -ceq 'arm64') {
        Assert-Condition ($sysCheck -match 'ARCH=aarch64') 'Runtime kernel/userland architecture is native aarch64'
    }

    # 6. Administrative autonomy inside the container without interactive prompts + confined capabilities
    $sudoScript = @'
set -e
SUDO_UID="$(sudo -n id -u)"
test "$SUDO_UID" = "0"
sudo -n sh -c 'echo "system-layer-marker" > /etc/soveraign-sudo-smoke'
test "$(cat /etc/soveraign-sudo-smoke)" = "system-layer-marker"
sudo -n apt-get --version | head -n 1
CAP_EFF_HEX="$(sudo -n awk '/^CapEff:/ {print $2}' /proc/self/status)"
echo "CAP_EFF=$CAP_EFF_HEX"
# Verify CAP_SYS_ADMIN (bit 21 = 0x200000) is NOT granted under default Docker confinement
if (( (16#$CAP_EFF_HEX & 0x200000) != 0 )); then
    echo "UNEXPECTED_CAP_SYS_ADMIN" >&2
    exit 1
fi
echo "SUDO_AUTONOMY_CONFINED=OK"
'@ -replace "`r", ''
    $sudoOut = (Invoke-CheckedDocker @('exec', $c1, 'bash', '-lc', $sudoScript)) -join "`n"
    Assert-Condition ($sudoOut -match 'SUDO_AUTONOMY_CONFINED=OK') 'Passwordless in-container sudo succeeds without prompts while Docker capability confinement holds (no CAP_SYS_ADMIN)'

    # 7. Runtime agent identity, global Git identity, and git-visual-commits `git bot` alias
    $idCheck = (Invoke-CheckedDocker @(
        'exec', $c1, 'bash', '-lc',
        'echo "GIT_NAME=$(git config --global --get user.name)"; echo "GIT_EMAIL=$(git config --global --get user.email)"; echo "GIT_BOT=$(git config --global --get alias.bot)"; grep -E "^SOVERAIGN_AGENT_NAME=" "$HOME/.config/soveraign/identity.env"; git config --global alias.st "status -sb"; git config --global pull.rebase true'
    )) -join "`n"
    Assert-Condition ($idCheck -match 'GIT_NAME=Smoke Agent \(Bot\)' -and $idCheck -match 'GIT_EMAIL=smoke-agent@example\.invalid') 'Declarative global Git user.name and user.email configured via environment variables'
    Assert-Condition ($idCheck -match 'GIT_BOT=!git -c user\.name="Smoke Agent \(Bot\)" -c user\.email="smoke-agent@example\.invalid"') 'Declarative global git bot alias configured for git-visual-commits compatibility'
    Assert-Condition ($idCheck -match 'SOVERAIGN_AGENT_NAME=smoke-agent') 'Runtime agent identity metadata persisted to ~/.config/soveraign/identity.env'

    # 8. Primary stack: .NET 10 LTS + .NET 11 STS + PowerShell 7
    $dotnetSdks = (Invoke-CheckedDocker @('exec', $c1, 'dotnet', '--list-sdks')) -join "`n"
    Assert-Condition ($dotnetSdks -match '(?m)^10\.0\.') '.NET 10 LTS SDK is installed'
    Assert-Condition ($dotnetSdks -match '(?m)^11\.0\.') '.NET 11 STS SDK is installed'

    $pwshVer = (Invoke-CheckedDocker @('exec', $c1, 'pwsh', '-NoProfile', '-Command', '$PSVersionTable.PSVersion.ToString()')) -join ''
    Assert-Condition ($pwshVer.Trim() -match '^7\.') "PowerShell 7 is operational ($($pwshVer.Trim()))"

    # 9. Complementary stacks & developer/infrastructure tools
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
/usr/sbin/sshd -V 2>&1 || true
ip -V
ss -V
skills --version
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

    # 9b. Verify initial Codebelt Agentic skills provisioning (complete tree, hidden files, agent-smith, deprecated excluded)
    $skillsInitScript = @'
set -euo pipefail
soveraign-sync-skills status
soveraign-sync-skills verify
test -f "$HOME/.agents/skills/agent-smith/SKILL.md"
test -f "$HOME/.agents/skills/agent-smith/references/core-principles.md"
test -f "$HOME/.agents/skills/dotnet-new-app-slnx/assets/shared/.editorconfig"
test -f "$HOME/.agents/skills/dotnet-new-app-slnx/assets/shared/.github/workflows/ci-pipeline.yml"
test -f "$HOME/.agents/skills/dotnet-segregated-assets/assets/.dockerignore"
test ! -e "$HOME/.agents/skills/skill-creator-agnostic"
# Seed an unrelated operator custom skill to verify preservation across sync/reconcile/replacement
mkdir -p "$HOME/.agents/skills/operator-custom-skill"
printf -- '---\nname: operator-custom-skill\ndescription: Custom test skill\n---\n# Custom\n' > "$HOME/.agents/skills/operator-custom-skill/SKILL.md"
echo "SKILLS_INITIAL_OK"
'@
    $skillsInitOut = (Invoke-ContainerBash -ContainerName $c1 -Script $skillsInitScript) -join "`n"
    Assert-Condition ($skillsInitOut -match 'SKILLS_INITIAL_OK') 'Initial Codebelt Agentic skills installed with agent-smith, hidden dot-files, complete tree integrity, and deprecated skill-creator-agnostic excluded'

    # 10. Post-deployment official runtime installer interface (zero credentials, zero inference)
    $listOut = (Invoke-CheckedDocker @('exec', $c1, 'soveraign-install-runtime', 'list')) -join "`n"
    Assert-Condition (
        $listOut -match '\bcodex\b' -and
        $listOut -match '\bclaude\b' -and
        $listOut -match '\bantigravity\b' -and
        $listOut -match '\bopencode\b' -and
        $listOut -match '\bcopilot\b' -and
        $listOut -match '\bfreebuff\b'
    ) 'soveraign-install-runtime lists all six supported official runtimes'

    # Verify root guard refuses sudo invocation
    $rootGuardOut = & docker exec $c1 sudo -n soveraign-install-runtime codex 2>&1
    Assert-Condition ($LASTEXITCODE -ne 0 -and (($rootGuardOut -join "`n") -match 'Do not run soveraign-install-runtime as root')) 'soveraign-install-runtime refuses execution as root/sudo to protect persistent home ownership'

    $installedRuntimes = @()
    $binMap = @{
        codex       = 'codex'
        claude      = 'claude'
        antigravity = 'agy'
        opencode    = 'opencode'
        copilot     = 'copilot'
        freebuff    = 'freebuff'
    }

    function Test-RuntimeExecutable {
        param(
            [Parameter(Mandatory)][string] $ContainerName,
            [Parameter(Mandatory)][string] $Runtime,
            [Parameter(Mandatory)][string] $Bin,
            [Parameter(Mandatory)][string] $Phase
        )

        $resolved = (Invoke-CheckedDocker @('exec', $ContainerName, 'bash', '-lc', "command -v $Bin")) -join ''
        $resolvedPath = $resolved.Trim()
        Assert-Condition ($resolvedPath.StartsWith('/home/agent/')) "[$Phase] Runtime '$Runtime' executable '$Bin' resolves under persistent /home/agent ($resolvedPath)"

        $verOut = (Invoke-CheckedDocker @('exec', $ContainerName, 'bash', '-lc', "$Bin --version 2>/dev/null")) -join "`n"
        $verLines = @($verOut -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' -and $_ -notmatch '^Download complete!' })
        $verSummary = if ($verLines.Count -gt 0) { $verLines[0] } else { '' }
        Assert-Condition ($verSummary -ne '') "[$Phase] Runtime '$Runtime' ($Bin --version) executes natively without credentials ($verSummary)"

        # Primary operational runtimes: verify documented headless auth/CLI surface (zero credentials, zero inference)
        if ($Runtime -ceq 'codex') {
            $helpOut = (Invoke-CheckedDocker @('exec', $ContainerName, 'bash', '-lc', 'codex login --help')) -join "`n"
            Assert-Condition ($helpOut -match '--device-auth') "[$Phase] Primary runtime 'codex' exposes official --device-auth headless login option"
        }
        elseif ($Runtime -ceq 'claude') {
            $helpOut = (Invoke-CheckedDocker @('exec', $ContainerName, 'bash', '-lc', 'claude auth --help')) -join "`n"
            Assert-Condition ($helpOut -match '\blogin\b' -and $helpOut -match '\bstatus\b') "[$Phase] Primary runtime 'claude' exposes official auth login/status commands"
        }
        elseif ($Runtime -ceq 'antigravity') {
            $helpOut = (Invoke-CheckedDocker @('exec', $ContainerName, 'bash', '-lc', 'agy --help 2>&1 || true')) -join "`n"
            Assert-Condition ($helpOut -match '--print' -and $helpOut -match '\bupdate\b') "[$Phase] Primary runtime 'antigravity' (agy) exposes documented headless/update CLI interface"
        }
    }

    function Test-RuntimeAttribution {
        param(
            [Parameter(Mandatory)][string] $ContainerName,
            [Parameter(Mandatory)][string] $Runtime,
            [Parameter(Mandatory)][string] $Phase
        )

        $verifyScript = switch ($Runtime) {
            'claude' {
                @'
set -e
jq -e '.theme == "dark" and .customFlag == true and .attribution.commit == "" and .attribution.pr == "" and .attribution.sessionUrl == false' "$HOME/.claude/settings.json" >/dev/null
grep -Fq 'Attribute the identity, not the intelligence.' "$HOME/.claude/rules/soveraign-attribution.md"
test "$(cat "$HOME/.claude/CLAUDE.md")" = "# Existing User Claude Notes"
echo "ATTR_OK"
'@
            }
            'copilot' {
                @'
set -e
jq -e '.model == "gpt-5" and .includeCoAuthoredBy == false' "$HOME/.copilot/settings.json" >/dev/null
grep -Fq '# Existing User Copilot Notes' "$HOME/.copilot/copilot-instructions.md"
grep -Fq 'Attribute the identity, not the intelligence.' "$HOME/.copilot/copilot-instructions.md"
test "$(grep -Fxc '<!-- soveraign:identity-first-attribution:start -->' "$HOME/.copilot/copilot-instructions.md")" -eq 1
test "$(grep -Fxc '<!-- soveraign:identity-first-attribution:end -->' "$HOME/.copilot/copilot-instructions.md")" -eq 1
echo "ATTR_OK"
'@
            }
            'codex' {
                @'
set -e
grep -Fq '# Existing User Codex Notes' "$HOME/.codex/AGENTS.md"
grep -Fq 'Attribute the identity, not the intelligence.' "$HOME/.codex/AGENTS.md"
test "$(grep -Fxc '<!-- soveraign:identity-first-attribution:start -->' "$HOME/.codex/AGENTS.md")" -eq 1
test "$(grep -Fxc '<!-- soveraign:identity-first-attribution:end -->' "$HOME/.codex/AGENTS.md")" -eq 1
! grep -Fq 'STALE_ATTRIBUTION_LINE' "$HOME/.codex/AGENTS.md"
echo "ATTR_OK"
'@
            }
            'antigravity' {
                @'
set -e
head -n 5 "$HOME/.gemini/config/rules/soveraign-attribution.md" | grep -Fq 'trigger: always_on'
grep -Fq 'Attribute the identity, not the intelligence.' "$HOME/.gemini/config/rules/soveraign-attribution.md"
test "$(cat "$HOME/.gemini/AGENTS.md")" = "# Existing User Gemini Notes"
echo "ATTR_OK"
'@
            }
            'opencode' {
                @'
set -e
grep -Fq 'Attribute the identity, not the intelligence.' "$HOME/.config/opencode/soveraign-attribution.md"
jq -e --arg p "$HOME/.config/opencode/soveraign-attribution.md" '
    .theme == "dark" and
    (.instructions | index("~/custom-rule.md")) != null and
    ([.instructions[] | select(. == $p)] | length) == 1
' "$HOME/.config/opencode/opencode.json" >/dev/null
echo "ATTR_OK"
'@
            }
            'freebuff' {
                @'
set -e
grep -Fq '# Existing User Freebuff Notes' "$HOME/.AGENTS.md"
grep -Fq 'Attribute the identity, not the intelligence.' "$HOME/.AGENTS.md"
test "$(grep -Fxc '<!-- soveraign:identity-first-attribution:start -->' "$HOME/.AGENTS.md")" -eq 1
test "$(grep -Fxc '<!-- soveraign:identity-first-attribution:end -->' "$HOME/.AGENTS.md")" -eq 1
echo "ATTR_OK"
'@
            }
            default { throw "Unsupported runtime attribution check '$Runtime'." }
        }

        $attrOut = (Invoke-ContainerBash -ContainerName $ContainerName -Script $verifyScript) -join "`n"
        Assert-Condition ($attrOut -match 'ATTR_OK') "[$Phase] Runtime '$Runtime' identity-first attribution config and user-setting preservation verified"
    }

    if (-not $SkipRuntimeInstall -and $RuntimeSmokeTargets.Count -gt 0) {
        # Pre-seed existing user runtime settings and instructions to verify safe, non-destructive merging
        $seedUserConfigScript = @'
set -e
mkdir -p "$HOME/.claude" "$HOME/.copilot" "$HOME/.codex" "$HOME/.gemini" "$HOME/.config/opencode"
printf '{"theme":"dark","customFlag":true}\n' > "$HOME/.claude/settings.json"
printf '# Existing User Claude Notes\n' > "$HOME/.claude/CLAUDE.md"
printf '{"model":"gpt-5"}\n' > "$HOME/.copilot/settings.json"
printf '# Existing User Copilot Notes\n' > "$HOME/.copilot/copilot-instructions.md"
printf '# Existing User Codex Notes\n' > "$HOME/.codex/AGENTS.md"
printf '# Existing User Gemini Notes\n' > "$HOME/.gemini/AGENTS.md"
printf '{"theme":"dark","instructions":["~/custom-rule.md"]}\n' > "$HOME/.config/opencode/opencode.json"
printf '# Existing User Freebuff Notes\n' > "$HOME/.AGENTS.md"
echo "SEEDED=OK"
'@
        $seedOut = (Invoke-ContainerBash -ContainerName $c1 -Script $seedUserConfigScript) -join "`n"
        Assert-Condition ($seedOut -match 'SEEDED=OK') 'Pre-seeded user runtime settings and instruction files before runtime provisioning'

        foreach ($rt in $RuntimeSmokeTargets) {
            if (-not $binMap.ContainsKey($rt)) {
                throw "Unsupported runtime smoke target '$rt'."
            }
            $bin = $binMap[$rt]
            $installOut = (Invoke-CheckedDocker @('exec', $c1, 'soveraign-install-runtime', $rt)) -join "`n"
            Assert-Condition ($installOut -match "Verified '$rt': /home/agent/") "Official runtime '$rt' installed into persistent /home/agent and resolved cleanly"

            Test-RuntimeExecutable -ContainerName $c1 -Runtime $rt -Bin $bin -Phase 'initial'
            Test-RuntimeAttribution -ContainerName $c1 -Runtime $rt -Phase 'initial'

            # For codex, inject a stale line inside the managed block to verify safe reconciliation on update
            if ($rt -ceq 'codex') {
                $staleScript = @'
set -e
sed -i 's/Attribute the identity, not the intelligence\./STALE_ATTRIBUTION_LINE/' "$HOME/.codex/AGENTS.md"
grep -Fq 'STALE_ATTRIBUTION_LINE' "$HOME/.codex/AGENTS.md"
'@
                $null = Invoke-ContainerBash -ContainerName $c1 -Script $staleScript
            }

            # Verify independent update works cleanly, reconciles attribution, and remains idempotent
            $updateOut = (Invoke-CheckedDocker @('exec', $c1, 'soveraign-install-runtime', 'update', $rt)) -join "`n"
            Assert-Condition ($updateOut -match "Verified '$rt': /home/agent/") "Official runtime '$rt' updates cleanly via soveraign-install-runtime update"

            Test-RuntimeAttribution -ContainerName $c1 -Runtime $rt -Phase 'post-update'

            $installedRuntimes += [pscustomobject]@{ Runtime = $rt; Bin = $bin }
        }

        # Confirm Codebelt skills were reconciled to every installed runtime with identical canonical revision
        $reconcileCheck = (Invoke-CheckedDocker @('exec', $c1, 'soveraign-sync-skills', 'verify')) -join "`n"
        Assert-Condition ($reconcileCheck -match 'Verified \d+ Codebelt-managed skill') 'Codebelt Agentic skills reconciled and verified at identical revision across all installed runtimes'
    }

    # 10b. Verify attribution merge edge cases (explicit overrides, JSONC/malformed fallback, Freebuff ~/.CLAUDE.md priority)
    $edgeCaseScript = @'
set -euo pipefail
source /usr/local/bin/soveraign-install-runtime
TMP_HOME="$(mktemp -d)"
trap 'rm -rf "$TMP_HOME"' EXIT

# 1. Claude explicit boolean attribution:false and partial object override preserved
HOME="$TMP_HOME/c1"
mkdir -p "$HOME/.claude"
printf '{"attribution":false,"theme":"light"}\n' > "$HOME/.claude/settings.json"
configure_runtime_attribution claude >/dev/null
jq -e '.attribution == false and .theme == "light"' "$HOME/.claude/settings.json" >/dev/null

HOME="$TMP_HOME/c2"
mkdir -p "$HOME/.claude"
printf '{"attribution":{"commit":"Custom-Trailer: yes"}}\n' > "$HOME/.claude/settings.json"
configure_runtime_attribution claude >/dev/null
jq -e '.attribution.commit == "Custom-Trailer: yes" and .attribution.pr == "" and .attribution.sessionUrl == false' "$HOME/.claude/settings.json" >/dev/null

# 2. Copilot explicit user override preserved; malformed JSON left untouched
HOME="$TMP_HOME/p1"
mkdir -p "$HOME/.copilot"
printf '{"includeCoAuthoredBy":true}\n' > "$HOME/.copilot/settings.json"
configure_runtime_attribution copilot >/dev/null
jq -e '.includeCoAuthoredBy == true' "$HOME/.copilot/settings.json" >/dev/null

HOME="$TMP_HOME/p2"
mkdir -p "$HOME/.copilot"
printf '{ not valid json\n' > "$HOME/.copilot/settings.json"
configure_runtime_attribution copilot >/dev/null 2>&1
test "$(cat "$HOME/.copilot/settings.json")" = "{ not valid json"
grep -Fq 'Attribute the identity, not the intelligence.' "$HOME/.copilot/copilot-instructions.md"

# 3. OpenCode JSONC (with comments) left untouched and falls back cleanly to AGENTS.md
HOME="$TMP_HOME/o1"
mkdir -p "$HOME/.config/opencode"
printf '// jsonc comment\n{"theme":"dark"}\n' > "$HOME/.config/opencode/opencode.json"
configure_runtime_attribution opencode >/dev/null 2>&1
grep -Fq '// jsonc comment' "$HOME/.config/opencode/opencode.json"
grep -Fq 'Attribute the identity, not the intelligence.' "$HOME/.config/opencode/AGENTS.md"

# 4. Freebuff reuses existing ~/.CLAUDE.md when ~/.AGENTS.md is absent (no shadowing)
HOME="$TMP_HOME/f1"
mkdir -p "$HOME"
printf '# Existing Home Claude\n' > "$HOME/.CLAUDE.md"
configure_runtime_attribution freebuff >/dev/null
test ! -e "$HOME/.AGENTS.md"
grep -Fq '# Existing Home Claude' "$HOME/.CLAUDE.md"
grep -Fq 'Attribute the identity, not the intelligence.' "$HOME/.CLAUDE.md"

# 5. Repeated invocation is strictly idempotent (byte-identical)
configure_runtime_attribution freebuff >/dev/null
test "$(grep -Fxc '<!-- soveraign:identity-first-attribution:start -->' "$HOME/.CLAUDE.md")" -eq 1
test "$(grep -Fxc '<!-- soveraign:identity-first-attribution:end -->' "$HOME/.CLAUDE.md")" -eq 1

echo "EDGE_CASES_OK"
'@
    $edgeOut = (Invoke-ContainerBash -ContainerName $c1 -Script $edgeCaseScript) -join "`n"
    Assert-Condition ($edgeOut -match 'EDGE_CASES_OK') 'Attribution provisioning preserves explicit user overrides, handles JSONC/invalid JSON safely, avoids Freebuff ~/.CLAUDE.md shadowing, and is idempotent'

    # 10c. Verify ordinary `git commit` AND `git bot commit`, git-visual-commits compatibility, DCO/co-authorship, and repo hooks
    $gitHookScript = @'
set -euo pipefail
# Soveraign must never set a mandatory global core.hooksPath
if git config --global --get core.hooksPath >/dev/null 2>&1; then
    echo "UNEXPECTED_GLOBAL_HOOKS_PATH" >&2
    exit 1
fi

# Verify git-visual-commits prerequisite lookup (`git config --global --get alias.bot`)
test "$(git config --global --get user.name)" = "Smoke Agent (Bot)"
test "$(git config --global --get user.email)" = "smoke-agent@example.invalid"
test "$(git config --global --get alias.bot)" = '!git -c user.name="Smoke Agent (Bot)" -c user.email="smoke-agent@example.invalid"'

REPO_DIR="/workspace/git-attribution-smoke"
rm -rf "$REPO_DIR"
git init "$REPO_DIR" >/dev/null
cd "$REPO_DIR"

cat > .git/hooks/commit-msg <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "HOOK_EXECUTED" >> .git/hook-smoke.log
grep -q '^Signed-off-by: ' "$1"
EOF
chmod +x .git/hooks/commit-msg

# 1. Ordinary git commit
echo "hello" > sample.txt
git add sample.txt
git commit -s -m "test identity-first attribution" -m "Co-authored-by: Human Collaborator <human@example.invalid>" >/dev/null

AUTHOR="$(git log -1 --format='%an <%ae>')"
COMMITTER="$(git log -1 --format='%cn <%ce>')"
BODY="$(git log -1 --format='%B')"

test "$AUTHOR" = "Smoke Agent (Bot) <smoke-agent@example.invalid>"
test "$COMMITTER" = "Smoke Agent (Bot) <smoke-agent@example.invalid>"
printf '%s\n' "$BODY" | grep -Fq 'Signed-off-by: Smoke Agent (Bot) <smoke-agent@example.invalid>'
printf '%s\n' "$BODY" | grep -Fq 'Co-authored-by: Human Collaborator <human@example.invalid>'
grep -Fq 'HOOK_EXECUTED' .git/hook-smoke.log

# 2. git bot commit (git-visual-commits workflow)
SUBJECT='✨ verify declarative git bot commit'
if [ -f "$HOME/.agents/skills/git-visual-commits/scripts/validate-commit-subject.ps1" ]; then
    pwsh -NoProfile -File "$HOME/.agents/skills/git-visual-commits/scripts/validate-commit-subject.ps1" -Subject "$SUBJECT" >/dev/null
fi
echo "hello-bot" > bot-sample.txt
git add bot-sample.txt
git bot commit -s -m "$SUBJECT" -m "Verify git bot alias commits with the declared digital colleague identity." >/dev/null

BOT_AUTHOR="$(git log -1 --format='%an <%ae>')"
BOT_COMMITTER="$(git log -1 --format='%cn <%ce>')"
BOT_SUBJECT="$(git log -1 --format='%s')"
test "$BOT_AUTHOR" = "Smoke Agent (Bot) <smoke-agent@example.invalid>"
test "$BOT_COMMITTER" = "Smoke Agent (Bot) <smoke-agent@example.invalid>"
test "$BOT_SUBJECT" = "$SUBJECT"

rm -rf "$REPO_DIR"
echo "GIT_ATTRIBUTION_AND_HOOKS_OK"
'@
    $gitHookOut = (Invoke-ContainerBash -ContainerName $c1 -Script $gitHookScript) -join "`n"
    Assert-Condition ($gitHookOut -match 'GIT_ATTRIBUTION_AND_HOOKS_OK') 'Both ordinary git commit and git bot commit (git-visual-commits) attribute author/committer accurately while preserving DCO sign-off, legitimate co-authorship, and repo hooks'

    # 10d. Verify declarative Git identity reconciliation, legacy v0.1.0 migration, unrelated setting preservation, and conflict detection
    $null = Invoke-CheckedDocker @('volume', 'create', $gitTestVol)

    # 10d-1. Incomplete pair fails fast
    $incOut = & docker run --rm -e 'SOVERAIGN_GIT_USER_NAME=Only Name' -e 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false' $ImageTag true 2>&1
    Assert-Condition ($LASTEXITCODE -ne 0 -and (($incOut -join "`n") -match 'Incomplete declarative Git identity')) 'Incomplete declarative Git identity (name without email) fails fast with clear error'

    # 10d-2. Conflicting GIT_AUTHOR_NAME env var fails fast
    $envConflictOut = & docker run --rm -e 'SOVERAIGN_GIT_USER_NAME=Synth One (Bot)' -e 'SOVERAIGN_GIT_USER_EMAIL=synth1@example.invalid' -e 'GIT_AUTHOR_NAME=Human Override' -e 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false' $ImageTag true 2>&1
    Assert-Condition ($LASTEXITCODE -ne 0 -and (($envConflictOut -join "`n") -match 'Conflicting Git identity: GIT_AUTHOR_NAME')) 'Conflicting GIT_AUTHOR_NAME environment override is detected and rejected'

    # 10d-3. Legacy v0.1.0 include.path migrates cleanly while preserving unrelated aliases and custom includes
    $seedLegacyGit = @'
set -euo pipefail
mkdir -p "$HOME/.config/soveraign"
git config --file "$HOME/.config/soveraign/gitconfig" user.name "Legacy Synth (Bot)"
git config --file "$HOME/.config/soveraign/gitconfig" user.email "legacy@example.invalid"
git config --file "$HOME/.gitconfig.custom" alias.co checkout
git config --file "$HOME/.gitconfig" --add include.path "$HOME/.config/soveraign/gitconfig"
git config --file "$HOME/.gitconfig" --add include.path "$HOME/.gitconfig.custom"
git config --file "$HOME/.gitconfig" alias.lg "log --oneline"
git config --file "$HOME/.gitconfig" core.editor nvim
'@ -replace "`r", ''
    $null = Invoke-CheckedDocker @('run', '--rm', '-v', "${gitTestVol}:/home/agent", '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false', $ImageTag, 'bash', '-lc', $seedLegacyGit)

    $migScript = @'
set -euo pipefail
test "$(git config --global --get user.name)" = "Updated Synth (Bot)"
test "$(git config --global --get user.email)" = "updated@example.invalid"
test "$(git config --global --get alias.bot)" = '!git -c user.name="Updated Synth (Bot)" -c user.email="updated@example.invalid"'
test "$(git config --global --get alias.lg)" = "log --oneline"
test "$(git config --global --get core.editor)" = "nvim"
test "$(git config --get alias.co)" = "checkout"
test ! -e "$HOME/.config/soveraign/gitconfig"
echo MIG_OK
'@ -replace "`r", ''
    $migCheck = (Invoke-CheckedDocker @(
        'run', '--rm',
        '-v', "${gitTestVol}:/home/agent",
        '-e', 'SOVERAIGN_GIT_USER_NAME=Updated Synth (Bot)',
        '-e', 'SOVERAIGN_GIT_USER_EMAIL=updated@example.invalid',
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false',
        $ImageTag, 'bash', '-lc', $migScript
    )) -join "`n"
    Assert-Condition ($migCheck -match 'MIG_OK') 'Legacy v0.1.0 include.path migrates cleanly to ~/.gitconfig + alias.bot while preserving unrelated aliases, settings, and custom includes'

    # 10d-4. Intentional declarative identity update reconciles idempotently
    $reconcileScript = @'
set -euo pipefail
test "$(git config --global --get user.name)" = "Renamed Synth (Bot)"
test "$(git config --global --get alias.bot)" = '!git -c user.name="Renamed Synth (Bot)" -c user.email="renamed@example.invalid"'
test "$(git config --global --get alias.lg)" = "log --oneline"
echo RECONCILE_OK
'@ -replace "`r", ''
    $reconcileCheck = (Invoke-CheckedDocker @(
        'run', '--rm',
        '-v', "${gitTestVol}:/home/agent",
        '-e', 'SOVERAIGN_GIT_USER_NAME=Renamed Synth (Bot)',
        '-e', 'SOVERAIGN_GIT_USER_EMAIL=renamed@example.invalid',
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false',
        $ImageTag, 'bash', '-lc', $reconcileScript
    )) -join "`n"
    Assert-Condition ($reconcileCheck -match 'RECONCILE_OK') 'Intentional declarative Git identity updates reconcile cleanly without disturbing unrelated Git configuration'

    # 10d-5. Unmanaged conflicting ~/.gitconfig entry fails fast instead of silently misattributing commits
    $null = Invoke-CheckedDocker @('run', '--rm', '-v', "${gitTestVol}:/home/agent", '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false', $ImageTag, 'git', 'config', '--global', 'user.name', 'Human Operator')
    $cfgConflictOut = & docker run --rm -v "${gitTestVol}:/home/agent" -e 'SOVERAIGN_GIT_USER_NAME=Renamed Synth (Bot)' -e 'SOVERAIGN_GIT_USER_EMAIL=renamed@example.invalid' -e 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false' $ImageTag true 2>&1
    Assert-Condition ($LASTEXITCODE -ne 0 -and (($cfgConflictOut -join "`n") -match 'Conflicting global Git identity')) 'Unmanaged conflicting ~/.gitconfig user.name is detected and reported instead of silently misattributing commits'

    # 10d-6. Conflicting custom include.path overriding user.name fails fast
    $null = Invoke-CheckedDocker @('run', '--rm', '-v', "${gitTestVol}:/home/agent", '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false', $ImageTag, 'bash', '-lc', 'git config --global user.name "Renamed Synth (Bot)" && git config --file "$HOME/.gitconfig.custom" user.name "Shadowed Human"')
    $incConflictOut = & docker run --rm -v "${gitTestVol}:/home/agent" -e 'SOVERAIGN_GIT_USER_NAME=Renamed Synth (Bot)' -e 'SOVERAIGN_GIT_USER_EMAIL=renamed@example.invalid' -e 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false' $ImageTag true 2>&1
    Assert-Condition ($LASTEXITCODE -ne 0 -and (($incConflictOut -join "`n") -match 'Conflicting effective Git identity')) 'Conflicting custom include.path identity override is detected and reported'

    # 11. tmux session persistence across client disconnection
    $null = Invoke-CheckedDocker @('exec', $c1, 'tmux', 'new-session', '-d', '-s', 'soveraign-test', 'sleep 300')
    $tmuxSessions = (Invoke-CheckedDocker @('exec', $c1, 'tmux', 'list-sessions', '-F', '#{session_name}')) -join "`n"
    Assert-Condition ($tmuxSessions -match '(?m)^soveraign-test$') 'tmux session survives client detachment and docker exec reconnection'
    $null = Invoke-CheckedDocker @('exec', $c1, 'tmux', 'kill-session', '-t', 'soveraign-test')

    # 12. Representative .NET 10 + .NET 11 native build and execution
    $null = Invoke-CheckedDocker @('cp', $fixtureDir, "${c1}:/tmp/dotnet-smoke")
    $dotnetRunOut = (Invoke-CheckedDocker @(
        'exec', $c1, 'bash', '-lc',
        'set -e; cp -r /tmp/dotnet-smoke /workspace/dotnet-smoke; cd /workspace/dotnet-smoke; dotnet build -c Release --nologo; dotnet run -c Release --no-build --framework net10.0; dotnet run -c Release --no-build --framework net11.0'
    )) -join "`n"
    Assert-Condition ($dotnetRunOut -match 'SMOKE_OK\|net10\.0' -and $dotnetRunOut -match 'SMOKE_OK\|net11\.0') 'Representative .NET 10 and .NET 11 project builds and executes natively'

    # 13. Host-controlled lifecycle operations (pause/unpause, stop/start preserve container writable layer)
    $null = Invoke-CheckedDocker @('pause', $c1)
    $pausedState = (Invoke-CheckedDocker @('inspect', '--format', '{{.State.Paused}}', $c1) | Select-Object -Last 1).ToString().Trim()
    Assert-Condition ($pausedState -ceq 'true') 'Host-controlled docker pause freezes the container instance'

    $null = Invoke-CheckedDocker @('unpause', $c1)
    $unpausedState = (Invoke-CheckedDocker @('inspect', '--format', '{{.State.Paused}}', $c1) | Select-Object -Last 1).ToString().Trim()
    Assert-Condition ($unpausedState -ceq 'false') 'Host-controlled docker unpause resumes the container instance'

    $null = Invoke-CheckedDocker @('stop', '-t', '5', $c1)
    $null = Invoke-CheckedDocker @('start', $c1)
    Start-Sleep -Seconds 2
    $restartLayerCheck = (Invoke-CheckedDocker @('exec', $c1, 'cat', '/etc/soveraign-sudo-smoke')) -join "`n"
    Assert-Condition ($restartLayerCheck.Trim() -ceq 'system-layer-marker') 'Ordinary container stop/start preserves container writable-layer modifications'

    # 14. Persistent state & installed runtimes survive container replacement while system layer resets cleanly
    $null = Invoke-CheckedDocker @(
        'exec', $c1, 'bash', '-lc',
        'echo "persisted-home-state" > "$HOME/.agent/marker.txt"; echo "# user-custom-marker" >> "$HOME/.bashrc"; echo "persisted-work-state" > /workspace/work-marker.txt'
    )
    $null = Invoke-CheckedDocker @('rm', '-f', $c1)

    # Request-observing loopback endpoint: the replacement container shares this probe's network
    # namespace, so every TCP connection attempt to the configured skills repository is recorded.
    $netProbeListener = @'
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 18443))
s.listen(16)
open("/tmp/netprobe-ready", "w").close()
while True:
    conn, _ = s.accept()
    with open("/tmp/netprobe-hits.log", "a") as f:
        f.write("hit\n")
    conn.close()
'@ -replace "`r", ''
    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $cNetProbe,
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false',
        $ImageTag, 'python3', '-c', $netProbeListener
    )
    $netProbeReady = $false
    for ($i = 0; $i -lt 30; $i++) {
        $probe = & docker exec $cNetProbe bash -lc 'test -f /tmp/netprobe-ready && echo READY' 2>$null
        if (($probe -join "`n") -match 'READY') { $netProbeReady = $true; break }
        Start-Sleep -Seconds 1
    }
    Assert-Condition $netProbeReady 'Request-observing loopback skills endpoint is listening for the replacement container'

    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $c2,
        '--network', "container:$cNetProbe",
        '-e', 'SOVERAIGN_AGENT_NAME=smoke-agent-v2',
        '-e', 'SOVERAIGN_SKILLS_REPO=http://127.0.0.1:18443/observed-on-ordinary-startup.git',
        '-v', "${homeVol}:/home/agent",
        '-v', "${workVol}:/workspace",
        $ImageTag
    )

    # Ready once the entrypoint applied the replacement identity and exec'd the default long-running command.
    $c2Ready = $false
    for ($i = 0; $i -lt 45; $i++) {
        $probe = & docker exec $c2 bash -lc 'grep -q "smoke-agent-v2" "$HOME/.config/soveraign/identity.env" && ! grep -qx "soveraign-entry" /proc/[0-9]*/comm 2>/dev/null && grep -qx "sleep" /proc/[0-9]*/comm 2>/dev/null && echo READY' 2>$null
        if (($probe -join "`n") -match 'READY') { $c2Ready = $true; break }
        Start-Sleep -Seconds 2
    }
    Assert-Condition $c2Ready 'Replacement container completed entrypoint startup on existing persistent volumes'

    $startupHits = (Invoke-CheckedDocker @('exec', $cNetProbe, 'bash', '-lc', 'test ! -e /tmp/netprobe-hits.log || wc -l < /tmp/netprobe-hits.log')) -join ''
    if ([string]::IsNullOrWhiteSpace($startupHits)) { $startupHits = '0' }
    Assert-Condition ($startupHits.Trim() -ceq '0') "Ordinary replacement startup with valid installed skills made zero connections to the configured skills repository (observed $($startupHits.Trim()))"

    # Positive control: the probe observes connections originating from the replacement container.
    $null = & docker exec $c2 bash -lc 'timeout 15 git ls-remote http://127.0.0.1:18443/observed-on-ordinary-startup.git' 2>&1
    $controlHits = (Invoke-CheckedDocker @('exec', $cNetProbe, 'bash', '-lc', 'test ! -e /tmp/netprobe-hits.log || wc -l < /tmp/netprobe-hits.log')) -join ''
    Assert-Condition ((-not [string]::IsNullOrWhiteSpace($controlHits)) -and [int]$controlHits.Trim() -ge 1) 'Network probe positive control records explicit connections from the replacement container'

    $persistScript = @'
set -e
cat "$HOME/.agent/marker.txt"
grep -F "# user-custom-marker" "$HOME/.bashrc"
cat /workspace/work-marker.txt
test ! -e /etc/soveraign-sudo-smoke
test -f "$HOME/.agents/skills/operator-custom-skill/SKILL.md"
test "$(git config --global --get user.name)" = "Smoke Agent (Bot)"
test "$(git config --global --get user.email)" = "smoke-agent@example.invalid"
test "$(git config --global --get alias.bot)" = '!git -c user.name="Smoke Agent (Bot)" -c user.email="smoke-agent@example.invalid"'
test "$(git config --global --get alias.st)" = "status -sb"
test "$(git config --global --get pull.rebase)" = "true"
POST_REPO="$(mktemp -d)"
git -C "$POST_REPO" init >/dev/null
echo post > "$POST_REPO/post.txt"
git -C "$POST_REPO" add post.txt
git -C "$POST_REPO" bot commit -m "✨ post replacement bot commit" >/dev/null
test "$(git -C "$POST_REPO" log -1 --format='%an <%ae>|%cn <%ce>')" = "Smoke Agent (Bot) <smoke-agent@example.invalid>|Smoke Agent (Bot) <smoke-agent@example.invalid>"
rm -rf "$POST_REPO"
soveraign-sync-skills verify
echo "SYSTEM_LAYER_RESET=OK"
'@ -replace "`r", ''
    $persistOut = (Invoke-CheckedDocker @('exec', $c2, 'bash', '-lc', $persistScript)) -join "`n"
    Assert-Condition (
        $persistOut -match 'persisted-home-state' -and
        $persistOut -match '# user-custom-marker' -and
        $persistOut -match 'persisted-work-state' -and
        $persistOut -match 'SYSTEM_LAYER_RESET=OK' -and
        $persistOut -match 'Verified \d+ Codebelt-managed skill'
    ) 'Persistent home, user customizations, Git identity + git bot alias + unrelated Git config, custom skills, Codebelt skills (zero startup GitHub contact), and workspace survive container replacement while system layer resets cleanly'

    foreach ($entry in $installedRuntimes) {
        Test-RuntimeExecutable -ContainerName $c2 -Runtime $entry.Runtime -Bin $entry.Bin -Phase 'post-replacement'
        Test-RuntimeAttribution -ContainerName $c2 -Runtime $entry.Runtime -Phase 'post-replacement'
    }

    # 14b. Deterministic Codebelt skills refresh, new-skill discovery, failure preservation, active-runtime deferral, and opt-out
    $skillsLifecycleScript = @'
set -euo pipefail
WORK_TMP="$(mktemp -d)"
trap 'rm -rf "$WORK_TMP"' EXIT
UPSTREAM="$WORK_TMP/mock-agentic"
MOCK_HOME="$WORK_TMP/home"
mkdir -p "$UPSTREAM/skills/agent-smith/references" \
         "$UPSTREAM/skills/sample-skill/assets/.github/workflows" \
         "$UPSTREAM/skills/skill-creator-agnostic" \
         "$UPSTREAM/skills/retiring-skill" \
         "$MOCK_HOME"

printf -- '---\nname: agent-smith\ndescription: Core engineering model\n---\n# Agent Smith v1\n' > "$UPSTREAM/skills/agent-smith/SKILL.md"
printf 'core-v1\n' > "$UPSTREAM/skills/agent-smith/references/core.md"
printf -- '---\nname: sample-skill\ndescription: Sample skill\n---\n# Sample v1\n' > "$UPSTREAM/skills/sample-skill/SKILL.md"
printf 'root = true\n' > "$UPSTREAM/skills/sample-skill/assets/.editorconfig"
printf 'name: ci\n' > "$UPSTREAM/skills/sample-skill/assets/.github/workflows/ci.yml"
printf -- '---\nname: skill-creator-agnostic\ndescription: DEPRECATED legacy skill\ndisable-model-invocation: true\n---\n# Deprecated\n' > "$UPSTREAM/skills/skill-creator-agnostic/SKILL.md"
printf -- '---\nname: retiring-skill\ndescription: Active v1 skill\n---\n# Retiring\n' > "$UPSTREAM/skills/retiring-skill/SKILL.md"

git -C "$UPSTREAM" init -b main >/dev/null
git -C "$UPSTREAM" config user.name "Test"
git -C "$UPSTREAM" config user.email "test@example.invalid"
git -C "$UPSTREAM" add -A
git -C "$UPSTREAM" commit -m "v1" >/dev/null
SHA_V1="$(git -C "$UPSTREAM" rev-parse HEAD)"

# 1. Opt-out test
HOME="$WORK_TMP/optout-home" SOVERAIGN_CODEBELT_SKILLS_ENABLED=false SOVERAIGN_SKILLS_REPO="$UPSTREAM" soveraign-sync-skills sync >/dev/null
test ! -f "$WORK_TMP/optout-home/.config/soveraign/skills-state.json"

# 2. Initial sync into clean HOME + verify hidden files & deprecation exclusion
HOME="$MOCK_HOME" SOVERAIGN_SKILLS_REPO="$UPSTREAM" SOVERAIGN_SKILLS_REF=main soveraign-sync-skills sync >/dev/null
HOME="$MOCK_HOME" soveraign-sync-skills verify >/dev/null
test "$(jq -r '.commit' "$MOCK_HOME/.config/soveraign/skills-state.json")" = "$SHA_V1"
test -f "$MOCK_HOME/.agents/skills/sample-skill/assets/.editorconfig"
test -f "$MOCK_HOME/.agents/skills/sample-skill/assets/.github/workflows/ci.yml"
test -f "$MOCK_HOME/.agents/skills/retiring-skill/SKILL.md"
test ! -e "$MOCK_HOME/.agents/skills/skill-creator-agnostic"

# 3. Preserve custom skill + reconcile when new runtime dir appears
mkdir -p "$MOCK_HOME/.agents/skills/my-custom-skill" "$MOCK_HOME/.claude" "$MOCK_HOME/.gemini"
printf -- '---\nname: my-custom-skill\ndescription: User skill\n---\n# Mine\n' > "$MOCK_HOME/.agents/skills/my-custom-skill/SKILL.md"
HOME="$MOCK_HOME" soveraign-sync-skills reconcile >/dev/null
test -L "$MOCK_HOME/.claude/skills/agent-smith"
test -L "$MOCK_HOME/.gemini/config/skills/agent-smith"
HOME="$MOCK_HOME" soveraign-sync-skills verify >/dev/null

# 4. Upstream v2: update existing skill, add brand-new skill, deprecate retiring-skill
printf '# Agent Smith v2\n' >> "$UPSTREAM/skills/agent-smith/SKILL.md"
mkdir -p "$UPSTREAM/skills/brand-new-skill/scripts"
printf -- '---\nname: brand-new-skill\ndescription: Newly introduced maintained skill\n---\n# New\n' > "$UPSTREAM/skills/brand-new-skill/SKILL.md"
printf 'echo ok\n' > "$UPSTREAM/skills/brand-new-skill/scripts/run.sh"
printf -- '---\nname: retiring-skill\ndescription: DEPRECATED skill\ndisable-model-invocation: true\n---\n# Deprecated\n' > "$UPSTREAM/skills/retiring-skill/SKILL.md"
git -C "$UPSTREAM" add -A
git -C "$UPSTREAM" commit -m "v2" >/dev/null
SHA_V2="$(git -C "$UPSTREAM" rev-parse HEAD)"

HOME="$MOCK_HOME" SOVERAIGN_SKILLS_REPO="$UPSTREAM" SOVERAIGN_SKILLS_REF=main soveraign-sync-skills refresh >/dev/null
HOME="$MOCK_HOME" soveraign-sync-skills verify >/dev/null
test "$(jq -r '.commit' "$MOCK_HOME/.config/soveraign/skills-state.json")" = "$SHA_V2"
grep -Fq '# Agent Smith v2' "$MOCK_HOME/.agents/skills/agent-smith/SKILL.md"
test -f "$MOCK_HOME/.agents/skills/brand-new-skill/scripts/run.sh"
test -L "$MOCK_HOME/.claude/skills/brand-new-skill"
test ! -e "$MOCK_HOME/.agents/skills/retiring-skill"
test ! -e "$MOCK_HOME/.claude/skills/retiring-skill"
test -f "$MOCK_HOME/.agents/skills/my-custom-skill/SKILL.md"

# 5. Failed refresh preserves last known-good installation
if HOME="$MOCK_HOME" SOVERAIGN_SKILLS_REPO="$WORK_TMP/nonexistent-repo" SOVERAIGN_SKILLS_MAX_RETRIES=0 soveraign-sync-skills refresh >/dev/null 2>&1; then
    echo "UNEXPECTED_REFRESH_SUCCESS" >&2
    exit 1
fi
test "$(jq -r '.lastStatus' "$MOCK_HOME/.config/soveraign/skills-state.json")" = "failed"
test "$(jq -r '.commit' "$MOCK_HOME/.config/soveraign/skills-state.json")" = "$SHA_V2"
HOME="$MOCK_HOME" soveraign-sync-skills verify >/dev/null

# 6. Stale automatic refresh defers while a supported AI runtime process is active
printf '# Agent Smith v3\n' >> "$UPSTREAM/skills/agent-smith/SKILL.md"
git -C "$UPSTREAM" add -A
git -C "$UPSTREAM" commit -m "v3" >/dev/null
SHA_V3="$(git -C "$UPSTREAM" rev-parse HEAD)"
STATE_JSON="$MOCK_HOME/.config/soveraign/skills-state.json"
jq '.lastCheckedEpoch = 0 | .lastAttemptedEpoch = 0' "$STATE_JSON" > "$STATE_JSON.tmp" && mv "$STATE_JSON.tmp" "$STATE_JSON"
RUNTIME_BIN_DIR="$WORK_TMP/runtime-bin"
mkdir -p "$RUNTIME_BIN_DIR"
cp "$(command -v bash)" "$RUNTIME_BIN_DIR/claude"
"$RUNTIME_BIN_DIR/claude" -c 'sleep 300; :' &
RUNTIME_PID=$!
trap 'kill "$RUNTIME_PID" 2>/dev/null || true; rm -rf "$WORK_TMP"' EXIT
for _ in $(seq 1 50); do
    [ "$(cat "/proc/$RUNTIME_PID/comm" 2>/dev/null)" = "claude" ] && break
    sleep 0.1
done
test "$(cat "/proc/$RUNTIME_PID/comm")" = "claude"
HOME="$MOCK_HOME" SOVERAIGN_SKILLS_REPO="$UPSTREAM" SOVERAIGN_SKILLS_REF=main SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS=60 soveraign-sync-skills sync --if-stale >/dev/null
test "$(jq -r '.lastStatus' "$STATE_JSON")" = "deferred-active-runtime"
test "$(jq -r '.commit' "$STATE_JSON")" = "$SHA_V2"
test "$(jq -r '.lastAttemptedEpoch' "$STATE_JSON")" -gt 0
if grep -Fq '# Agent Smith v3' "$MOCK_HOME/.agents/skills/agent-smith/SKILL.md"; then
    echo "UNEXPECTED_REFRESH_DURING_ACTIVE_RUNTIME" >&2
    exit 1
fi
HOME="$MOCK_HOME" soveraign-sync-skills verify >/dev/null

# 6b. A deferral advances the interval gate: further shells within the interval do not
# lock, scan processes, or rewrite state (an atomic rewrite would replace the inode).
DEFERRED_INODE="$(stat -c %i "$STATE_JSON")"
HOME="$MOCK_HOME" SOVERAIGN_SKILLS_REPO="$UPSTREAM" SOVERAIGN_SKILLS_REF=main SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS=60 soveraign-sync-skills sync --if-stale >/dev/null
test "$(stat -c %i "$STATE_JSON")" = "$DEFERRED_INODE"

# 7. Once the runtime exits and the interval has elapsed, the same stale automatic refresh proceeds
kill "$RUNTIME_PID"
wait "$RUNTIME_PID" 2>/dev/null || true
jq '.lastCheckedEpoch = 0 | .lastAttemptedEpoch = 0' "$STATE_JSON" > "$STATE_JSON.tmp" && mv "$STATE_JSON.tmp" "$STATE_JSON"
HOME="$MOCK_HOME" SOVERAIGN_SKILLS_REPO="$UPSTREAM" SOVERAIGN_SKILLS_REF=main SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS=60 soveraign-sync-skills sync --if-stale >/dev/null
test "$(jq -r '.commit' "$STATE_JSON")" = "$SHA_V3"
grep -Fq '# Agent Smith v3' "$MOCK_HOME/.agents/skills/agent-smith/SKILL.md"
HOME="$MOCK_HOME" soveraign-sync-skills verify >/dev/null

# 8. Unmanaged canonical skill collision and unmanaged runtime symlink are preserved untouched
mkdir -p "$MOCK_HOME/.agents/skills/colliding-skill" "$WORK_TMP/op-rt-skill"
printf -- '---\nname: colliding-skill\ndescription: Operator skill\n---\n# Operator Owned\n' > "$MOCK_HOME/.agents/skills/colliding-skill/SKILL.md"
printf -- '---\nname: op-target\ndescription: Operator target\n---\n# Operator Symlink Target\n' > "$WORK_TMP/op-rt-skill/SKILL.md"
mkdir -p "$UPSTREAM/skills/colliding-skill"
printf -- '---\nname: colliding-skill\ndescription: Upstream colliding skill\n---\n# Upstream Version\n' > "$UPSTREAM/skills/colliding-skill/SKILL.md"
git -C "$UPSTREAM" add -A
git -C "$UPSTREAM" commit -m "v4-collision" >/dev/null
SHA_V4="$(git -C "$UPSTREAM" rev-parse HEAD)"

HOME="$MOCK_HOME" SOVERAIGN_SKILLS_REPO="$UPSTREAM" SOVERAIGN_SKILLS_REF=main soveraign-sync-skills refresh >/dev/null 2>&1
test "$(jq -r '.commit' "$STATE_JSON")" = "$SHA_V4"
grep -Fq '# Operator Owned' "$MOCK_HOME/.agents/skills/colliding-skill/SKILL.md"
! jq -e '.managedSkills | has("colliding-skill")' "$STATE_JSON" >/dev/null
HOME="$MOCK_HOME" soveraign-sync-skills verify >/dev/null

# Verify unmanaged runtime symlinks (both outside ~/.agents/skills and pointing to another canonical skill) are preserved by reconcile
mkdir -p "$MOCK_HOME/.copilot/skills"
rm -f "$MOCK_HOME/.copilot/skills/brand-new-skill"
ln -s "$WORK_TMP/op-rt-skill" "$MOCK_HOME/.copilot/skills/brand-new-skill"
HOME="$MOCK_HOME" soveraign-sync-skills reconcile >/dev/null 2>&1
test "$(readlink "$MOCK_HOME/.copilot/skills/brand-new-skill")" = "$WORK_TMP/op-rt-skill"
ln -sfn "$MOCK_HOME/.agents/skills/my-custom-skill" "$MOCK_HOME/.copilot/skills/brand-new-skill"
HOME="$MOCK_HOME" soveraign-sync-skills reconcile >/dev/null 2>&1
test "$(readlink "$MOCK_HOME/.copilot/skills/brand-new-skill")" = "$MOCK_HOME/.agents/skills/my-custom-skill"
rm -f "$MOCK_HOME/.copilot/skills/brand-new-skill"
HOME="$MOCK_HOME" soveraign-sync-skills reconcile >/dev/null

# 8b. Runtime-local non-symlink copy of a newly added skill is preserved and skipped without rolling back the catalogue
mkdir -p "$MOCK_HOME/.claude/skills/rt-colliding-skill" "$UPSTREAM/skills/rt-colliding-skill" "$UPSTREAM/skills/rt-peer-skill"
printf -- '---\nname: rt-colliding-skill\ndescription: Operator runtime copy\n---\n# Operator Runtime Copy\n' > "$MOCK_HOME/.claude/skills/rt-colliding-skill/SKILL.md"
printf -- '---\nname: rt-colliding-skill\ndescription: Upstream colliding skill\n---\n# Upstream RT Version\n' > "$UPSTREAM/skills/rt-colliding-skill/SKILL.md"
printf -- '---\nname: rt-peer-skill\ndescription: Peer skill\n---\n# Peer\n' > "$UPSTREAM/skills/rt-peer-skill/SKILL.md"
git -C "$UPSTREAM" add -A
git -C "$UPSTREAM" commit -m "v4b-rt-collision" >/dev/null
SHA_V4B="$(git -C "$UPSTREAM" rev-parse HEAD)"

HOME="$MOCK_HOME" SOVERAIGN_SKILLS_REPO="$UPSTREAM" SOVERAIGN_SKILLS_REF=main soveraign-sync-skills refresh >/dev/null 2>&1
test "$(jq -r '.commit' "$STATE_JSON")" = "$SHA_V4B"
grep -Fq '# Operator Runtime Copy' "$MOCK_HOME/.claude/skills/rt-colliding-skill/SKILL.md"
test ! -e "$MOCK_HOME/.agents/skills/rt-colliding-skill"
! jq -e '.managedSkills | has("rt-colliding-skill")' "$STATE_JSON" >/dev/null
test -f "$MOCK_HOME/.agents/skills/rt-peer-skill/SKILL.md"
test -L "$MOCK_HOME/.claude/skills/rt-peer-skill"
HOME="$MOCK_HOME" soveraign-sync-skills verify >/dev/null

# 9. Post-commit verification failure (e.g., runtime-local non-symlink copy diverging on upstream update)
#    emits diagnostic detail and rolls back canonical skills, state file, and runtime links to last known-good revision
rm -f "$MOCK_HOME/.claude/skills/sample-skill"
cp -a "$MOCK_HOME/.agents/skills/sample-skill" "$MOCK_HOME/.claude/skills/sample-skill"
HOME="$MOCK_HOME" soveraign-sync-skills verify >/dev/null

printf '# Sample v5\n' >> "$UPSTREAM/skills/sample-skill/SKILL.md"
mkdir -p "$UPSTREAM/skills/rolled-back-skill"
printf -- '---\nname: rolled-back-skill\ndescription: Should roll back\n---\n# Rolled Back\n' > "$UPSTREAM/skills/rolled-back-skill/SKILL.md"
git -C "$UPSTREAM" add -A
git -C "$UPSTREAM" commit -m "v5-verify-rollback" >/dev/null

ROLLBACK_ERR="$WORK_TMP/rollback.err"
if HOME="$MOCK_HOME" SOVERAIGN_SKILLS_REPO="$UPSTREAM" SOVERAIGN_SKILLS_REF=main soveraign-sync-skills refresh >/dev/null 2>"$ROLLBACK_ERR"; then
    echo "UNEXPECTED_VERIFY_ROLLBACK_SUCCESS" >&2
    exit 1
fi
grep -Fq 'VERIFY FAILED:' "$ROLLBACK_ERR"
test "$(jq -r '.commit' "$STATE_JSON")" = "$SHA_V4B"
test "$(jq -r '.lastStatus' "$STATE_JSON")" = "failed"
! grep -Fq '# Sample v5' "$MOCK_HOME/.agents/skills/sample-skill/SKILL.md"
test ! -e "$MOCK_HOME/.agents/skills/rolled-back-skill"
test ! -e "$MOCK_HOME/.claude/skills/rolled-back-skill"
HOME="$MOCK_HOME" soveraign-sync-skills verify >/dev/null
rm -rf "$MOCK_HOME/.claude/skills/sample-skill"
HOME="$MOCK_HOME" soveraign-sync-skills reconcile >/dev/null

# 10. Offline --initial reconciles a newly installed runtime without contacting upstream,
#     propagates reconciliation failure, and distinguishes lock contention (exit 75) from success
rm -rf "$MOCK_HOME/.config/opencode/skills"
mkdir -p "$MOCK_HOME/.config/opencode"
HOME="$MOCK_HOME" SOVERAIGN_SKILLS_REPO="$WORK_TMP/unreachable-offline-repo" SOVERAIGN_SKILLS_MAX_RETRIES=0 soveraign-sync-skills sync --initial >/dev/null
test -L "$MOCK_HOME/.config/opencode/skills/agent-smith"
HOME="$MOCK_HOME" soveraign-sync-skills verify >/dev/null

# 10b. Lock contention on --offline-only --non-blocking returns exit code 75 (not 0)
LOCK_RC=0
flock "$MOCK_HOME/.config/soveraign/skills.lock" bash -c 'HOME="$1" soveraign-sync-skills sync --initial --offline-only --non-blocking >/dev/null 2>&1' _ "$MOCK_HOME" || LOCK_RC=$?
test "$LOCK_RC" -eq 75

# 10c. Offline --initial propagates reconciliation failure instead of reporting success
rm -rf "$MOCK_HOME/.config/opencode/skills"
touch "$MOCK_HOME/.config/opencode/skills"
if HOME="$MOCK_HOME" soveraign-sync-skills sync --initial --offline-only >/dev/null 2>&1; then
    echo "UNEXPECTED_OFFLINE_RECONCILE_SUCCESS" >&2
    exit 1
fi
rm -f "$MOCK_HOME/.config/opencode/skills"
HOME="$MOCK_HOME" soveraign-sync-skills sync --initial --offline-only >/dev/null
test -L "$MOCK_HOME/.config/opencode/skills/agent-smith"
HOME="$MOCK_HOME" soveraign-sync-skills verify >/dev/null

# 11. Pre-existing v0.1.0 skills CLI install (.skill-lock.json + relative runtime symlinks)
#     is adopted cleanly on first v0.1.1 sync while third-party skills, traversal keys,
#     differently-cased HTTP(S) repo paths, and extra runtime dirs stay untouched
PILOT_HOME="$WORK_TMP/pilot-home"
mkdir -p "$PILOT_HOME/.agents/skills/agent-smith" \
         "$PILOT_HOME/.agents/skills/sample-skill" \
         "$PILOT_HOME/.agents/skills/find-skills" \
         "$PILOT_HOME/.claude/skills/synced" \
         "$PILOT_HOME/.gemini/config/skills" \
         "$PILOT_HOME/.ssh"
printf 'keep-ssh\n' > "$PILOT_HOME/.ssh/keep-me"
printf -- '---\nname: agent-smith\ndescription: Legacy v0.1.0 pilot copy\n---\n# Legacy Agent Smith\n' > "$PILOT_HOME/.agents/skills/agent-smith/SKILL.md"
printf -- '---\nname: sample-skill\ndescription: Legacy v0.1.0 pilot copy\n---\n# Legacy Sample\n' > "$PILOT_HOME/.agents/skills/sample-skill/SKILL.md"
printf -- '---\nname: find-skills\ndescription: Third-party skill\n---\n# Find Skills\n' > "$PILOT_HOME/.agents/skills/find-skills/SKILL.md"
printf 'synced-runtime-file\n' > "$PILOT_HOME/.claude/skills/synced/marker.txt"
ln -s "../../.agents/skills/agent-smith" "$PILOT_HOME/.claude/skills/agent-smith"
ln -s "../../.agents/skills/sample-skill" "$PILOT_HOME/.claude/skills/sample-skill"
ln -s "../../.agents/skills/find-skills" "$PILOT_HOME/.claude/skills/find-skills"
ln -s "../../../.agents/skills/agent-smith" "$PILOT_HOME/.gemini/config/skills/agent-smith"
jq -n --arg repo "$UPSTREAM" '{
    version: 3,
    skills: {
        "agent-smith": { source: "local/mock", sourceType: "git", sourceUrl: $repo },
        "sample-skill": { source: "local/mock", sourceType: "git", sourceUrl: $repo },
        "../../.ssh": { source: "local/mock", sourceType: "git", sourceUrl: $repo },
        "case-lower": { source: "other", sourceType: "git", sourceUrl: "https://git.example.com/org/repo.git" },
        "case-exact": { source: "other", sourceType: "git", sourceUrl: "HTTPS://Git.Example.COM/Org/Repo.git/" },
        "find-skills": { source: "vercel-labs/skills", sourceType: "github", sourceUrl: "https://github.com/vercel-labs/skills.git" }
    }
}' > "$PILOT_HOME/.agents/.skill-lock.json"

# Verify URL normalization preserves HTTP(S) path case while lowercasing scheme/host and rejecting traversal keys
ADOPTED_CASE="$(HOME="$PILOT_HOME" bash -c 'source /usr/local/bin/soveraign-sync-skills; read_adoptable_lockfile_skills "https://git.example.com/Org/Repo"')"
test "$ADOPTED_CASE" = "case-exact"

HOME="$PILOT_HOME" SOVERAIGN_SKILLS_REPO="$UPSTREAM" SOVERAIGN_SKILLS_REF=main soveraign-sync-skills sync --initial >/dev/null
HOME="$PILOT_HOME" soveraign-sync-skills verify >/dev/null
grep -Fq '# Agent Smith v3' "$PILOT_HOME/.agents/skills/agent-smith/SKILL.md"
grep -Fq '# Find Skills' "$PILOT_HOME/.agents/skills/find-skills/SKILL.md"
test "$(cat "$PILOT_HOME/.ssh/keep-me")" = "keep-ssh"
test "$(cat "$PILOT_HOME/.claude/skills/synced/marker.txt")" = "synced-runtime-file"
test -L "$PILOT_HOME/.claude/skills/agent-smith"
test -L "$PILOT_HOME/.gemini/config/skills/agent-smith"

echo "SKILLS_LIFECYCLE_OK"
'@
    $skillsLifeOut = (Invoke-ContainerBash -ContainerName $c2 -Script $skillsLifecycleScript) -join "`n"
    Assert-Condition ($skillsLifeOut -match 'SKILLS_LIFECYCLE_OK') 'Codebelt skills lifecycle verified: opt-out, initial sync, hidden files, runtime reconciliation, upstream updates, new-skill discovery, deprecation pruning, failure preservation, active-runtime deferral of stale automatic refresh, and custom skill safety'

    # 14c. Git clone and git worktree under /workspace/<org>/<repo>
    $worktreeScript = @'
set -euo pipefail
mkdir -p /workspace/example-org
git init --bare /tmp/upstream-smoke.git >/dev/null
git clone /tmp/upstream-smoke.git /workspace/example-org/sample-repo >/dev/null 2>&1
cd /workspace/example-org/sample-repo
echo "v1" > README.md
git add README.md
git commit -m "initial" >/dev/null
git checkout -b feature/worktree-check >/dev/null
git checkout main >/dev/null
git worktree add /workspace/example-org/sample-repo-wt feature/worktree-check >/dev/null
test -f /workspace/example-org/sample-repo-wt/README.md
git worktree remove /workspace/example-org/sample-repo-wt
rm -rf /tmp/upstream-smoke.git
echo "GIT_WORKTREE_OK"
'@
    $wtOut = (Invoke-ContainerBash -ContainerName $c2 -Script $worktreeScript) -join "`n"
    Assert-Condition ($wtOut -match 'GIT_WORKTREE_OK') 'Git clone and worktree workflows operate cleanly under /workspace/<org>/<repo>'

    # 14d. Verify Bash kubernetes/render-manifests.sh and rendered YAML validity with yq
    $null = Invoke-CheckedDocker @('cp', $k8sDir, "${c2}:/tmp/k8s-templates")
    $renderShScript = @'
set -euo pipefail
cp -r /tmp/k8s-templates /tmp/k8s-work
chmod +x /tmp/k8s-work/render-manifests.sh
ssh-keygen -q -t ed25519 -N '' -f /tmp/render-test-key
/tmp/k8s-work/render-manifests.sh \
    --source-dir /tmp/k8s-work \
    --output-dir /tmp/k8s-out-default \
    --namespace soveraign-smoke \
    --instance-name agent-01 \
    --target-arch arm64 \
    --image-version 0.1.1 >/dev/null
yq eval '.' /tmp/k8s-out-default/configmap.yml >/dev/null
yq eval '.' /tmp/k8s-out-default/soveraign.yml >/dev/null
! grep -Eq '^\s*-\s*SYS_CHROOT\b' /tmp/k8s-out-default/soveraign.yml

/tmp/k8s-work/render-manifests.sh \
    --source-dir /tmp/k8s-work \
    --output-dir /tmp/k8s-out-ssh \
    --namespace soveraign-smoke \
    --instance-name agent-ssh \
    --target-arch amd64 \
    --node-name worker-01 \
    --image-version 0.1.1 \
    --agent-display-name 'R&D "Colleague" : 1' \
    --enable-ssh \
    --ssh-authorized-keys-file /tmp/render-test-key.pub \
    --include-local-storage \
    --host-data-root /srv/soveraign/agent-ssh >/dev/null
yq eval '.' /tmp/k8s-out-ssh/configmap.yml >/dev/null
yq eval '.' /tmp/k8s-out-ssh/local-storage.yml >/dev/null
yq eval '.' /tmp/k8s-out-ssh/soveraign.yml >/dev/null
test "$(yq eval '.data.SOVERAIGN_AGENT_DISPLAY_NAME' /tmp/k8s-out-ssh/configmap.yml)" = 'R&D "Colleague" : 1'
grep -Eq '^\s*-\s*SYS_CHROOT\b' /tmp/k8s-out-ssh/soveraign.yml
grep -Eq '^\s*-\s*AUDIT_WRITE\b' /tmp/k8s-out-ssh/soveraign.yml

# Render optional generic Kubernetes Service and Tailscale Kubernetes Service
/tmp/k8s-work/render-manifests.sh \
    --source-dir /tmp/k8s-work \
    --output-dir /tmp/k8s-out-svc \
    --namespace soveraign-smoke \
    --instance-name agent-lb \
    --target-arch amd64 \
    --image-version 0.1.1 \
    --git-user-name 'Agent LB (Bot)' \
    --git-user-email 'agent-lb@example.invalid' \
    --enable-ssh \
    --ssh-port 2222 \
    --ssh-listen-address 0.0.0.0 \
    --ssh-authorized-keys-file /tmp/render-test-key.pub \
    --include-ssh-service \
    --ssh-service-type LoadBalancer \
    --ssh-service-port 22022 >/dev/null
yq eval '.' /tmp/k8s-out-svc/ssh-service.yml >/dev/null
test "$(yq eval '.spec.type' /tmp/k8s-out-svc/ssh-service.yml)" = 'LoadBalancer'
test "$(yq eval '.spec.ports[0].port' /tmp/k8s-out-svc/ssh-service.yml)" = '22022'
test "$(yq eval '.data.SOVERAIGN_SSH_LISTEN_ADDRESS' /tmp/k8s-out-svc/configmap.yml)" = '0.0.0.0'

/tmp/k8s-work/render-manifests.sh \
    --source-dir /tmp/k8s-work \
    --output-dir /tmp/k8s-out-ts \
    --namespace soveraign-smoke \
    --instance-name agent-ts \
    --target-arch arm64 \
    --image-version 0.1.1 \
    --enable-ssh \
    --ssh-listen-address 0.0.0.0 \
    --ssh-authorized-keys-file /tmp/render-test-key.pub \
    --include-tailscale-ssh-service \
    --tailscale-hostname agent-ts-dev \
    --tailscale-tags tag:soveraign-ssh >/dev/null
yq eval '.' /tmp/k8s-out-ts/ssh-service-tailscale.yml >/dev/null
test "$(yq eval '.spec.loadBalancerClass' /tmp/k8s-out-ts/ssh-service-tailscale.yml)" = 'tailscale'
test "$(yq eval '.metadata.annotations."tailscale.com/hostname"' /tmp/k8s-out-ts/ssh-service-tailscale.yml)" = 'agent-ts-dev'
test "$(yq eval '.metadata.annotations."tailscale.com/tags"' /tmp/k8s-out-ts/ssh-service-tailscale.yml)" = 'tag:soveraign-ssh'

# Reject private key input, floating tag, loopback Service, partial Git identity, and conflicting Service flags
! /tmp/k8s-work/render-manifests.sh --source-dir /tmp/k8s-work --output-dir /tmp/k8s-bad1 --ssh-authorized-keys-file /tmp/render-test-key >/dev/null 2>&1
! /tmp/k8s-work/render-manifests.sh --source-dir /tmp/k8s-work --output-dir /tmp/k8s-bad2 --image-version latest >/dev/null 2>&1
! /tmp/k8s-work/render-manifests.sh --source-dir /tmp/k8s-work --output-dir /tmp/k8s-bad3 --enable-ssh --include-ssh-service >/dev/null 2>&1
! /tmp/k8s-work/render-manifests.sh --source-dir /tmp/k8s-work --output-dir /tmp/k8s-bad4 --git-user-name 'Only Name' >/dev/null 2>&1
! /tmp/k8s-work/render-manifests.sh --source-dir /tmp/k8s-work --output-dir /tmp/k8s-bad5 --enable-ssh --ssh-listen-address 0.0.0.0 --include-ssh-service --include-tailscale-ssh-service >/dev/null 2>&1
rm -rf /tmp/k8s-work /tmp/k8s-out-default /tmp/k8s-out-ssh /tmp/k8s-out-svc /tmp/k8s-out-ts /tmp/k8s-bad1 /tmp/k8s-bad2 /tmp/k8s-bad3 /tmp/k8s-bad4 /tmp/k8s-bad5 /tmp/render-test-key /tmp/render-test-key.pub
echo "RENDER_SH_OK"
'@
    $renderShOut = (Invoke-ContainerBash -ContainerName $c2 -Script $renderShScript) -join "`n"
    Assert-Condition ($renderShOut -match 'RENDER_SH_OK') 'Bash kubernetes/render-manifests.sh validates parameters, preserves YAML escaping, parses cleanly with yq, and rejects private keys and floating tags'

    # 14e. Optional Native SSH end-to-end verification (with SYS_CHROOT + AUDIT_WRITE, non-privileged)
    $null = Invoke-CheckedDocker @('volume', 'create', $sshHomeVol)
    $null = Invoke-CheckedDocker @('volume', 'create', $sshWorkVol)
    $keyGenOut = (Invoke-CheckedDocker @('run', '--rm', $ImageTag, 'bash', '-lc', 'ssh-keygen -q -t ed25519 -N "" -f /tmp/k1 && ssh-keygen -q -t ed25519 -N "" -f /tmp/k2 && echo "PUB1=$(cat /tmp/k1.pub)" && echo "PRIV1=$(base64 -w0 /tmp/k1)" && echo "PUB2=$(cat /tmp/k2.pub)" && echo "PRIV2=$(base64 -w0 /tmp/k2)"')) -join "`n"
    $pub1 = ([regex]::Match($keyGenOut, '(?m)^PUB1=(.+)$')).Groups[1].Value.Trim()
    $priv1B64 = ([regex]::Match($keyGenOut, '(?m)^PRIV1=(.+)$')).Groups[1].Value.Trim()
    $pub2 = ([regex]::Match($keyGenOut, '(?m)^PUB2=(.+)$')).Groups[1].Value.Trim()
    $priv2B64 = ([regex]::Match($keyGenOut, '(?m)^PRIV2=(.+)$')).Groups[1].Value.Trim()

    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $cSsh1,
        '--cap-add', 'SYS_CHROOT',
        '--cap-add', 'AUDIT_WRITE',
        '-e', 'SOVERAIGN_AGENT_NAME=ssh-agent',
        '-e', 'SOVERAIGN_INSTANCE_NAME=ssh-smoke-01',
        '-e', 'SOVERAIGN_SSH_ENABLED=true',
        '-e', 'SOVERAIGN_SSH_PORT=2222',
        '-e', 'SOVERAIGN_SSH_LISTEN_ADDRESS=127.0.0.1',
        '-e', "SOVERAIGN_SSH_AUTHORIZED_KEYS=$pub1",
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false',
        '-v', "${sshHomeVol}:/home/agent",
        '-v', "${sshWorkVol}:/workspace",
        $ImageTag
    )

    $sshReady = $false
    for ($i = 0; $i -lt 20; $i++) {
        $listen = & docker exec $cSsh1 bash -lc 'ss -ltn | grep -q "127\.0\.0\.1:2222" && echo LISTENING' 2>$null
        if (($listen -join "`n") -match 'LISTENING') { $sshReady = $true; break }
        Start-Sleep -Seconds 1
    }
    Assert-Condition $sshReady 'SSH-enabled container starts sshd deterministically on loopback 127.0.0.1:2222'

    $sshFp1 = ((Invoke-CheckedDocker @('exec', $cSsh1, 'ssh-keygen', '-lf', '/home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key.pub')) -join '').Trim()
    $sshTestScript = @"
set -euo pipefail
# Verify private host key is strictly 0600 root:root and unreadable by agent
test ! -r /home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key
test "`$(sudo -n stat -c '%u:%g:%a' /home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key)" = "0:0:600"

TMP_SSH="`$(mktemp -d)"
trap 'rm -rf "`$TMP_SSH"' EXIT
printf '%s' '$priv1B64' | base64 -d > "`$TMP_SSH/id_auth"
printf '%s' '$priv2B64' | base64 -d > "`$TMP_SSH/id_unauth"
chmod 0600 "`$TMP_SSH/id_auth" "`$TMP_SSH/id_unauth"
ssh-keyscan -p 2222 -t ed25519 127.0.0.1 > "`$TMP_SSH/known_hosts" 2>/dev/null
cp "`$TMP_SSH/known_hosts" /home/agent/.config/soveraign/smoke-known-hosts

# 1. Authorized non-interactive command execution + PATH & SOVERAIGN_* environment
OUT="`$(ssh -i "`$TMP_SSH/id_auth" -p 2222 -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="`$TMP_SSH/known_hosts" agent@127.0.0.1 'echo "USER=`$(whoami)|AGENT=`$SOVERAIGN_AGENT_NAME|DOTNET=`$(dotnet --version)|PWSH=`$(pwsh --version)"')"
echo "`$OUT" | grep -Fq 'USER=agent|AGENT=ssh-agent|DOTNET='
echo "`$OUT" | grep -Fq '|PWSH=PowerShell 7.'

# 2. Interactive PTY allocation
PTY_OUT="`$(script -q -e -c "ssh -tt -i `$TMP_SSH/id_auth -p 2222 -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=`$TMP_SSH/known_hosts agent@127.0.0.1 'tty && test -t 0 && echo PTY_OK'" /dev/null)"
echo "`$PTY_OUT" | grep -Fq '/dev/pts/'
echo "`$PTY_OUT" | grep -Fq 'PTY_OK'

# 3. Unauthorized key rejected, password rejected, root rejected
! ssh -i "`$TMP_SSH/id_unauth" -p 2222 -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="`$TMP_SSH/known_hosts" agent@127.0.0.1 'echo NO' 2>/dev/null
! ssh -p 2222 -o BatchMode=yes -o PubkeyAuthentication=no -o StrictHostKeyChecking=yes -o UserKnownHostsFile="`$TMP_SSH/known_hosts" agent@127.0.0.1 'echo NO' 2>/dev/null
! ssh -i "`$TMP_SSH/id_auth" -p 2222 -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="`$TMP_SSH/known_hosts" root@127.0.0.1 'echo NO' 2>/dev/null

# 4. SFTP upload & download round-trip
echo "sftp-roundtrip-payload" > "`$TMP_SSH/up.txt"
printf 'put %s/up.txt /workspace/sftp-smoke.txt\nget /workspace/sftp-smoke.txt %s/down.txt\n' "`$TMP_SSH" "`$TMP_SSH" \
    | sftp -b - -i "`$TMP_SSH/id_auth" -P 2222 -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="`$TMP_SSH/known_hosts" agent@127.0.0.1 >/dev/null
test "`$(cat "`$TMP_SSH/down.txt")" = "sftp-roundtrip-payload"

# 5. SSH TCP local forwarding
python3 -c '
import http.server, socketserver
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"FORWARD_OK")
    def log_message(self, *a): pass
with socketserver.TCPServer(("127.0.0.1", 18081), H) as s:
    s.handle_request()
' &
SRV_PID=`$!
sleep 1
ssh -f -N -i "`$TMP_SSH/id_auth" -p 2222 -o BatchMode=yes -o ExitOnForwardFailure=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="`$TMP_SSH/known_hosts" -L 18080:127.0.0.1:18081 agent@127.0.0.1
FWD_PID=`$(pgrep -nf '18080:127.0.0.1:18081' || true)
FWD_RESP="`$(curl -fsS http://127.0.0.1:18080)"
test "`$FWD_RESP" = "FORWARD_OK"
kill "`$FWD_PID" 2>/dev/null || true
wait "`$SRV_PID" 2>/dev/null || true

# 6. Append manual authorized_key outside managed block to test persistence across replacement
printf '%s\n' '$pub2' >> /home/agent/.ssh/authorized_keys
echo "SSH_E2E_OK"
"@
    $sshE2eOut = (Invoke-ContainerBash -ContainerName $cSsh1 -Script $sshTestScript) -join "`n"
    Assert-Condition ($sshE2eOut -match 'SSH_E2E_OK') 'SSH verified end-to-end: 0600 root host key, pubkey auth, non-interactive PATH/env, interactive PTY, unauthorized/password/root rejection, SFTP, and TCP forwarding'

    # Replace SSH container on same persistent volumes and verify identical host key + both keys work
    $null = Invoke-CheckedDocker @('rm', '-f', $cSsh1)
    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $cSsh2,
        '--cap-add', 'SYS_CHROOT',
        '--cap-add', 'AUDIT_WRITE',
        '-e', 'SOVERAIGN_AGENT_NAME=ssh-agent',
        '-e', 'SOVERAIGN_INSTANCE_NAME=ssh-smoke-01',
        '-e', 'SOVERAIGN_SSH_ENABLED=true',
        '-e', 'SOVERAIGN_SSH_PORT=2222',
        '-e', 'SOVERAIGN_SSH_LISTEN_ADDRESS=127.0.0.1',
        '-e', "SOVERAIGN_SSH_AUTHORIZED_KEYS=$pub1",
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false',
        '-v', "${sshHomeVol}:/home/agent",
        '-v', "${sshWorkVol}:/workspace",
        $ImageTag
    )
    Start-Sleep -Seconds 3
    $sshFp2 = ((Invoke-CheckedDocker @('exec', $cSsh2, 'ssh-keygen', '-lf', '/home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key.pub')) -join '').Trim()
    Assert-Condition ($sshFp1 -ceq $sshFp2) "SSH host key fingerprint persists identically across container replacement ($sshFp2)"

    $sshReconnectScript = @"
set -euo pipefail
TMP_SSH="`$(mktemp -d)"
trap 'rm -rf "`$TMP_SSH"' EXIT
printf '%s' '$priv1B64' | base64 -d > "`$TMP_SSH/id1"
printf '%s' '$priv2B64' | base64 -d > "`$TMP_SSH/id2"
chmod 0600 "`$TMP_SSH/id1" "`$TMP_SSH/id2"
# Strict known_hosts check from BEFORE container replacement proves identical host identity
ssh -i "`$TMP_SSH/id1" -p 2222 -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/home/agent/.config/soveraign/smoke-known-hosts agent@127.0.0.1 'echo DECL_OK' | grep -Fxq 'DECL_OK'
ssh -i "`$TMP_SSH/id2" -p 2222 -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/home/agent/.config/soveraign/smoke-known-hosts agent@127.0.0.1 'echo MANUAL_OK' | grep -Fxq 'MANUAL_OK'
echo "SSH_REPLACEMENT_OK"
"@
    $sshReOut = (Invoke-ContainerBash -ContainerName $cSsh2 -Script $sshReconnectScript) -join "`n"
    Assert-Condition ($sshReOut -match 'SSH_REPLACEMENT_OK') 'SSH reconnects strictly with pre-replacement known_hosts and preserves both declarative and manually added authorized_keys'

    # Legacy pilot host key preservation (including importing missing key types alongside an existing canonical key)
    $null = Invoke-CheckedDocker @('volume', 'create', $legacyHomeVol)
    $legacySeedOut = (Invoke-CheckedDocker @('run', '--rm', '-v', "${legacyHomeVol}:/home/agent", '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false', $ImageTag, 'bash', '-lc', 'set -euo pipefail; mkdir -p /home/agent/.config/soveraign/ssh/host_keys /home/agent/.ssh/host_keys; sudo -n ssh-keygen -q -t ed25519 -N "" -f /home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key; sudo -n ssh-keygen -q -t rsa -b 2048 -N "" -f /home/agent/.ssh/host_keys/sshd_host_rsa_key; echo "ED_FP=$(sudo -n ssh-keygen -lf /home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key.pub)"; echo "RSA_FP=$(sudo -n ssh-keygen -lf /home/agent/.ssh/host_keys/sshd_host_rsa_key.pub)"')) -join "`n"
    $legacyEdFp = ([regex]::Match($legacySeedOut, '(?m)^ED_FP=(.+)$')).Groups[1].Value.Trim()
    $legacyRsaFp = ([regex]::Match($legacySeedOut, '(?m)^RSA_FP=(.+)$')).Groups[1].Value.Trim()
    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $cSshLegacy,
        '--cap-add', 'SYS_CHROOT',
        '--cap-add', 'AUDIT_WRITE',
        '-e', 'SOVERAIGN_SSH_ENABLED=true',
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false',
        '-v', "${legacyHomeVol}:/home/agent",
        $ImageTag
    )
    Start-Sleep -Seconds 3
    $preservedEdFp = ((Invoke-CheckedDocker @('exec', $cSshLegacy, 'ssh-keygen', '-lf', '/home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key.pub')) -join '').Trim()
    $preservedRsaFp = ((Invoke-CheckedDocker @('exec', $cSshLegacy, 'ssh-keygen', '-lf', '/home/agent/.config/soveraign/ssh/host_keys/ssh_host_rsa_key.pub')) -join '').Trim()
    Assert-Condition ($legacyEdFp -ceq $preservedEdFp -and $legacyRsaFp -ceq $preservedRsaFp) 'Existing compatible pilot SSH host keys are preserved per key type without overwriting canonical keys'

    # SSH startup failure propagation
    $badSshOut = & docker run --name $cSshBad -e SOVERAIGN_SSH_ENABLED=true -e SOVERAIGN_SSH_PORT=99999 -e SOVERAIGN_CODEBELT_SKILLS_ENABLED=false $ImageTag 2>&1
    Assert-Condition ($LASTEXITCODE -ne 0 -and (($badSshOut -join "`n") -match 'Invalid SOVERAIGN_SSH_PORT')) 'SSH startup configuration failures propagate transparently with non-zero exit code'

    # Decoupled initial skills provisioning: SSH must become available promptly even when upstream skills repo is unreachable
    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $cSshOffline,
        '--network', 'none',
        '--cap-add', 'SYS_CHROOT',
        '--cap-add', 'AUDIT_WRITE',
        '-e', 'SOVERAIGN_SSH_ENABLED=true',
        '-e', 'SOVERAIGN_SSH_PORT=2222',
        '-e', 'SOVERAIGN_SSH_LISTEN_ADDRESS=127.0.0.1',
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=true',
        '-e', 'SOVERAIGN_SKILLS_REPO=https://192.0.2.1/unreachable.git',
        '-e', 'SOVERAIGN_SKILLS_NETWORK_TIMEOUT_SECONDS=60',
        $ImageTag
    )
    $sshOfflineReady = $false
    for ($i = 0; $i -lt 10; $i++) {
        $listen = & docker exec $cSshOffline bash -lc 'ss -ltn | grep -q "127\.0\.0\.1:2222" && echo LISTENING' 2>$null
        if (($listen -join "`n") -match 'LISTENING') { $sshOfflineReady = $true; break }
        Start-Sleep -Seconds 1
    }
    Assert-Condition $sshOfflineReady 'SSH becomes available promptly on an empty home even when initial skills provisioning cannot reach upstream'

    # 14e-2. Explicit network-accessible SSH listener (0.0.0.0 on custom port 2224) over private network + post-replacement reconnection
    $null = Invoke-CheckedDocker @('network', 'create', $sshNetName)
    $null = Invoke-CheckedDocker @('volume', 'create', $sshNetHomeVol)
    $null = Invoke-CheckedDocker @('volume', 'create', $sshNetWorkVol)
    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $cSshNet1,
        '--network', $sshNetName,
        '--network-alias', 'soveraign-ssh-svc',
        '--cap-add', 'SYS_CHROOT',
        '--cap-add', 'AUDIT_WRITE',
        '-e', 'SOVERAIGN_AGENT_NAME=ssh-net-agent',
        '-e', 'SOVERAIGN_INSTANCE_NAME=ssh-net-01',
        '-e', 'SOVERAIGN_SSH_ENABLED=true',
        '-e', 'SOVERAIGN_SSH_PORT=2224',
        '-e', 'SOVERAIGN_SSH_LISTEN_ADDRESS=0.0.0.0',
        '-e', "SOVERAIGN_SSH_AUTHORIZED_KEYS=$pub1",
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false',
        '-v', "${sshNetHomeVol}:/home/agent",
        '-v', "${sshNetWorkVol}:/workspace",
        $ImageTag
    )
    $sshNetReady = $false
    for ($i = 0; $i -lt 20; $i++) {
        $listen = & docker exec $cSshNet1 bash -lc 'ss -ltn | grep -q "0\.0\.0\.0:2224" && echo LISTENING' 2>$null
        if (($listen -join "`n") -match 'LISTENING') { $sshNetReady = $true; break }
        Start-Sleep -Seconds 1
    }
    Assert-Condition $sshNetReady 'SSH-enabled container binds explicitly to network-accessible 0.0.0.0:2224 when configured for private Services'

    $sshNetClientScript = @"
set -euo pipefail
TMP_SSH="`$(mktemp -d)"
trap 'rm -rf "`$TMP_SSH"' EXIT
printf '%s' '$priv1B64' | base64 -d > "`$TMP_SSH/id1"
chmod 0600 "`$TMP_SSH/id1"
ssh-keyscan -p 2224 -t ed25519 soveraign-ssh-svc > "`$TMP_SSH/known_hosts" 2>/dev/null
cp "`$TMP_SSH/known_hosts" /tmp/net-kh
OUT="`$(ssh -i "`$TMP_SSH/id1" -p 2224 -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="`$TMP_SSH/known_hosts" agent@soveraign-ssh-svc 'echo "NET_SSH=`$(whoami)|`$SOVERAIGN_AGENT_NAME"')"
test "`$OUT" = "NET_SSH=agent|ssh-net-agent"
PTY_OUT="`$(script -q -e -c "ssh -tt -i `$TMP_SSH/id1 -p 2224 -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=`$TMP_SSH/known_hosts agent@soveraign-ssh-svc 'test -t 0 && echo NET_PTY_OK'" /dev/null)"
echo "`$PTY_OUT" | grep -Fq 'NET_PTY_OK'
echo "net-sftp-ok" > "`$TMP_SSH/up.txt"
printf 'put %s/up.txt /workspace/net-sftp.txt\nget /workspace/net-sftp.txt %s/down.txt\n' "`$TMP_SSH" "`$TMP_SSH" | sftp -b - -i "`$TMP_SSH/id1" -P 2224 -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="`$TMP_SSH/known_hosts" agent@soveraign-ssh-svc >/dev/null
test "`$(cat "`$TMP_SSH/down.txt")" = "net-sftp-ok"
echo "KH_B64=`$(base64 -w0 "`$TMP_SSH/known_hosts")"
echo "NET_SSH_E2E_OK"
"@ -replace "`r", ''
    $netClientOut = (Invoke-CheckedDocker @('run', '--rm', '--network', $sshNetName, '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false', $ImageTag, 'bash', '-lc', $sshNetClientScript)) -join "`n"
    Assert-Condition ($netClientOut -match 'NET_SSH_E2E_OK') 'Authenticated non-interactive, PTY, and SFTP SSH connectivity succeeds over private network endpoint soveraign-ssh-svc:2224'
    $netKhB64 = ([regex]::Match($netClientOut, '(?m)^KH_B64=(.+)$')).Groups[1].Value.Trim()

    # Replace container behind same service alias and verify new connection succeeds with identical host key
    $null = Invoke-CheckedDocker @('rm', '-f', $cSshNet1)
    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $cSshNet2,
        '--network', $sshNetName,
        '--network-alias', 'soveraign-ssh-svc',
        '--cap-add', 'SYS_CHROOT',
        '--cap-add', 'AUDIT_WRITE',
        '-e', 'SOVERAIGN_AGENT_NAME=ssh-net-agent',
        '-e', 'SOVERAIGN_INSTANCE_NAME=ssh-net-01',
        '-e', 'SOVERAIGN_SSH_ENABLED=true',
        '-e', 'SOVERAIGN_SSH_PORT=2224',
        '-e', 'SOVERAIGN_SSH_LISTEN_ADDRESS=0.0.0.0',
        '-e', "SOVERAIGN_SSH_AUTHORIZED_KEYS=$pub1",
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false',
        '-v', "${sshNetHomeVol}:/home/agent",
        '-v', "${sshNetWorkVol}:/workspace",
        $ImageTag
    )
    Start-Sleep -Seconds 3
    $sshNetReconnectScript = @"
set -euo pipefail
TMP_SSH="`$(mktemp -d)"
trap 'rm -rf "`$TMP_SSH"' EXIT
printf '%s' '$priv1B64' | base64 -d > "`$TMP_SSH/id1"
printf '%s' '$netKhB64' | base64 -d > "`$TMP_SSH/known_hosts"
chmod 0600 "`$TMP_SSH/id1"
ssh -i "`$TMP_SSH/id1" -p 2224 -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="`$TMP_SSH/known_hosts" agent@soveraign-ssh-svc 'test -f /workspace/net-sftp.txt && echo NET_SSH_REPLACED_OK'
"@ -replace "`r", ''
    $netReOut = (Invoke-CheckedDocker @('run', '--rm', '--network', $sshNetName, '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false', $ImageTag, 'bash', '-lc', $sshNetReconnectScript)) -join "`n"
    Assert-Condition ($netReOut -match 'NET_SSH_REPLACED_OK') 'New SSH connection succeeds through the same private service endpoint after container replacement with identical host key'

    # 14f. Simulated v0.1.0 -> v0.1.1 upgrade (including pilot sshd_host_ed25519_key + Git identity/helpers) + file-first backup and isolated restore + root-owned PVC mountpoint init
    $null = Invoke-CheckedDocker @('volume', 'create', $upgradeHomeVol)
    $null = Invoke-CheckedDocker @('volume', 'create', $upgradeWorkVol)
    $seedV010Script = @"
set -euo pipefail
mkdir -p /home/agent/.local/bin /home/agent/.codex /home/agent/.config/gh /home/agent/.ssh /workspace/pilot-org/pilot-repo
printf '#!/usr/bin/env bash\necho mock-v010-runtime\n' > /home/agent/.local/bin/mock-rt
chmod +x /home/agent/.local/bin/mock-rt
printf '{"token":"mock-auth"}\n' > /home/agent/.codex/auth.json
printf 'github.com:\n  user: pilot-synth\n' > /home/agent/.config/gh/hosts.yml
printf '%s\n' '$pub2' > /home/agent/.ssh/authorized_keys
chmod 0700 /home/agent/.ssh
chmod 0600 /home/agent/.ssh/authorized_keys
sudo -n ssh-keygen -q -t ed25519 -N '' -f /home/agent/.ssh/sshd_host_ed25519_key
sudo -n chown root:root /home/agent/.ssh/sshd_host_ed25519_key /home/agent/.ssh/sshd_host_ed25519_key.pub
sudo -n chmod 0600 /home/agent/.ssh/sshd_host_ed25519_key
sudo -n chmod 0644 /home/agent/.ssh/sshd_host_ed25519_key.pub
printf '# pilot custom bashrc\n' > /home/agent/.bashrc
git config --global user.name "Pilot Synth [bot]"
git config --global user.email "pilot-synth@example.invalid"
git config --global alias.bot '!git -c user.name="Pilot Synth [bot]" -c user.email="pilot-synth@example.invalid"'
git config --global --add credential.https://github.com.helper ''
git config --global --add credential.https://github.com.helper '!/usr/local/bin/gh auth git-credential'
printf 'pilot-repo-file\n' > /workspace/pilot-org/pilot-repo/README.md
echo "PILOT_HOST_FP=`$(ssh-keygen -lf /home/agent/.ssh/sshd_host_ed25519_key.pub)"
echo SEEDED_V010
"@
    $seedV010Out = (Invoke-CheckedDocker @('run', '--rm', '-v', "${upgradeHomeVol}:/home/agent", '-v', "${upgradeWorkVol}:/workspace", '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false', $ImageTag, 'bash', '-lc', ($seedV010Script -replace "`r", ''))) -join "`n"
    $pilotHostFp = ([regex]::Match($seedV010Out, '(?m)^PILOT_HOST_FP=(.+)$')).Groups[1].Value.Trim()
    Assert-Condition (-not [string]::IsNullOrWhiteSpace($pilotHostFp)) "Seeded v0.1.0 pilot state with root-owned sshd_host_ed25519_key ($pilotHostFp)"
    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $cUpgrade,
        '--cap-add', 'SYS_CHROOT',
        '--cap-add', 'AUDIT_WRITE',
        '-e', 'SOVERAIGN_SSH_ENABLED=true',
        '-e', "SOVERAIGN_SSH_AUTHORIZED_KEYS=$pub1",
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false',
        '-v', "${upgradeHomeVol}:/home/agent",
        '-v', "${upgradeWorkVol}:/workspace",
        $ImageTag
    )
    Start-Sleep -Seconds 3
    $upgHostFp = ((Invoke-CheckedDocker @('exec', $cUpgrade, 'ssh-keygen', '-lf', '/home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key.pub')) -join '').Trim()
    Assert-Condition ($upgHostFp -ceq $pilotHostFp) "Upgrade from v0.1.0 pilot preserves sshd_host_ed25519_key identity identically ($upgHostFp)"
    $upgVerifyScript = @'
set -euo pipefail
test "$(/home/agent/.local/bin/mock-rt)" = "mock-v010-runtime"
grep -Fq "mock-auth" /home/agent/.codex/auth.json
grep -Fq "pilot-synth" /home/agent/.config/gh/hosts.yml
grep -Fq "# pilot custom bashrc" /home/agent/.bashrc
grep -Fq "pilot-repo-file" /workspace/pilot-org/pilot-repo/README.md
test "$(grep -c ssh-ed25519 /home/agent/.ssh/authorized_keys)" -eq 2
test "$(git config --global --get user.name)" = "Pilot Synth [bot]"
test "$(git config --global --get user.email)" = "pilot-synth@example.invalid"
test "$(git config --global --get alias.bot)" = '!git -c user.name="Pilot Synth [bot]" -c user.email="pilot-synth@example.invalid"'
git config --global --get-all credential.https://github.com.helper | grep -Fq "gh auth git-credential"
echo UPGRADE_V010_OK
'@ -replace "`r", ''
    $upgVerify = (Invoke-CheckedDocker @('exec', $cUpgrade, 'bash', '-lc', $upgVerifyScript)) -join "`n"
    Assert-Condition ($upgVerify -match 'UPGRADE_V010_OK') 'Upgrade from v0.1.0 persistent state preserves runtimes, provider/GitHub auth, Git identity/helpers, dotfiles, repositories, and existing authorized_keys'

    # Backup & isolated restore drill
    $null = Invoke-CheckedDocker @('stop', '-t', '5', $cUpgrade)
    $null = Invoke-CheckedDocker @('volume', 'create', $restoreHomeVol)
    $null = Invoke-CheckedDocker @('volume', 'create', $restoreWorkVol)
    $backupRestoreCmd = @'
set -euo pipefail
tar --numeric-owner -czpf /tmp/backup.tar.gz -C /source home workspace
find /target/home -mindepth 1 -delete
find /target/workspace -mindepth 1 -delete
tar --numeric-owner -xzpf /tmp/backup.tar.gz -C /target
chown 1000:1000 /target/home /target/workspace
echo RESTORED_OK
'@ -replace "`r", ''
    $brOut = (Invoke-CheckedDocker @(
        'run', '--rm', '--user', '0:0', '--entrypoint', '/bin/bash',
        '-v', "${upgradeHomeVol}:/source/home:ro",
        '-v', "${upgradeWorkVol}:/source/workspace:ro",
        '-v', "${restoreHomeVol}:/target/home",
        '-v', "${restoreWorkVol}:/target/workspace",
        $ImageTag, '-lc', $backupRestoreCmd
    )) -join "`n"
    Assert-Condition ($brOut -match 'RESTORED_OK') 'File-first backup archive created and extracted cleanly into isolated volumes'

    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $cRestore,
        '--cap-add', 'SYS_CHROOT',
        '--cap-add', 'AUDIT_WRITE',
        '-e', 'SOVERAIGN_SSH_ENABLED=true',
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false',
        '-v', "${restoreHomeVol}:/home/agent",
        '-v', "${restoreWorkVol}:/workspace",
        $ImageTag
    )
    Start-Sleep -Seconds 3
    $rstCheck = (Invoke-CheckedDocker @('exec', $cRestore, 'bash', '-lc', 'set -e; test "$(stat -c %u:%g /home/agent /workspace | tr "\n" " ")" = "1000:1000 1000:1000 "; test "$(sudo -n stat -c %u:%g:%a /home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key)" = "0:0:600"; grep -Fq "pilot-synth" /home/agent/.config/gh/hosts.yml; grep -Fq "pilot-repo-file" /workspace/pilot-org/pilot-repo/README.md; echo ISOLATED_RESTORE_OK')) -join "`n"
    Assert-Condition ($rstCheck -match 'ISOLATED_RESTORE_OK') 'Isolated restoration boots cleanly with 1000:1000 home/workspace ownership and 0600 root SSH host keys intact'

    # Non-privileged root-owned PVC/emptyDir mountpoint initialization (simulating fresh Kubernetes mounts without privileged initContainer)
    $rootMntOut = (Invoke-CheckedDocker @(
        'run', '--rm',
        '--name', $cRootMount,
        '--tmpfs', '/home/agent:uid=0,gid=0,mode=0755',
        '--tmpfs', '/workspace:uid=0,gid=0,mode=0755',
        '--tmpfs', '/home/agent/.cache:uid=0,gid=0,mode=0755',
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false',
        $ImageTag, 'bash', '-lc', 'set -e; test "$(stat -c %u:%g /home/agent /workspace /home/agent/.cache | tr "\n" " ")" = "1000:1000 1000:1000 1000:1000 "; test -f /home/agent/.config/soveraign/identity.env; touch /workspace/writable-ok /home/agent/.cache/writable-ok; echo ROOT_PVC_INIT_OK'
    )) -join "`n"
    Assert-Condition ($rootMntOut -match 'ROOT_PVC_INIT_OK') 'Entrypoint initializes root-owned empty persistent home, workspace, and cache mounts to 1000:1000 without privileged init containers'

    # Symlinked ~/.cache must never cause privileged chown to dereference arbitrary directories,
    # and symlinked ~/.ssh must be rejected before chown/chmod dereference the target
    $symlinkCacheScript = @'
set -euo pipefail
sudo -n mkdir -p /tmp/root-only-target /tmp/ssh-link-target
sudo -n chown 0:0 /tmp/root-only-target /tmp/ssh-link-target
sudo -n chmod 0755 /tmp/ssh-link-target
ln -s /tmp/root-only-target "$HOME/.cache"
/usr/local/bin/soveraign-entrypoint true
test "$(stat -c %u:%g /tmp/root-only-target)" = "0:0"
rm -rf "$HOME/.ssh"
ln -s /tmp/ssh-link-target "$HOME/.ssh"
SSH_RC=0
SSH_ERR="$(/usr/local/bin/soveraign-entrypoint true 2>&1)" || SSH_RC=$?
if [ "$SSH_RC" -eq 0 ]; then
    echo "UNEXPECTED_SYMLINK_SSH_SUCCESS" >&2
    exit 1
fi
if ! printf '%s\n' "$SSH_ERR" | grep -Fq 'must not be a symlink'; then
    printf 'MISSING_SYMLINK_SSH_DIAGNOSTIC (exit %s): %s\n' "$SSH_RC" "$SSH_ERR" >&2
    exit 1
fi
SSH_TARGET_STAT="$(stat -c '%u:%g:%a' /tmp/ssh-link-target)"
if [ "$SSH_TARGET_STAT" != "0:0:755" ]; then
    echo "SYMLINK_SSH_TARGET_MODIFIED: $SSH_TARGET_STAT" >&2
    exit 1
fi
echo SYMLINK_SAFETY_OK
'@ -replace "`r", ''
    $symlinkCacheOut = (Invoke-CheckedDocker @(
        'run', '--rm',
        '--tmpfs', '/home/agent:uid=1000,gid=1000,mode=0755',
        '-e', 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=false',
        '--entrypoint', '/bin/bash',
        $ImageTag, '-lc', $symlinkCacheScript
    )) -join "`n"
    Assert-Condition ($symlinkCacheOut -match 'SYMLINK_SAFETY_OK') 'Entrypoint refuses to follow symlinked ~/.cache and rejects symlinked ~/.ssh without modifying target permissions'

    # 14g. Docker Compose deployment parity (named volumes, configurable SSH host port & loopback bind, Git identity + bot alias, replacement persistence)
    $composePort = Get-Random -Minimum 24000 -Maximum 39000
    @(
        "SOVERAIGN_IMAGE=$ImageTag"
        "SOVERAIGN_INSTANCE_NAME=$composeInstance"
        "SOVERAIGN_AGENT_NAME=compose-agent"
        "SOVERAIGN_AGENT_DISPLAY_NAME=Compose Parity Agent"
        "SOVERAIGN_GIT_USER_NAME=Compose Agent (Bot)"
        "SOVERAIGN_GIT_USER_EMAIL=compose-agent@example.invalid"
        "SOVERAIGN_SSH_PORT=2222"
        "SOVERAIGN_SSH_HOST_PORT=$composePort"
        "SOVERAIGN_SSH_BIND_ADDRESS=127.0.0.1"
        "SOVERAIGN_SSH_AUTHORIZED_KEYS=$pub1"
        "SOVERAIGN_CODEBELT_SKILLS_ENABLED=false"
    ) -join "`n" | Set-Content -LiteralPath $composeEnvFile -Encoding utf8NoBOM

    $null = Invoke-CheckedDocker @('compose', '-f', $composeFile, '-f', $composeSshFile, '--env-file', $composeEnvFile, 'up', '-d')
    $cmpReady = $false
    for ($i = 0; $i -lt 20; $i++) {
        $probe = & docker exec $composeInstance bash -lc 'ss -ltn | grep -q ":2222" && echo READY' 2>$null
        if (($probe -join "`n") -match 'READY') { $cmpReady = $true; break }
        Start-Sleep -Seconds 1
    }
    Assert-Condition $cmpReady "Docker Compose deployment with compose.ssh.yml started cleanly on 127.0.0.1:$composePort"

    $cmpPortBinding = (Invoke-CheckedDocker @('port', $composeInstance, '2222/tcp')) -join "`n"
    Assert-Condition ($cmpPortBinding -match "127\.0\.0\.1:$composePort") "Docker Compose binds SSH strictly to configured loopback 127.0.0.1:$composePort ($cmpPortBinding)"

    $cmpVols = (Invoke-CheckedDocker @('volume', 'ls', '--format', '{{.Name}}')) -join "`n"
    Assert-Condition ($cmpVols -match "(?m)^${composeInstance}_soveraign_home$" -and $cmpVols -match "(?m)^${composeInstance}_soveraign_workspace$") 'Docker Compose created instance-scoped named volumes for Linux-native filesystem semantics'

    $cmpFp1 = ((Invoke-CheckedDocker @('exec', $composeInstance, 'ssh-keygen', '-lf', '/home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key.pub')) -join '').Trim()

    # Authenticate against the published host endpoint with the generated key, pinning the persisted host key
    $sshClient = Get-Command ssh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    Assert-Condition ($null -ne $sshClient) 'OpenSSH client is available on the test host for the Compose SSH endpoint check'
    $cmpHostPub = ((Invoke-CheckedDocker @('exec', $composeInstance, 'cat', '/home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key.pub')) -join '').Trim()
    $cmpHostPubParts = $cmpHostPub -split '\s+'
    Set-Content -LiteralPath $composeKnownHostsFile -Value "[127.0.0.1]:$composePort $($cmpHostPubParts[0]) $($cmpHostPubParts[1])" -Encoding ascii
    [System.IO.File]::WriteAllBytes($composeSshKeyFile, [System.Convert]::FromBase64String($priv1B64))
    if ($IsWindows) {
        # Windows OpenSSH rejects private keys accessible by any other principal; replace the whole ACL
        # (inherited and explicit entries) with a single rule for the current user.
        $keyAcl = [System.Security.AccessControl.FileSecurity]::new()
        $keyAcl.SetAccessRuleProtection($true, $false)
        $keyAcl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
            [System.Security.Principal.WindowsIdentity]::GetCurrent().User,
            [System.Security.AccessControl.FileSystemRights]::Read -bor [System.Security.AccessControl.FileSystemRights]::Write,
            [System.Security.AccessControl.AccessControlType]::Allow))
        [System.IO.FileSystemAclExtensions]::SetAccessControl([System.IO.FileInfo]::new($composeSshKeyFile), $keyAcl)
    } else {
        [System.IO.File]::SetUnixFileMode($composeSshKeyFile, [System.IO.UnixFileMode]::UserRead -bor [System.IO.UnixFileMode]::UserWrite)
    }
    $cmpSshOut = & $sshClient.Source -n -i $composeSshKeyFile -p $composePort `
        -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=15 `
        -o ServerAliveInterval=5 -o ServerAliveCountMax=3 `
        -o StrictHostKeyChecking=yes -o HostKeyAlgorithms=ssh-ed25519 -o "UserKnownHostsFile=$composeKnownHostsFile" `
        agent@127.0.0.1 'echo CMP_SSH_USER=$(whoami) CMP_SSH_AGENT=$SOVERAIGN_AGENT_NAME' 2>&1
    $cmpSshExit = $LASTEXITCODE
    $cmpSshText = $cmpSshOut -join "`n"
    Assert-Condition ($cmpSshExit -eq 0 -and $cmpSshText -match 'CMP_SSH_USER=agent CMP_SSH_AGENT=compose-agent') "Docker Compose published SSH endpoint 127.0.0.1:$composePort authenticates the generated key and executes commands as agent (exit $cmpSshExit): $cmpSshText"
    $cmpCheck1 = (Invoke-CheckedDocker @('exec', $composeInstance, 'bash', '-lc', 'set -euo pipefail; echo "compose-marker" > /workspace/compose-marker.txt; git init /tmp/cmp-repo >/dev/null; echo x > /tmp/cmp-repo/a.txt; git -C /tmp/cmp-repo add a.txt; git -C /tmp/cmp-repo bot commit -m "✨ compose bot commit" >/dev/null; test "$(git -C /tmp/cmp-repo log -1 --format="%an <%ae>")" = "Compose Agent (Bot) <compose-agent@example.invalid>"; rm -rf /tmp/cmp-repo; echo CMP_OK')) -join "`n"
    Assert-Condition ($cmpCheck1 -match 'CMP_OK') 'Docker Compose deployment supports declarative Git identity and git bot commit out of the box'

    # Force-recreate container via Compose and verify persistent SSH host key, Git config, and workspace survive
    $null = Invoke-CheckedDocker @('compose', '-f', $composeFile, '-f', $composeSshFile, '--env-file', $composeEnvFile, 'up', '-d', '--force-recreate')
    Start-Sleep -Seconds 3
    $cmpFp2 = ((Invoke-CheckedDocker @('exec', $composeInstance, 'ssh-keygen', '-lf', '/home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key.pub')) -join '').Trim()
    Assert-Condition ($cmpFp1 -ceq $cmpFp2) "Docker Compose SSH host key persists identically across --force-recreate replacement ($cmpFp2)"
    $cmpCheck2Script = @'
set -euo pipefail
test "$(cat /workspace/compose-marker.txt)" = "compose-marker"
test "$(git config --global --get alias.bot)" = '!git -c user.name="Compose Agent (Bot)" -c user.email="compose-agent@example.invalid"'
echo CMP_PERSIST_OK
'@ -replace "`r", ''
    $cmpCheck2 = (Invoke-CheckedDocker @('exec', $composeInstance, 'bash', '-lc', $cmpCheck2Script)) -join "`n"
    Assert-Condition ($cmpCheck2 -match 'CMP_PERSIST_OK') 'Docker Compose preserves persistent workspace, Git identity, and git bot alias across container replacement'

    # 15. Optional external Docker engine check (when explicitly authorized)
    if ($ExternalDockerHost) {
        $extDockerOut = (Invoke-CheckedDocker @(
            'exec', '-e', "DOCKER_HOST=$ExternalDockerHost", $c2, 'docker', 'version', '--format', '{{.Server.Version}}'
        )) -join ''
        Assert-Condition ($extDockerOut.Trim() -ne '') "External Docker engine reachable via DOCKER_HOST ($($extDockerOut.Trim()))"
    }

    Write-Host '=== All Soveraign container smoke tests PASSED ==='
}
finally {
    if (Test-Path -LiteralPath $composeEnvFile) {
        & docker compose -f $composeFile -f $composeSshFile --env-file $composeEnvFile down --volumes 2>$null | Out-Null
        Remove-Item -LiteralPath $composeEnvFile -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $composeSshKeyFile, $composeKnownHostsFile -Force -ErrorAction SilentlyContinue
    & docker rm -f $c1 $c2 $cSsh1 $cSsh2 $cSshNet1 $cSshNet2 $cSshLegacy $cSshBad $cSshOffline $cUpgrade $cRestore $cRootMount 2>$null | Out-Null
    & docker rm -f $cNetProbe 2>$null | Out-Null
    & docker network rm $sshNetName 2>$null | Out-Null
    & docker volume rm -f $homeVol $workVol $sshHomeVol $sshWorkVol $sshNetHomeVol $sshNetWorkVol $legacyHomeVol $upgradeHomeVol $upgradeWorkVol $restoreHomeVol $restoreWorkVol $gitTestVol 2>$null | Out-Null
}
