#requires -Version 7.0
# Deterministically renders Soveraign Kubernetes manifests from the sibling .yml
# templates into an output directory for operator inspection before kubectl apply.
#
# Validates all parameter values, preserves YAML types and quoting, rejects
# unresolved placeholders and accidental private-key inputs, and never applies
# changes to a cluster automatically.
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $OutputDir,

    [string] $SourceDir = $PSScriptRoot,
    [string] $Namespace = 'soveraign',
    [string] $InstanceName = 'soveraign-agent',
    [string] $ImageVersion = '0.1.1',
    [ValidateSet('amd64', 'arm64')]
    [string] $TargetArch = 'arm64',
    [string] $NodeName = '',

    [string] $AgentName = 'agent',
    [string] $AgentDisplayName = 'Soveraign Agent',
    [string] $GitUserName = '',
    [string] $GitUserEmail = '',
    [string] $TimeZone = 'UTC',

    [switch] $EnableSsh,
    [int] $SshPort = 2222,
    [string] $SshListenAddress = '127.0.0.1',
    [string] $SshAuthorizedKeys = '',
    [string] $SshAuthorizedKeysFile = '',

    [switch] $IncludeSshService,
    [ValidateSet('ClusterIP', 'LoadBalancer', 'NodePort')]
    [string] $SshServiceType = 'ClusterIP',
    [int] $SshServicePort = 0,
    [string] $SshLoadBalancerClass = '',

    [switch] $IncludeTailscaleSshService,
    [string] $TailscaleHostname = '',
    [string] $TailscaleTags = '',

    [switch] $DisableCodebeltSkills,
    [int] $SkillsRefreshIntervalSeconds = 86400,

    [string] $CpuRequest = '500m',
    [string] $MemoryRequest = '1Gi',
    [string] $CpuLimit = '4',
    [string] $MemoryLimit = '8Gi',

    [string] $HomePvcName = '',
    [string] $WorkspacePvcName = '',

    [switch] $IncludeLocalStorage,
    [string] $HostDataRoot = '',
    [string] $StorageClassName = '',
    [string] $HomeStorageSize = '20Gi',
    [string] $WorkspaceStorageSize = '50Gi'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-Dns1123Label {
    param(
        [Parameter(Mandatory)][string] $Name,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Value
    )
    if ($Value -cnotmatch '^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$') {
        throw "Invalid $Name '$Value'. Must be a lowercase DNS-1123 label (1-63 chars, [a-z0-9-], starting and ending with alphanumeric)."
    }
}

function Assert-Dns1123Subdomain {
    param(
        [Parameter(Mandatory)][string] $Name,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Value
    )
    $labels = $Value.Split('.')
    $invalidLabels = @($labels | Where-Object { $_ -cnotmatch '^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$' })
    if ($Value.Length -gt 253 -or $invalidLabels.Count -gt 0) {
        throw "Invalid $Name '$Value'. Must be a lowercase DNS-1123 subdomain (at most 253 chars of dot-separated DNS-1123 labels, each 1-63 chars of [a-z0-9-] starting and ending with alphanumeric)."
    }
}

function Test-StrictIPv4Address {
    param([AllowEmptyString()][string] $Value)
    $octet = '(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])'
    $Value -cmatch "^$octet\.$octet\.$octet\.$octet$"
}

function ConvertTo-ListenIPAddress {
    # Parses an sshd ListenAddress strictly: dotted-quad IPv4 without leading zeros,
    # or an IPv6 literal (optionally with an embedded dotted-quad IPv4 suffix).
    # Host names, scope IDs, brackets, and shorthand IPv4 forms (127.1) are rejected.
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Value)
    $parsed = $null
    if ($Value.Contains(':')) {
        if ($Value -cnotmatch '^[0-9A-Fa-f:.]+$') { return $null }
        if ($Value.Contains('.') -and -not (Test-StrictIPv4Address $Value.Substring($Value.LastIndexOf(':') + 1))) { return $null }
        if (-not [System.Net.IPAddress]::TryParse($Value, [ref]$parsed)) { return $null }
        if ($parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetworkV6) { return $null }
        return $parsed
    }
    if (-not (Test-StrictIPv4Address $Value)) { return $null }
    [System.Net.IPAddress]::Parse($Value)
}

function Test-LoopbackIPAddress {
    # 127.0.0.0/8, ::1 in any spelling, and IPv4-mapped IPv6 loopback (::ffff:127.x.y.z).
    param([Parameter(Mandatory)][System.Net.IPAddress] $Address)
    $candidate = if ($Address.IsIPv4MappedToIPv6) { $Address.MapToIPv4() } else { $Address }
    [System.Net.IPAddress]::IsLoopback($candidate)
}

function Assert-NoControlChars {
    param(
        [Parameter(Mandatory)][string] $Name,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Value,
        [switch] $AllowNewlines
    )
    $pattern = if ($AllowNewlines) { '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]' } else { '[\x00-\x1F\x7F]' }
    if ($Value -match $pattern) {
        throw "Invalid $Name. Control characters are not permitted."
    }
}

function Assert-KubernetesQuantity {
    param(
        [Parameter(Mandatory)][string] $Name,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Value
    )
    # Kubernetes quantity grammar without a sign: <number><suffix>, where the suffix is a
    # binary SI suffix, a decimal SI suffix, or a decimal exponent (e/E followed by a signed integer).
    if ($Value -cnotmatch '^([0-9]+(\.[0-9]*)?|\.[0-9]+)(Ki|Mi|Gi|Ti|Pi|Ei|n|u|m|k|M|G|T|P|E|[eE][-+]?[0-9]+)?$') {
        throw "Invalid $Name '$Value'. Expected a non-negative Kubernetes resource quantity (for example 500m, 2, 1Gi, 50Gi, 1e3)."
    }
}

function ConvertTo-YamlDoubleQuoted {
    param([AllowEmptyString()][string] $Value)
    $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace("`r`n", "`n").Replace("`r", "`n").Replace("`n", '\n')
    "`"$escaped`""
}

function Resolve-AuthorizedKeys {
    param(
        [string] $Inline,
        [string] $FilePath
    )

    $combined = [System.Collections.Generic.List[string]]::new()
    if ($Inline) {
        $combined.Add($Inline)
    }
    if ($FilePath) {
        if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
            throw "SshAuthorizedKeysFile '$FilePath' does not exist."
        }
        $combined.Add((Get-Content -LiteralPath $FilePath -Raw))
    }

    $raw = ($combined -join "`n") -replace "`r`n", "`n" -replace "`r", "`n"
    if ($raw -match 'BEGIN\s+[A-Z0-9 ]*PRIVATE KEY') {
        throw 'Refusing to place a private SSH key in ConfigMap data. Supply only the public key (*.pub).'
    }

    $pubKeyPattern = '^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)\s+[A-Za-z0-9+/=]+(?:\s+[^\x00-\x1F\x7F]+)?$'
    $validLines = [System.Collections.Generic.List[string]]::new()
    foreach ($line in ($raw -split "`n")) {
        $trimmed = $line.Trim()
        if (-not $trimmed -or $trimmed.StartsWith('#')) {
            continue
        }
        if ($trimmed -cnotmatch $pubKeyPattern) {
            throw "Invalid SSH public key entry in SshAuthorizedKeys: '$trimmed'. Expected an OpenSSH public key (for example ssh-ed25519 AAAA...)."
        }
        $validLines.Add($trimmed)
    }

    ($validLines -join "`n")
}

function Invoke-TemplateSubstitution {
    param(
        [Parameter(Mandatory)][string] $TemplatePath,
        [Parameter(Mandatory)][hashtable] $Tokens
    )

    if (-not (Test-Path -LiteralPath $TemplatePath -PathType Leaf)) {
        throw "Required Kubernetes manifest template '$TemplatePath' not found."
    }

    $content = (Get-Content -LiteralPath $TemplatePath -Raw) -replace "`r`n", "`n"
    foreach ($key in $Tokens.Keys) {
        $content = $content.Replace("{{$key}}", [string]$Tokens[$key])
    }

    $unresolved = [regex]::Matches($content, '\{\{[A-Z0-9_]+\}\}')
    if ($unresolved.Count -gt 0) {
        $missing = ($unresolved | ForEach-Object Value | Sort-Object -Unique) -join ', '
        throw "Unresolved placeholder(s) remaining in '$(Split-Path -Leaf $TemplatePath)': $missing"
    }

    $content
}

# Validate required identifiers and parameters
Assert-Dns1123Label -Name 'Namespace' -Value $Namespace
Assert-Dns1123Label -Name 'InstanceName' -Value $InstanceName

# Allow exact SemVer 2.0.0 (with optional prerelease) or exact SemVer@sha256:...; never :latest.
# Prerelease identifiers must be non-empty, and numeric identifiers must not have leading zeros.
$semVerPrereleaseIdentifier = '(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)'
if ($ImageVersion -cnotmatch "^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-$semVerPrereleaseIdentifier(?:\.$semVerPrereleaseIdentifier)*)?(?:@sha256:[0-9a-f]{64})?$") {
    throw "Invalid ImageVersion '$ImageVersion'. Pin an exact semantic version (for example 0.1.1) or immutable digest; floating tags like latest are rejected."
}

if ($NodeName) {
    Assert-Dns1123Subdomain -Name 'NodeName' -Value $NodeName
}

Assert-NoControlChars -Name 'AgentName' -Value $AgentName
if (-not $AgentName.Trim()) { throw 'AgentName must not be empty.' }
Assert-NoControlChars -Name 'AgentDisplayName' -Value $AgentDisplayName
if (-not $AgentDisplayName.Trim()) { throw 'AgentDisplayName must not be empty.' }
Assert-NoControlChars -Name 'GitUserName' -Value $GitUserName
Assert-NoControlChars -Name 'GitUserEmail' -Value $GitUserEmail
if (([bool]$GitUserName.Trim()) -xor ([bool]$GitUserEmail.Trim())) {
    throw 'Both GitUserName and GitUserEmail must be specified together so Soveraign configures global Git identity and the git bot alias consistently.'
}
if ($GitUserEmail -and $GitUserEmail -notmatch '^[^@\s]+@[^@\s]+$') {
    throw "Invalid GitUserEmail '$GitUserEmail'."
}
if ($TimeZone -cnotmatch '^[A-Za-z0-9_+-]+(?:/[A-Za-z0-9_+-]+)*$') {
    throw "Invalid TimeZone '$TimeZone'. Expected an IANA timezone such as UTC or Europe/Copenhagen."
}

if ($SshPort -lt 1 -or $SshPort -gt 65535) {
    throw "Invalid SshPort '$SshPort'. Expected an integer between 1 and 65535."
}
$sshListenIPAddress = ConvertTo-ListenIPAddress -Value $SshListenAddress
if ($null -eq $sshListenIPAddress) {
    throw "Invalid SshListenAddress '$SshListenAddress'. Expected an IPv4 or IPv6 address literal (default 127.0.0.1)."
}
if ($IncludeSshService -and $IncludeTailscaleSshService) {
    throw 'IncludeSshService and IncludeTailscaleSshService are mutually exclusive. Choose either the generic Kubernetes Service or the Tailscale Service.'
}
if (($IncludeSshService -or $IncludeTailscaleSshService) -and -not $EnableSsh) {
    throw 'Rendering an SSH Kubernetes Service requires -EnableSsh.'
}
if (($IncludeSshService -or $IncludeTailscaleSshService) -and (Test-LoopbackIPAddress -Address $sshListenIPAddress)) {
    throw "Kubernetes SSH Services route traffic to the Pod IP and cannot reach loopback '$SshListenAddress'. Pass an explicit network-accessible listener address such as -SshListenAddress 0.0.0.0."
}
$effectiveSshServicePort = if ($SshServicePort -eq 0) { $SshPort } else { $SshServicePort }
if ($effectiveSshServicePort -lt 1 -or $effectiveSshServicePort -gt 65535) {
    throw "Invalid SshServicePort '$effectiveSshServicePort'. Expected an integer between 1 and 65535."
}
if ($SshLoadBalancerClass) {
    if (-not $IncludeSshService -or $SshServiceType -cne 'LoadBalancer') {
        throw 'SshLoadBalancerClass is valid only with -IncludeSshService and -SshServiceType LoadBalancer.'
    }
    if ($SshLoadBalancerClass -cnotmatch '^[a-z0-9]([-a-z0-9./]{0,251}[a-z0-9])?$') {
        throw "Invalid SshLoadBalancerClass '$SshLoadBalancerClass'."
    }
}
$effectiveTailscaleHostname = if ($TailscaleHostname) { $TailscaleHostname } else { $InstanceName }
if ($IncludeTailscaleSshService) {
    Assert-Dns1123Label -Name 'TailscaleHostname' -Value $effectiveTailscaleHostname
    if ($TailscaleTags -and $TailscaleTags -cnotmatch '^tag:[A-Za-z0-9-]+(,tag:[A-Za-z0-9-]+)*$') {
        throw "Invalid TailscaleTags '$TailscaleTags'. Expected comma-separated Tailscale tags (for example tag:soveraign-ssh)."
    }
}
$resolvedAuthorizedKeys = Resolve-AuthorizedKeys -Inline $SshAuthorizedKeys -FilePath $SshAuthorizedKeysFile

if ($SkillsRefreshIntervalSeconds -lt 0) {
    throw "Invalid SkillsRefreshIntervalSeconds '$SkillsRefreshIntervalSeconds'. Must be 0 or a positive integer."
}

Assert-KubernetesQuantity -Name 'CpuRequest' -Value $CpuRequest
Assert-KubernetesQuantity -Name 'MemoryRequest' -Value $MemoryRequest
Assert-KubernetesQuantity -Name 'CpuLimit' -Value $CpuLimit
Assert-KubernetesQuantity -Name 'MemoryLimit' -Value $MemoryLimit

$configMapName = "$InstanceName-config"
$sshServiceName = "$InstanceName-ssh"
$effectiveHomePvc = if ($HomePvcName) { $HomePvcName } else { "$InstanceName-home" }
$effectiveWorkspacePvc = if ($WorkspacePvcName) { $WorkspacePvcName } else { "$InstanceName-workspace" }
Assert-Dns1123Label -Name 'ConfigMapName' -Value $configMapName
Assert-Dns1123Label -Name 'HomePvcName' -Value $effectiveHomePvc
Assert-Dns1123Label -Name 'WorkspacePvcName' -Value $effectiveWorkspacePvc
if ($IncludeSshService -or $IncludeTailscaleSshService) {
    Assert-Dns1123Label -Name 'SshServiceName' -Value $sshServiceName
}

$homePvName = "$Namespace-$effectiveHomePvc-pv"
$workspacePvName = "$Namespace-$effectiveWorkspacePvc-pv"
$hostHomePath = ''
$hostWorkspacePath = ''
if ($IncludeLocalStorage) {
    if (-not $NodeName) {
        throw 'IncludeLocalStorage requires -NodeName because Kubernetes local PersistentVolumes must specify nodeAffinity.'
    }
    if (-not $HostDataRoot) {
        throw 'IncludeLocalStorage requires -HostDataRoot (an absolute Linux path such as /srv/soveraign/my-instance).'
    }
    # Reject '.'/'..' segments and any value that is only slashes ('/', '//', '///'),
    # which would otherwise normalize to the host root before /home and /workspace are appended.
    if ($HostDataRoot -cnotmatch '^/[A-Za-z0-9._/-]+$' -or $HostDataRoot -match '(^|/)\.{1,2}(/|$)' -or -not $HostDataRoot.TrimEnd('/')) {
        throw "Invalid HostDataRoot '$HostDataRoot'. Expected a clean absolute Linux directory path below the host root without '.' or '..' segments."
    }
    if ($StorageClassName) {
        Assert-Dns1123Subdomain -Name 'StorageClassName' -Value $StorageClassName
    }
    Assert-KubernetesQuantity -Name 'HomeStorageSize' -Value $HomeStorageSize
    Assert-KubernetesQuantity -Name 'WorkspaceStorageSize' -Value $WorkspaceStorageSize
    Assert-Dns1123Label -Name 'HomePvName' -Value $homePvName
    Assert-Dns1123Label -Name 'WorkspacePvName' -Value $workspacePvName

    $trimmedRoot = $HostDataRoot.TrimEnd('/')
    $hostHomePath = "$trimmedRoot/home"
    $hostWorkspacePath = "$trimmedRoot/workspace"
}

$nodeHostnameSelector = if ($NodeName) {
    "        kubernetes.io/hostname: $(ConvertTo-YamlDoubleQuoted $NodeName)`n"
}
else {
    ''
}

$sshCapabilitiesBlock = if ($EnableSsh) {
    "            capabilities:`n              add:`n                - SYS_CHROOT`n                - AUDIT_WRITE`n"
}
else {
    ''
}

$sshContainerPortsBlock = if ($EnableSsh) {
    "          ports:`n            - name: ssh`n              containerPort: $SshPort`n              protocol: TCP`n"
}
else {
    ''
}

$sshLoadBalancerClassBlock = if ($SshLoadBalancerClass) {
    "  loadBalancerClass: $(ConvertTo-YamlDoubleQuoted $SshLoadBalancerClass)`n"
}
else {
    ''
}

$tailscaleTagsBlock = if ($TailscaleTags) {
    "    tailscale.com/tags: $(ConvertTo-YamlDoubleQuoted $TailscaleTags)`n"
}
else {
    ''
}

$tokens = @{
    SOVERAIGN_NAMESPACE                             = $Namespace
    SOVERAIGN_INSTANCE_NAME                         = $InstanceName
    SOVERAIGN_CONFIGMAP_NAME                        = $configMapName
    SOVERAIGN_SSH_SERVICE_NAME                      = $sshServiceName
    SOVERAIGN_SSH_SERVICE_TYPE                      = $SshServiceType
    SOVERAIGN_SSH_SERVICE_PORT                      = $effectiveSshServicePort.ToString()
    SOVERAIGN_SSH_PORT                              = $SshPort.ToString()
    SOVERAIGN_SSH_LOAD_BALANCER_CLASS               = $sshLoadBalancerClassBlock
    SOVERAIGN_SSH_CONTAINER_PORTS                   = $sshContainerPortsBlock
    SOVERAIGN_TAILSCALE_HOSTNAME_QUOTED             = ConvertTo-YamlDoubleQuoted $effectiveTailscaleHostname
    SOVERAIGN_TAILSCALE_TAGS_ANNOTATION             = $tailscaleTagsBlock
    SOVERAIGN_IMAGE_VERSION                         = $ImageVersion
    SOVERAIGN_TARGET_ARCH                           = $TargetArch
    SOVERAIGN_NODE_HOSTNAME_SELECTOR                = $nodeHostnameSelector
    SOVERAIGN_SSH_CAPABILITIES                      = $sshCapabilitiesBlock
    SOVERAIGN_HOME_PVC                              = $effectiveHomePvc
    SOVERAIGN_WORKSPACE_PVC                         = $effectiveWorkspacePvc
    SOVERAIGN_HOME_PV                               = $homePvName
    SOVERAIGN_WORKSPACE_PV                          = $workspacePvName
    SOVERAIGN_HOME_STORAGE_SIZE                     = $HomeStorageSize
    SOVERAIGN_WORKSPACE_STORAGE_SIZE                = $WorkspaceStorageSize
    SOVERAIGN_STORAGE_CLASS_QUOTED                  = ConvertTo-YamlDoubleQuoted $StorageClassName
    SOVERAIGN_HOST_HOME_PATH_QUOTED                 = ConvertTo-YamlDoubleQuoted $hostHomePath
    SOVERAIGN_HOST_WORKSPACE_PATH_QUOTED            = ConvertTo-YamlDoubleQuoted $hostWorkspacePath
    SOVERAIGN_NODE_NAME_QUOTED                      = ConvertTo-YamlDoubleQuoted $NodeName
    SOVERAIGN_INSTANCE_NAME_QUOTED                  = ConvertTo-YamlDoubleQuoted $InstanceName
    SOVERAIGN_AGENT_NAME_QUOTED                     = ConvertTo-YamlDoubleQuoted $AgentName
    SOVERAIGN_AGENT_DISPLAY_NAME_QUOTED             = ConvertTo-YamlDoubleQuoted $AgentDisplayName
    SOVERAIGN_GIT_USER_NAME_QUOTED                  = ConvertTo-YamlDoubleQuoted $GitUserName
    SOVERAIGN_GIT_USER_EMAIL_QUOTED                 = ConvertTo-YamlDoubleQuoted $GitUserEmail
    SOVERAIGN_TZ_QUOTED                             = ConvertTo-YamlDoubleQuoted $TimeZone
    SOVERAIGN_SSH_ENABLED_QUOTED                    = ConvertTo-YamlDoubleQuoted $(if ($EnableSsh) { 'true' } else { 'false' })
    SOVERAIGN_SSH_PORT_QUOTED                       = ConvertTo-YamlDoubleQuoted $SshPort.ToString()
    SOVERAIGN_SSH_LISTEN_ADDRESS_QUOTED             = ConvertTo-YamlDoubleQuoted $SshListenAddress
    SOVERAIGN_SSH_AUTHORIZED_KEYS_QUOTED            = ConvertTo-YamlDoubleQuoted $resolvedAuthorizedKeys
    SOVERAIGN_CODEBELT_SKILLS_ENABLED_QUOTED        = ConvertTo-YamlDoubleQuoted $(if ($DisableCodebeltSkills) { 'false' } else { 'true' })
    SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS_QUOTED = ConvertTo-YamlDoubleQuoted $SkillsRefreshIntervalSeconds.ToString()
    SOVERAIGN_CPU_REQUEST_QUOTED                    = ConvertTo-YamlDoubleQuoted $CpuRequest
    SOVERAIGN_MEMORY_REQUEST_QUOTED                 = ConvertTo-YamlDoubleQuoted $MemoryRequest
    SOVERAIGN_CPU_LIMIT_QUOTED                      = ConvertTo-YamlDoubleQuoted $CpuLimit
    SOVERAIGN_MEMORY_LIMIT_QUOTED                   = ConvertTo-YamlDoubleQuoted $MemoryLimit
}

$resolvedSourceDir = (Resolve-Path -LiteralPath $SourceDir).Path
$fullOutputDir = [System.IO.Path]::GetFullPath($OutputDir)
if ($fullOutputDir -ieq $resolvedSourceDir) {
    throw 'OutputDir must be separate from SourceDir so source templates are never overwritten in place.'
}

New-Item -ItemType Directory -Path $fullOutputDir -Force | Out-Null
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

$manifestsToRender = [System.Collections.Generic.List[string]]::new()
$manifestsToRender.Add('configmap.yml')
if ($IncludeLocalStorage) {
    $manifestsToRender.Add('local-storage.yml')
}
$manifestsToRender.Add('soveraign.yml')
if ($IncludeSshService) {
    $manifestsToRender.Add('ssh-service.yml')
}
if ($IncludeTailscaleSshService) {
    $manifestsToRender.Add('ssh-service-tailscale.yml')
}

# Every manifest file name this renderer can produce. Before writing, managed files that
# this render does not produce are removed so a reused OutputDir never keeps stale optional
# manifests (for example a previous SSH Service or local PVs) for kubectl apply -f to pick up.
# Unrelated files in OutputDir are never touched.
$managedManifestNames = @('configmap.yml', 'local-storage.yml', 'soveraign.yml', 'ssh-service.yml', 'ssh-service-tailscale.yml')

$renderedContents = [ordered]@{}
foreach ($fileName in $manifestsToRender) {
    $srcPath = Join-Path $resolvedSourceDir $fileName
    $rendered = Invoke-TemplateSubstitution -TemplatePath $srcPath -Tokens $tokens
    # If a release asset already stamped a fixed image tag in soveraign.yml and caller explicitly passed -ImageVersion,
    # replace the pinned tag cleanly so explicit overrides always work consistently.
    if ($fileName -ceq 'soveraign.yml' -and $PSBoundParameters.ContainsKey('ImageVersion')) {
        $rendered = [regex]::Replace(
            $rendered,
            '(?m)^(\s*image:\s*docker\.io/codebeltnet/soveraign:)[^\s]+$',
            "`${1}$ImageVersion"
        )
    }
    $renderedContents[$fileName] = $rendered
}

# Validate every destination path before creating staged files or backups so an existing
# directory can never be silently moved into or leave a partial render.
foreach ($fileName in $renderedContents.Keys) {
    $dstPath = Join-Path $fullOutputDir $fileName
    if (Test-Path -LiteralPath $dstPath -PathType Container) {
        throw "Cannot write rendered manifest '$fileName': destination '$dstPath' is a directory."
    }
}

$staleManifestNames = [System.Collections.Generic.List[string]]::new()
foreach ($staleName in $managedManifestNames) {
    $stalePath = Join-Path $fullOutputDir $staleName
    if (-not $renderedContents.Contains($staleName) -and (Test-Path -LiteralPath $stalePath -PathType Leaf)) {
        $staleManifestNames.Add($staleName)
    }
}

# Stage every rendered manifest as a hidden temporary file (an extension kubectl apply -f
# ignores) and back up existing managed files that will be replaced or removed before
# touching any live file. If committing or removing a stale manifest fails partway through,
# roll back all earlier changes so OutputDir never ends up with a partial render.
$stagedPaths = [ordered]@{}
$backupPaths = [ordered]@{}

$removeTempFiles = {
    param([switch]$KeepBackups)
    foreach ($p in $stagedPaths.Values) {
        if (Test-Path -LiteralPath $p -PathType Leaf) {
            Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        }
    }
    if (-not $KeepBackups) {
        foreach ($p in $backupPaths.Values) {
            if (Test-Path -LiteralPath $p -PathType Leaf) {
                Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Test-AnyPathEntry {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath $Path) {
        return $true
    }
    return ($null -ne (Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue))
}

$backupTargets = [System.Collections.Generic.List[string]]::new()
foreach ($fileName in $renderedContents.Keys) { $backupTargets.Add($fileName) }
foreach ($staleName in $staleManifestNames) { $backupTargets.Add($staleName) }

try {
    foreach ($fileName in $renderedContents.Keys) {
        $stagedPath = Join-Path $fullOutputDir ".$fileName.$PID.tmp"
        if (Test-AnyPathEntry -Path $stagedPath) {
            if (Test-Path -LiteralPath $stagedPath -PathType Container) {
                throw "Failed to write rendered manifest '$fileName' into '$fullOutputDir': staging path '$stagedPath' is a directory. Existing files were left unchanged."
            }
            throw "Failed to write rendered manifest '$fileName' into '$fullOutputDir': staging path '$stagedPath' already exists. Existing files were left unchanged."
        }
        $fs = [System.IO.File]::Open($stagedPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $stagedPaths[$fileName] = $stagedPath
        $writer = [System.IO.StreamWriter]::new($fs, $utf8NoBom)
        try {
            $writer.Write($renderedContents[$fileName])
        }
        finally {
            $writer.Dispose()
        }
    }

    foreach ($fileName in $backupTargets) {
        $dstPath = Join-Path $fullOutputDir $fileName
        if (Test-Path -LiteralPath $dstPath -PathType Leaf) {
            $backupPath = Join-Path $fullOutputDir ".$fileName.$PID.bak"
            if (Test-AnyPathEntry -Path $backupPath) {
                if (Test-Path -LiteralPath $backupPath -PathType Container) {
                    throw "Failed to back up existing manifest '$fileName' in '$fullOutputDir': backup path '$backupPath' is a directory. Existing files were left unchanged."
                }
                throw "Failed to back up existing manifest '$fileName' in '$fullOutputDir': backup path '$backupPath' already exists. Existing files were left unchanged."
            }
            [System.IO.File]::Copy($dstPath, $backupPath, $false)
            $backupPaths[$fileName] = $backupPath
        }
    }
}
catch {
    & $removeTempFiles
    throw
}

$committedNames = [System.Collections.Generic.List[string]]::new()
$removedStaleNames = [System.Collections.Generic.List[string]]::new()
$renderedPaths = [System.Collections.Generic.List[string]]::new()

try {
    foreach ($fileName in $stagedPaths.Keys) {
        $dstPath = Join-Path $fullOutputDir $fileName
        if (Test-Path -LiteralPath $dstPath -PathType Container) {
            throw "Cannot commit rendered manifest '$fileName': destination '$dstPath' is a directory."
        }
        [System.IO.File]::Move($stagedPaths[$fileName], $dstPath, $true)
        $committedNames.Add($fileName)
        $renderedPaths.Add($dstPath)
    }

    foreach ($staleName in $staleManifestNames) {
        $stalePath = Join-Path $fullOutputDir $staleName
        Remove-Item -LiteralPath $stalePath -Force
        $removedStaleNames.Add($staleName)
    }
}
catch {
    $commitError = $_
    $rollbackErrors = [System.Collections.Generic.List[string]]::new()

    foreach ($staleName in $removedStaleNames) {
        $dstPath = Join-Path $fullOutputDir $staleName
        try {
            [System.IO.File]::Move($backupPaths[$staleName], $dstPath, $true)
        }
        catch {
            $rollbackErrors.Add("Failed to restore removed manifest '$dstPath' from backup '$($backupPaths[$staleName])': $($_.Exception.Message)")
        }
    }

    foreach ($fileName in $committedNames) {
        $dstPath = Join-Path $fullOutputDir $fileName
        try {
            if ($backupPaths.Contains($fileName)) {
                [System.IO.File]::Move($backupPaths[$fileName], $dstPath, $true)
            }
            elseif (Test-Path -LiteralPath $dstPath -PathType Leaf) {
                Remove-Item -LiteralPath $dstPath -Force
            }
        }
        catch {
            $rollbackErrors.Add("Failed to roll back manifest '$dstPath': $($_.Exception.Message)")
        }
    }

    & $removeTempFiles -KeepBackups:($rollbackErrors.Count -gt 0)

    if ($rollbackErrors.Count -gt 0) {
        throw "Failed to commit rendered manifests into '$fullOutputDir' ($($commitError.Exception.Message)), and rollback was incomplete: $($rollbackErrors -join '; '). Inspect '$fullOutputDir' and any remaining .*.$PID.bak files."
    }

    throw "Failed to commit rendered manifests into '$fullOutputDir' ($($commitError.Exception.Message)). Previous files were restored."
}

& $removeTempFiles

foreach ($staleName in $removedStaleNames) {
    $stalePath = Join-Path $fullOutputDir $staleName
    Write-Output "Removed stale managed manifest '$stalePath' not produced by this render."
}

Write-Output "Rendered $($renderedPaths.Count) Kubernetes manifest(s) into '$fullOutputDir':"
foreach ($p in $renderedPaths) {
    Write-Output "  - $p"
}
Write-Output 'Inspect the rendered YAML files before applying them with kubectl apply.'
