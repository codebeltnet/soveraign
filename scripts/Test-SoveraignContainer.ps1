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
$composeFile = Join-Path $repoRoot 'docker/compose.yaml'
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

function Invoke-ContainerBash {
    param(
        [Parameter(Mandatory)][string] $ContainerName,
        [Parameter(Mandatory)][string] $Script
    )
    $normalized = $Script -replace "`r", ''
    $b64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($normalized))
    Invoke-CheckedDocker @('exec', $ContainerName, 'bash', '-lc', "printf '%s' '$b64' | base64 -d | bash -l")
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

    Start-Sleep -Seconds 2

    # 5. Non-root runtime, PID 1 tini, UTF-8 locale, architecture, and host isolation
    $isPrivileged = (Invoke-CheckedDocker @('inspect', '--format', '{{.HostConfig.Privileged}}', $c1) | Select-Object -Last 1).ToString().Trim()
    Assert-Condition ($isPrivileged -ceq 'false') 'Container runs non-privileged (HostConfig.Privileged=false)'

    $sysCheck = (Invoke-CheckedDocker @(
        'exec', $c1, 'bash', '-lc',
        'echo "UID=$(id -u)"; echo "GID=$(id -g)"; echo "USER=$(whoami)"; echo "ARCH=$(uname -m)"; echo "LANG=$LANG"; echo "PID1=$(cat /proc/1/comm)"; test ! -e /var/run/docker.sock && echo "NO_DOCKER_SOCK=1"'
    )) -join "`n"
    Assert-Condition ($sysCheck -match 'UID=1000' -and $sysCheck -match 'GID=1000' -and $sysCheck -match 'USER=agent') 'Container executes as dedicated non-root agent (1000:1000)'
    Assert-Condition ($sysCheck -match 'LANG=en_US\.UTF-8') 'UTF-8 locale en_US.UTF-8 is active'
    Assert-Condition ($sysCheck -match 'PID1=tini') 'tini is PID 1 for signal handling and process reaping'
    Assert-Condition ($sysCheck -match 'NO_DOCKER_SOCK=1') 'Host Docker socket is not exposed inside the container'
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

    # 7. Runtime agent identity applied without rebuilding image
    $idCheck = (Invoke-CheckedDocker @(
        'exec', $c1, 'bash', '-lc',
        'echo "GIT_NAME=$(git config user.name)"; echo "GIT_EMAIL=$(git config user.email)"; grep -E "^SOVERAIGN_AGENT_NAME=" "$HOME/.config/soveraign/identity.env"'
    )) -join "`n"
    Assert-Condition ($idCheck -match 'GIT_NAME=Smoke Agent \(Bot\)' -and $idCheck -match 'GIT_EMAIL=smoke-agent@example\.invalid') 'Runtime Git identity configured via environment variables'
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

    # 10c. Verify Git identity, legitimate co-authorship, DCO sign-offs, and existing repository Git hooks remain unaffected
    $gitHookScript = @'
set -euo pipefail
# Soveraign must never set a mandatory global core.hooksPath
if git config --global --get core.hooksPath >/dev/null 2>&1; then
    echo "UNEXPECTED_GLOBAL_HOOKS_PATH" >&2
    exit 1
fi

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

rm -rf "$REPO_DIR"
echo "GIT_ATTRIBUTION_AND_HOOKS_OK"
'@
    $gitHookOut = (Invoke-ContainerBash -ContainerName $c1 -Script $gitHookScript) -join "`n"
    Assert-Condition ($gitHookOut -match 'GIT_ATTRIBUTION_AND_HOOKS_OK') 'Synth Git author/committer identity, legitimate co-authorship, DCO sign-off, and existing repo Git hooks remain intact with no global core.hooksPath'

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

    $null = Invoke-CheckedDocker @(
        'run', '-d',
        '--name', $c2,
        '-e', 'SOVERAIGN_AGENT_NAME=smoke-agent-v2',
        '-v', "${homeVol}:/home/agent",
        '-v', "${workVol}:/workspace",
        $ImageTag
    )
    Start-Sleep -Seconds 2

    $persistScript = @'
set -e
cat "$HOME/.agent/marker.txt"
grep -F "# user-custom-marker" "$HOME/.bashrc"
cat /workspace/work-marker.txt
test ! -e /etc/soveraign-sudo-smoke
echo "SYSTEM_LAYER_RESET=OK"
'@ -replace "`r", ''
    $persistOut = (Invoke-CheckedDocker @('exec', $c2, 'bash', '-lc', $persistScript)) -join "`n"
    Assert-Condition (
        $persistOut -match 'persisted-home-state' -and
        $persistOut -match '# user-custom-marker' -and
        $persistOut -match 'persisted-work-state' -and
        $persistOut -match 'SYSTEM_LAYER_RESET=OK'
    ) 'Persistent home, user customizations, and workspace survive container replacement while non-volume system changes reset cleanly'

    foreach ($entry in $installedRuntimes) {
        Test-RuntimeExecutable -ContainerName $c2 -Runtime $entry.Runtime -Bin $entry.Bin -Phase 'post-replacement'
        Test-RuntimeAttribution -ContainerName $c2 -Runtime $entry.Runtime -Phase 'post-replacement'
    }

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
    & docker rm -f $c1 $c2 2>$null | Out-Null
    & docker volume rm -f $homeVol $workVol 2>$null | Out-Null
}
