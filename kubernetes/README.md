# Soveraign on Kubernetes

A self-contained operator guide for deploying, configuring, connecting to, upgrading, backing up, and recovering a single-instance Soveraign digital colleague on Kubernetes using ordinary `.yml` manifests (no Helm, Kustomize, CRDs, or operators required).

Every command below is labeled with where it runs:

- **[Workstation]** - your laptop or operator machine with `kubectl` and an SSH client.
- **[Kubernetes Host]** - the Linux Kubernetes node hosting local persistent storage (only needed when using static local `PersistentVolume` directories).
- **[Soveraign Container]** - inside the running Soveraign Pod as the non-root `agent` user (`1000:1000`).

## Quick Start

Follow this path to go from a clean cluster to a running Soveraign instance pinned to exact release `v0.1.1`. See the detailed sections below for explanations, optional SSH, GitHub authentication, remote IDEs, and troubleshooting.

1. **[Workstation]** Confirm your active Kubernetes context and target Linux node (`amd64` or `arm64`):

   ```bash
   kubectl config current-context
   kubectl get nodes -o wide --show-labels
   ```

2. **[Kubernetes Host]** If using static local storage, prepare host directories owned by `1000:1000` on your target node:

   ```bash
   sudo install -d -o 1000 -g 1000 /srv/soveraign/colleague-01/home /srv/soveraign/colleague-01/workspace
   ```

3. **[Workstation]** Download the version-aligned release assets for exact release `v0.1.1` (no repository clone required):

   PowerShell 7:

   ```powershell
   $version = 'v0.1.1'
   $base = "https://github.com/codebeltnet/soveraign/releases/download/$version"
   New-Item -ItemType Directory -Path ./soveraign-k8s -Force | Out-Null
   foreach ($file in 'configmap.yml', 'local-storage.yml', 'soveraign.yml', 'ssh-service.yml', 'ssh-service-tailscale.yml', 'render-manifests.ps1') {
       Invoke-WebRequest -Uri "$base/$file" -OutFile "./soveraign-k8s/$file"
   }
   ```

   Bash:

   ```bash
   VERSION="v0.1.1"
   BASE="https://github.com/codebeltnet/soveraign/releases/download/${VERSION}"
   mkdir -p ./soveraign-k8s
   for file in configmap.yml local-storage.yml soveraign.yml ssh-service.yml ssh-service-tailscale.yml render-manifests.sh; do
       curl -fsSL "${BASE}/${file}" -o "./soveraign-k8s/${file}"
   done
   chmod +x ./soveraign-k8s/render-manifests.sh
   ```

4. **[Workstation]** Render the manifests into a separate private directory, inspect them, and apply. The target architecture is read from the selected node's `kubernetes.io/arch` label so `amd64` and `arm64` nodes both get a matching node selector:

   PowerShell 7:

   ```powershell
   $nodeName = '<your-node-name>'
   $targetArch = kubectl get node $nodeName -o jsonpath='{.metadata.labels.kubernetes\.io/arch}'   # amd64 or arm64

   ./soveraign-k8s/render-manifests.ps1 `
       -OutputDir ./rendered-colleague-01 `
       -Namespace soveraign `
       -InstanceName colleague-01 `
       -TargetArch $targetArch `
       -NodeName $nodeName `
       -AgentName colleague `
       -AgentDisplayName 'Digital Colleague' `
       -GitUserName 'Digital Colleague (Bot)' `
       -GitUserEmail 'colleague@example.invalid' `
       -IncludeLocalStorage `
       -HostDataRoot /srv/soveraign/colleague-01 `
       -EnableSsh `
       -SshAuthorizedKeysFile ~/.ssh/id_ed25519.pub

   # Inspect every rendered file before applying (keep this directory for rendered manifests only)
   Get-ChildItem ./rendered-colleague-01
   kubectl create namespace soveraign --dry-run=client -o yaml | kubectl apply -f -
   kubectl apply -f ./rendered-colleague-01
   ```

   Bash:

   ```bash
   NODE_NAME='<your-node-name>'
   TARGET_ARCH="$(kubectl get node "${NODE_NAME}" -o jsonpath='{.metadata.labels.kubernetes\.io/arch}')"   # amd64 or arm64

   ./soveraign-k8s/render-manifests.sh \
       --output-dir ./rendered-colleague-01 \
       --namespace soveraign \
       --instance-name colleague-01 \
       --target-arch "${TARGET_ARCH}" \
       --node-name "${NODE_NAME}" \
       --agent-name colleague \
       --agent-display-name 'Digital Colleague' \
       --git-user-name 'Digital Colleague (Bot)' \
       --git-user-email 'colleague@example.invalid' \
       --include-local-storage \
       --host-data-root /srv/soveraign/colleague-01 \
       --enable-ssh \
       --ssh-authorized-keys-file ~/.ssh/id_ed25519.pub

   ls -la ./rendered-colleague-01
   kubectl create namespace soveraign --dry-run=client -o yaml | kubectl apply -f -
   kubectl apply -f ./rendered-colleague-01
   ```

5. **[Workstation]** Wait for the Pod to become Ready and enter it:

   ```bash
   kubectl -n soveraign rollout status deployment/colleague-01
   kubectl -n soveraign exec -it deployment/colleague-01 -- bash
   ```

---

## 1. What Is Immutable, Ephemeral, and Persistent

Understanding the three storage layers prevents accidental data loss and clarifies what survives Pod replacement:

| Layer | Examples | Survives Pod Replacement? |
|---|---|---|
| **Immutable OCI image** | Ubuntu 26.04 LTS, .NET 10/11 SDKs, PowerShell 7, Node.js, Go, Python, `gh`, `openssh-server`, `iproute2`, `skills` CLI, `soveraign-install-runtime`, `soveraign-sync-skills` | Rebuilt identically from the pinned image version on every Pod start |
| **Ephemeral container & Pod storage** | Live processes (`tmux`, shells, AI CLI runs), `sudo apt-get` packages installed into `/usr` or `/etc`, `/home/agent/.cache` (`emptyDir`) | **No** - discarded when a Pod is deleted or replaced |
| **Persistent PVCs** (`/home/agent`, `/workspace`) | Agent identity metadata, `~/.local` AI runtimes, provider auth tokens, GitHub CLI auth, Codebelt Agentic skills (`~/.agents/skills`), SSH host keys (`~/.config/soveraign/ssh/host_keys`), `~/.ssh/authorized_keys`, shell configs, Git clones & worktrees in `/workspace` | **Yes** - reattached automatically to the replacement Pod |

Live terminal sessions and in-memory execution never survive Pod replacement. Durable files, Git commits, and runtime conversation histories under `/home/agent` and `/workspace` do survive.

## 2. Prerequisites and Cluster Selection

- A Kubernetes cluster with at least one Linux `amd64` or `arm64` node (tested on Kubernetes 1.35+ with CRI-O and containerd).
- `kubectl` configured on your workstation.
- Always check `kubectl config current-context` before applying changes so you never deploy into an unintended cluster.
- PowerShell 7 (`pwsh`) or Bash (`bash`) on your workstation to run the manifest render helper.

## 3. Persistent Storage Options

Soveraign requires two persistent volumes per instance: `/home/agent` (agent home, auth, runtimes, skills, SSH host keys) and `/workspace` (Git repositories and worktrees). `/home/agent/.cache` uses an ephemeral `emptyDir` volume so disposable build caches stay out of persistent backups.

### Option A: Statically Provisioned Local PersistentVolumes (Recommended for Single-Node Active State)

Local ext4/XFS storage on the target Kubernetes node gives predictable POSIX filesystem semantics and locking for SQLite-backed AI runtime state and active Git repositories.

1. **[Kubernetes Host]** Create the host directories owned by UID/GID `1000:1000`:

   ```bash
   sudo install -d -o 1000 -g 1000 /srv/soveraign/<instance>/home /srv/soveraign/<instance>/workspace
   ```

2. **[Workstation]** Pass `--include-local-storage` (`-IncludeLocalStorage`), `--node-name` (`-NodeName`), and `--host-data-root` (`-HostDataRoot`) when rendering manifests.

Important local-storage properties:

- **Ownership:** `soveraign-entrypoint` fixes an unwritable `/home/agent` or `/workspace` mountpoint root non-recursively via in-container `sudo` without requiring privileged init containers, and without modifying nested SSH permissions. Pre-creating directories with `1000:1000` avoids even that step.
- **Node affinity:** Local PVs pin the Pod to the specified node via `nodeAffinity`.
- **Reclaim policy:** `local-storage.yml` sets `persistentVolumeReclaimPolicy: Retain` so deleting a PVC never wipes agent data.
- **Capacity is not a quota:** A directory-backed local PV `capacity.storage` value (such as `20Gi` or `50Gi`) is a Kubernetes binding declaration, not an OS filesystem quota. Enforce real storage quotas at the host filesystem or LVM/ZFS layer if required.

### Option B: Existing Separate PersistentVolumeClaims or Dynamic StorageClass

If you already have **separate** PVCs whose roots map directly to `/home/agent` and `/workspace` (for example from a cluster StorageClass), omit `--include-local-storage` and pass `--home-pvc <name>` and `--workspace-pvc <name>` when rendering.

> [!IMPORTANT]
> If you are upgrading from an earlier v0.1.0 pilot that used a **single retained PVC** mounted with `subPath: home` and `subPath: workspace` (for example `<instance>-data`), do **not** pass that single PVC to both `--home-pvc` and `--workspace-pvc`. Follow the [Non-Destructive Migration from a v0.1.0 Single-PVC (`subPath`) / Legacy-Selector Pilot](#non-destructive-migration-from-a-v010-single-pvc-subpath--legacy-selector-pilot) procedure in Section 12 instead.

### Note on Network Filesystems (NFS / SMB / Distributed Storage)

Network filesystems are not categorically prohibited, but active agent state includes SQLite databases, frequent small-file metadata writes, Git index locks, and OAuth token refreshes. Some network storage implementations exhibit file-locking, `fsync`, or latency anomalies under concurrent SQLite/Git operations. Prefer local filesystem storage for active `/home/agent` and `/workspace` state, and treat remote storage or object buckets as independent, optional backup destinations.

### Single-Instance Concurrency Guarantee

`ReadWriteOnce` access mode allows **multiple Pods on the same node** to mount the same volume simultaneously during a default Kubernetes `RollingUpdate`. `soveraign.yml` therefore enforces `replicas: 1` and `strategy.type: Recreate` so Kubernetes terminates the existing Pod completely before starting its replacement. Never scale a Soveraign Deployment above `1` or attach the same `/home/agent` PVC to two Deployments.

## 4. Configuration, ConfigMaps, and Manifest Parameterization

### How Kubernetes ConfigMaps Work Here

- **What `configmap.yml` contains:** Non-sensitive application-level environment variables (`SOVERAIGN_INSTANCE_NAME`, `SOVERAIGN_AGENT_NAME`, `SOVERAIGN_AGENT_DISPLAY_NAME`, `SOVERAIGN_GIT_USER_NAME`, `SOVERAIGN_GIT_USER_EMAIL`, `TZ`, optional SSH settings, and Codebelt skills settings).
- **Declarative Git identity and `git-visual-commits` compatibility:** Set **both** `SOVERAIGN_GIT_USER_NAME` and `SOVERAIGN_GIT_USER_EMAIL` to the dedicated digital colleague's identity (never the human operator's). On every startup, `soveraign-entrypoint` idempotently reconciles global `user.name`, `user.email`, and the `git bot` alias (`alias.bot`, required by Codebelt Agentic's `git-visual-commits` skill) directly in `/home/agent/.gitconfig` while preserving unrelated Git settings, aliases, and operator customizations. You never need to configure Git identity or `alias.bot` manually after declarative deployment. If conflicting Git identity configuration exists (for example an unmanaged conflicting entry in `~/.gitconfig`, duplicate keys, an overriding `include.path`, or conflicting `GIT_AUTHOR_*`/`GIT_COMMITTER_*` variables), startup fails fast with a clear diagnostic error rather than silently misattributing commits. Keep GitHub CLI authentication (`gh auth login`) separate from Git commit attribution.
- **How `soveraign.yml` consumes it:** The Deployment mounts the ConfigMap via `envFrom: [{ configMapRef: ... }]`, populating the exact same Soveraign environment variables documented in [docs/compatibility.md](../docs/compatibility.md).
- **Never store secrets in a ConfigMap:** ConfigMaps are stored unencrypted in etcd by default and are visible to anyone with ConfigMap read access. Never put API keys, OAuth tokens, passwords, or private SSH keys in `configmap.yml`. Only SSH *public* keys (`*.pub`) belong in `SOVERAIGN_SSH_AUTHORIZED_KEYS`. If you genuinely need to inject a secret environment variable, create a native Kubernetes `Secret` out-of-band and reference it explicitly.
- **When changes take effect:** Updating a ConfigMap does not update environment variables inside an already-running container. After `kubectl apply -f ./rendered/configmap.yml`, replace the Pod cleanly with `kubectl -n <namespace> rollout restart deployment/<instance>`.

### Placeholder Rendering and Validation

Infrastructure fields that cannot come from a ConfigMap (namespace, resource names, PVC names, node placement, exact image version, resource limits, and conditional SSH capabilities) use explicit `{{PLACEHOLDER}}` tokens rendered by `render-manifests.ps1` (PowerShell 7) or `render-manifests.sh` (Bash).

The render scripts:

- Validate every parameter (DNS-1123 label names, DNS-1123 subdomain node and StorageClass names, exact SemVer 2.0.0 or digest image versions, valid `amd64`/`arm64` arch, Kubernetes quantities including every binary and decimal SI suffix (`n`, `u`, `m`, `k`, `M`, `Gi`, ...) and decimal exponents such as `1e3`, IPv4/IPv6 address literals for the SSH listen address, valid SSH public keys).
- Reject floating tags such as `latest`, malformed inputs, private SSH keys (`BEGIN ... PRIVATE KEY`), host data roots that resolve to the host root (`/`, `//`) or contain `.`/`..` segments, loopback listen addresses in any spelling when an SSH Service is requested, and any unresolved `{{...}}` placeholders.
- Quote YAML string values safely to prevent YAML injection and preserve types.
- Add `SYS_CHROOT` and `AUDIT_WRITE` capabilities **only** when `--enable-ssh` (`-EnableSsh`) is requested.
- Write complete manifests into a separate output directory so you can inspect and version your private deployment outside this repository before running `kubectl apply`. When an output directory is reused, renderer-managed manifests that the current render does not produce (for example a previous `ssh-service.yml` or `local-storage.yml`) are removed, and all current manifests are written before any stale one is deleted, so a failed render leaves the previous files in place. Unrelated files are left untouched, but `kubectl apply -f <dir>` applies **every** `.yml`, `.yaml`, and `.json` file in that directory. Render each instance into its own dedicated directory that holds nothing else, or apply only the named rendered manifests (for example `kubectl apply -f ./rendered/configmap.yml -f ./rendered/soveraign.yml`). Removing a file does not delete the resource from the cluster: delete a previously applied optional resource explicitly with `kubectl delete`.

## 5. Kubernetes DNS Compatibility (`ndots: 1`)

`soveraign.yml` includes Pod-specific DNS configuration:

```yaml
dnsConfig:
  options:
    - name: ndots
      value: "1"
```

During the v0.1.0 pilot on Kubernetes with default `ndots: 5`, OpenAI Codex CLI authentication and inference connections failed on DNS resolution while ordinary tools succeeded; setting `ndots: "1"` on the Pod resolved those failures empirically. The exact upstream resolver defect in Codex or its underlying runtime has not been conclusively isolated, so Soveraign applies the minimal Pod-scoped `ndots: "1"` setting without altering cluster-wide DNS, disabling IPv6, hard-coding provider IP addresses, or weakening TLS verification.

## 6. Optional Native SSH Connectivity

OpenSSH Server (`openssh-server`) and `iproute2` are included in the base image, and **SSH is disabled by default** (`SOVERAIGN_SSH_ENABLED="false"`).

When enabled (`--enable-ssh` / `-EnableSsh`):

- `soveraign-entrypoint` generates a persistent instance `ed25519` host key once in `/home/agent/.config/soveraign/ssh/host_keys` (`0600 root:root` private key, `0644` public key) and preserves it across Pod replacements. Existing compatible pilot keys under `~/.ssh/host_keys` or `~/.ssh` (both `ssh_host_*_key` and `sshd_host_*_key` naming conventions) are automatically preserved.
- Declarative public keys from `SOVERAIGN_SSH_AUTHORIZED_KEYS` are merged cleanly inside managed markers in `~/.ssh/authorized_keys`, preserving any manually added keys.
- `sshd` binds strictly to loopback (`127.0.0.1:2222` by default for `kubectl port-forward`), or to an explicit network-accessible address (such as `0.0.0.0`) when paired with an optional private Kubernetes Service (`ssh-service.yml` or `ssh-service-tailscale.yml`). It allows only `agent`, requires public-key authentication (`PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PermitRootLogin no`), keeps privilege separation enabled, supports interactive PTYs, non-interactive commands, SFTP, and local/Unix-socket forwarding for remote IDEs, and runs in foreground under `tini` so failures propagate immediately to `kubectl logs` and Pod status.

### Durable Private SSH Connectivity Options

Retain `kubectl port-forward` as your zero-additional-infrastructure fallback and diagnostic path, or configure a durable private SSH endpoint once in `~/.ssh/config` and Orca (see the complete guide in [docs/remote-connectivity.md](../docs/remote-connectivity.md)):

- **Zero-infrastructure fallback (`kubectl port-forward`):** Default loopback `SOVERAIGN_SSH_LISTEN_ADDRESS="127.0.0.1"` with no Kubernetes Service.
- **Private LAN / LoadBalancer / WireGuard VPN (`ssh-service.yml`):** Render with `--enable-ssh --ssh-listen-address 0.0.0.0 --include-ssh-service --ssh-service-type LoadBalancer` (or `ClusterIP`/`NodePort` behind an existing WireGuard VPN). Confirm your LoadBalancer allocates private addresses only and enforce firewall/NetworkPolicy restrictions.
- **Optional Tailscale Kubernetes Operator (`ssh-service-tailscale.yml`):** Render with `--enable-ssh --ssh-listen-address 0.0.0.0 --include-tailscale-ssh-service --tailscale-hostname colleague-01 --tailscale-tags tag:soveraign-ssh`. Uses Tailscale's officially supported Layer-3 TCP `loadBalancerClass: tailscale` exposure with Tailscale ACLs. Tailscale stays strictly outside the Soveraign image, and **Tailscale Funnel is never used**.

### CRI-O Capabilities and Pod Security Admission

Pilot verification on Kubernetes with CRI-O established that non-privileged OpenSSH requires exactly two additional capabilities when SSH is enabled:

- `SYS_CHROOT`: required for OpenSSH privilege separation (`chroot("/run/sshd")`). Without it, connections fail with `chroot("/run/sshd"): Operation not permitted [preauth]`.
- `AUDIT_WRITE`: required by PAM session/PTY allocation under CRI-O. Without it, interactive sessions fail with `linux_audit_write_entry failed: Operation not permitted`.

**Pod Security Standards note:** Soveraign runs `privileged: false` with `runAsNonRoot: true` and `runAsUser: 1000`, but intentionally sets `allowPrivilegeEscalation: true` (for passwordless in-container `sudo`) and adds `SYS_CHROOT` + `AUDIT_WRITE` when SSH is enabled. This operating model is **not** compatible with the Kubernetes `Restricted` Pod Security Standard (and `SYS_CHROOT` / `AUDIT_WRITE` exceed the `Baseline` default capability allowlist in strict PSA enforcement). Ensure the target namespace uses an appropriate Pod Security Admission policy (`privileged` or explicit policy allowance) rather than `enforce=restricted`.

### Step-by-Step Operator SSH Setup

1. **[Workstation]** Create a dedicated operator SSH key pair if you do not already have one:

   ```bash
   ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_soveraign -C "operator@workstation"
   ```

   - **Private key (`~/.ssh/id_ed25519_soveraign`):** stays **only** on your workstation (`0600`). Never copy it into the container or a ConfigMap.
   - **Public key (`~/.ssh/id_ed25519_soveraign.pub`):** safe to pass to `--ssh-authorized-keys-file` or append to `/home/agent/.ssh/authorized_keys`.

2. **[Workstation]** Verify the instance's persistent host key fingerprint from Pod logs or `kubectl exec`:

   ```bash
   kubectl -n soveraign logs deployment/colleague-01 | grep -E 'SHA256:|Soveraign SSH'
   # Or directly inspect the public host key:
   kubectl -n soveraign exec deployment/colleague-01 -- ssh-keygen -lf /home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key.pub
   ```

3. **[Workstation]** Open a loopback-only Kubernetes port forward (keep this terminal open while connected):

   ```bash
   kubectl -n soveraign port-forward deployment/colleague-01 2222:2222
   ```

4. **[Workstation]** Add a clean entry to `~/.ssh/config` (avoids repeating long SSH flags and lets remote IDEs connect by host alias):

   ```sshconfig
   Host soveraign-colleague-01
     HostName 127.0.0.1
     Port 2222
     User agent
     IdentityFile ~/.ssh/id_ed25519_soveraign
     IdentitiesOnly yes
     ServerAliveInterval 60
     ServerAliveCountMax 3
   ```

5. **[Workstation]** Connect, verify the printed SHA256 host fingerprint matches step 2, and test both interactive and non-interactive execution:

   ```bash
   ssh soveraign-colleague-01 'whoami && uname -m && dotnet --list-sdks && pwsh -NoProfile -Command \$PSVersionTable.PSVersion.ToString()'
   ssh soveraign-colleague-01
   ```

6. **Reconnecting after Pod replacement:** Existing live SSH sessions terminate when a Pod is replaced, as expected. Because the host key persists in `/home/agent/.config/soveraign/ssh/host_keys`, new SSH and remote IDE connections succeed immediately through the same private Service endpoint (or after restarting `kubectl port-forward`) with zero `known_hosts` warnings, package reinstalls, or manual `sshd` reconfiguration.

## 7. Provision Official AI Runtimes and Complete Native Authentication

Official AI CLIs are intentionally excluded from the OCI image and installed into persistent `/home/agent/.local` via `soveraign-install-runtime` (always as `agent`, never with `sudo`).

**[Soveraign Container]**:

```bash
# Inspect available runtimes and status
soveraign-install-runtime list

# Install only the runtimes you choose (example: primary trio)
soveraign-install-runtime codex claude antigravity
# Other supported runtimes: opencode, copilot, freebuff
```

Start a persistent `tmux` session before authenticating or starting engineering tasks:

```bash
tmux new-session -A -s work
```

Complete native headless authentication inside `tmux` (see [docs/runtimes.md](../docs/runtimes.md) for details and provider terms):

| Runtime | Headless Login Command | Verification Command |
|---|---|---|
| **Codex** (`codex`) | `codex login --device-auth` | `codex login status` |
| **Claude Code** (`claude`) | `claude auth login` | `claude auth status --text` |
| **Antigravity** (`agy`) | `agy` (interactive hosted-callback code paste) | Interactive prompt / `agy --version` |
| **OpenCode** (`opencode`) | `opencode` | Interactive provider status |
| **Copilot CLI** (`copilot`) | `copilot` | Interactive GitHub auth status |
| **Freebuff** (`freebuff`) | `freebuff` | Interactive login status |

Distinguish three verification stages:

1. **Installation:** executable resolves under `/home/agent/.local` and prints `--version`.
2. **Authentication:** runtime reports an authenticated account without errors.
3. **Live inference and engineering execution:** runtime completes an actual prompt and workspace engineering task (build/test).

### Codex Bubblewrap Warning Note

Codex may emit a warning when system `bubblewrap` is not installed. Empirical testing under unprivileged Docker and Kubernetes containers confirms that even when system `bubblewrap` is installed, nested user/mount namespace creation fails with `Operation not permitted` under default container seccomp without `CAP_SYS_ADMIN` or `privileged: true`. Soveraign deliberately does not install `bubblewrap` or weaken container isolation merely to silence the warning; the container and host/VM boundary are the real isolation layer.

## 8. Codebelt Agentic Skills Provisioning and Maintenance

By default (`SOVERAIGN_CODEBELT_SKILLS_ENABLED="true"`), every Soveraign instance provisions the maintained [Codebelt Agentic](https://github.com/codebeltnet/agentic) skills (including `agent-smith`, excluding deprecated skills such as `skill-creator-agnostic`) globally into persistent `/home/agent/.agents/skills` and reconciles native discovery links for all installed runtimes (`~/.claude/skills`, `~/.gemini/config/skills`, `~/.copilot/skills`, `~/.config/opencode/skills`, and canonical `~/.agents/skills` for Codex and Freebuff).

**[Soveraign Container]**:

```bash
# Check installed commit, status, managed skill count, and synced runtimes (offline)
soveraign-sync-skills status

# Verify complete skill directory trees (including hidden files) and runtime parity (offline)
soveraign-sync-skills verify

# Explicitly refresh maintained Codebelt skills from upstream
soveraign-sync-skills refresh

# Reconcile offline after manually installing a runtime
soveraign-sync-skills reconcile
```

Operational guarantees:

- **Zero startup GitHub dependency when installed:** Once valid skills are present in `/home/agent`, ordinary Pod startup reconciles offline and never contacts GitHub.
- **Safe automatic refresh:** Interactive login shells and `soveraign-install-runtime update` check whether the refresh interval (`SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS`, default `86400` = 24h) has elapsed. Automatic refresh is guarded by an exclusive lock (`flock`), defers when any AI runtime process is currently executing (the deferral counts as an attempt, so the next automatic try waits a full interval), stages and SHA-256-verifies the entire tree before swapping, preserves the last known-good install on failure, and never alters operator-installed third-party skills.
- **Opt-out:** Pass `--disable-codebelt-skills` (`-DisableCodebeltSkills`) when rendering manifests (setting `SOVERAIGN_CODEBELT_SKILLS_ENABLED="false"`).

## 9. Optional GitHub Authentication and Identity Separation

If your digital colleague needs authenticated GitHub operations (cloning private repos, opening PRs, pushing branches), authenticate with GitHub CLI using the digital colleague's intended authorized GitHub account. Never copy your personal workstation credentials into the container.

**[Soveraign Container]**:

```bash
gh auth login --hostname github.com --git-protocol https --web
gh auth setup-git --hostname github.com
gh auth status --hostname github.com
```

Keep these five identities conceptually distinct:

1. **Operator SSH key (`~/.ssh/id_ed25519_soveraign`):** proves the human operator's identity to the Soveraign Pod.
2. **Soveraign SSH host key (`/home/agent/.config/soveraign/ssh/host_keys/`):** proves the Soveraign Pod's identity to the operator's SSH client.
3. **Digital colleague Git author/committer identity (`SOVERAIGN_GIT_USER_NAME` / `SOVERAIGN_GIT_USER_EMAIL`):** attributes commits and trailers to the synth.
4. **GitHub account authentication (`gh auth login`):** authorizes HTTPS Git and GitHub API actions against specific repositories.
5. **AI provider subscription authentication (`codex`, `claude`, `agy`, etc.):** authorizes model inference under the applicable provider agreement.

**Credential storage note:** In headless Linux containers without a desktop keyring daemon, `gh` stores its OAuth token in `~/.config/gh/hosts.yml` inside `/home/agent`. Protect the persistent `/home/agent` volume and encrypt all backups as secrets.

## 10. Git Workspace Conventions and Remote IDE Interoperability (Orca)

Soveraign is IDE-agnostic and uses standard SSH as the integration boundary.

### Workspace Layout Convention

Keep `/workspace` as the persistent root directory containing independent Git repository clones - **do not initialize `/workspace` itself as a Git repository**:

```text
/workspace/<organization>/<repository>
```

Example inside **[Soveraign Container]**:

```bash
mkdir -p /workspace/my-org
git clone https://github.com/my-org/my-repo.git /workspace/my-org/my-repo
```

Each execution environment maintains its own independent Git clones and worktrees (`git worktree add ...`). Never synchronize or share writable `.git` directories across hosts.

### Connecting Orca (or Another SSH-Compatible Remote IDE)

1. **[Workstation]** Ensure `kubectl -n soveraign port-forward deployment/colleague-01 2222:2222` is running and `ssh soveraign-colleague-01` succeeds.
2. **[Workstation / Orca]** Add a remote SSH host pointing to your `~/.ssh/config` alias (`soveraign-colleague-01`). Allow Orca to provision its managed remote server into `/home/agent`.
3. **[Workstation / Orca]** Associate your remote project with the **actual Git repository directory** (for example `/workspace/my-org/my-repo`), **not** the `/workspace` root folder. A folder without `.git` opens as a plain remote folder rather than a Git-backed workspace.
4. Select the remote execution location, verify `hostname`, `uname -m`, `pwd`, `git status`, and available runtimes (`soveraign-install-runtime list`), and run a real engineering task (restore, build, test).

## 11. Verify Persistent State Across Pod Replacement

**[Workstation]**:

```bash
# Replace the Pod cleanly (Recreate terminates the old Pod before starting the new one)
kubectl -n soveraign rollout restart deployment/colleague-01
kubectl -n soveraign rollout status deployment/colleague-01
```

Re-establish `kubectl port-forward` (if using loopback port-forward) or connect directly to your durable private Kubernetes Service endpoint via SSH (existing live SSH sessions terminate during Pod replacement; new connections succeed immediately with no `known_hosts` change, no SSH reinstall, and no SSH reconfiguration). Inside **[Soveraign Container]**, confirm:

- `git config --global --get user.name`, `git config --global --get user.email`, and `git config --global --get alias.bot` match the digital colleague's declared identity, and both `git commit` and `git bot commit` attribute commits accurately.
- `soveraign-install-runtime list` shows all previously installed runtimes under `/home/agent/.local`.
- `soveraign-sync-skills verify` passes without contacting GitHub.
- Provider auth status (`codex login status`, `claude auth status --text`), `gh auth status`, and `/workspace/<org>/<repo>` remain intact.

## 12. Upgrade, Stop (Kill Switch), Backup, and Recovery

### Upgrading from v0.1.0 to v0.1.1

Existing v0.1.0 persistent `/home/agent` and `/workspace` data is fully compatible with v0.1.1, including installed runtimes, provider and GitHub authentication, SSH host keys (`ssh_host_*_key` and `sshd_host_*_key`), `authorized_keys`, Git configuration, pre-existing Codebelt Agentic skills (`~/.agents/.skill-lock.json`), and `/workspace` repositories.

**Check your existing Deployment selector and PVC mount layout before running `kubectl apply`:**

```bash
kubectl -n <namespace> get deployment/<instance> \
    -o jsonpath='selector={.spec.selector.matchLabels}{"\n"}mounts={.spec.template.spec.containers[0].volumeMounts}{"\n"}'
```

- **Already on separate PVC roots AND `app.kubernetes.io/*` selector:** Follow the **Standard In-Place Upgrade** below.
- **Single retained PVC with `subPath: home` / `subPath: workspace` (for example `<instance>-data`) and/or a legacy Deployment selector (for example `app: <instance>`):** Follow the **Non-Destructive Migration** procedure directly below. Kubernetes rejects changing `Deployment.spec.selector` in place (`field is immutable`), and `soveraign.yml` mounts separate PVC roots without `subPath`, so passing a single `subPath` PVC to both `--home-pvc` and `--workspace-pvc` would mount the parent directory containing `home/` and `workspace/` directly at both `/home/agent` and `/workspace`.

#### Standard In-Place Upgrade (Separate PVC Roots + Standard Selector)

1. Back up `/home/agent` and `/workspace` first (see below).
2. Render the v0.1.1 manifests into a **new** output directory (for example `./rendered-colleague-01-v0.1.1`) pointing to your **existing** namespace, instance name, and separate PVC names (`--home-pvc`, `--workspace-pvc`), omitting `--include-local-storage` if your PVs/PVCs already exist. Keep the previously rendered v0.1.0 directory unchanged for rollback.
3. Inspect the rendered YAML (`kubectl diff -f ./rendered-colleague-01-v0.1.1`).
4. Apply (`kubectl apply -f ./rendered-colleague-01-v0.1.1`). Because `strategy.type: Recreate` is configured, Kubernetes stops the v0.1.0 Pod before starting the v0.1.1 Pod against the same PVCs.
5. Reconnect and verify existing runtimes, auth, GitHub credentials, SSH host keys, skills (`soveraign-sync-skills verify`), and repositories are preserved without reauthentication.
6. To roll back if needed, re-apply the previous release's ConfigMap and Deployment **together** from the retained v0.1.0 directory (or re-render them with the v0.1.0 release assets): `kubectl apply -f ./rendered-colleague-01-v0.1.0`. `kubectl apply -f <dir>` processes files in lexical order, so `configmap.yml` is updated before `soveraign.yml` replaces the Pod. Do not rely on `kubectl rollout undo` alone: it reverts only the Deployment's Pod template and leaves the v0.1.1 ConfigMap in place, so the old image would start with v0.1.1 environment settings. Delete any optional resources the v0.1.1 render added that the previous render does not contain (for example `kubectl -n soveraign delete service colleague-01-ssh`).

#### Non-Destructive Migration from a v0.1.0 Single-PVC (`subPath`) / Legacy-Selector Pilot

Use this procedure to migrate an existing v0.1.0 pilot deployment (for example a single retained PVC `<old-data-pvc>` mounted with `subPath: home` at `/home/agent` and `subPath: workspace` at `/workspace`, and/or a legacy Deployment selector such as `app: <old-deployment>`) onto the generic v0.1.1 manifests without losing data, runtimes, credentials, SSH host identity, Git config, or repositories.

##### Phase 1: Snapshot Pre-Migration Resources and Verify `Retain` Policy

1. **[Workstation]** Export the existing Deployment, PVC, and PV manifests into a private directory outside the repository, confirm the PV reclaim policy, and record the current Git identity and SSH host key fingerprint:

   ```bash
   mkdir -p ./pre-v0.1.1-backup
   kubectl -n <namespace> get deployment <old-deployment> -o yaml > ./pre-v0.1.1-backup/deployment.yml
   kubectl -n <namespace> get pvc <old-data-pvc> -o yaml > ./pre-v0.1.1-backup/pvc.yml
   OLD_PV="$(kubectl -n <namespace> get pvc <old-data-pvc> -o jsonpath='{.spec.volumeName}')"
   kubectl get pv "${OLD_PV}" -o yaml > ./pre-v0.1.1-backup/pv.yml

   # Verify reclaim policy and check whether the PV is a static local PV
   kubectl get pv "${OLD_PV}" -o jsonpath='reclaim={.spec.persistentVolumeReclaimPolicy} localPath={.spec.local.path}{"\n"}'

   # Record existing global Git identity and SSH host key fingerprint for post-migration verification
   kubectl -n <namespace> exec deployment/<old-deployment> -- bash -lc '
     git config --global --list || true
     for k in \
       /home/agent/.config/soveraign/ssh/host_keys/ssh_host_*_key.pub \
       /home/agent/.ssh/host_keys/ssh_host_*_key.pub \
       /home/agent/.ssh/ssh_host_*_key.pub \
       /home/agent/.ssh/sshd_host_*_key.pub; do
       [ -r "$k" ] && ssh-keygen -lf "$k"
     done
   '
   ```

   > [!IMPORTANT]
   > Confirm `reclaim=Retain` before deleting any PVC or PV object. If the existing PV is not `Retain`, patch it first (`kubectl patch pv "${OLD_PV}" -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'`) or use **Path B** (which keeps `<old-data-pvc>` untouched).

##### Phase 2: Scale Down Cleanly and Take a File-First Backup

2. **[Workstation]** Scale the existing Deployment to `0` and wait until its Pod terminates completely so SQLite databases, OAuth tokens, and Git repositories are quiescent:

   ```bash
   kubectl -n <namespace> scale deployment/<old-deployment> --replicas=0
   kubectl -n <namespace> wait --for=delete pod -l app=<old-deployment> --timeout=60s
   ```

   *(Replace `-l app=<old-deployment>` with your existing Deployment's selector labels if different.)*

3. **[Kubernetes Host]** (When using a static local PV) Create a verified file-first backup archive of `<host-data-root>/home` and `<host-data-root>/workspace` while the Pod is stopped:

   ```bash
   sudo tar --numeric-owner -czpf "/var/backups/soveraign-<instance>-pre-v0.1.1-$(date -u +%Y%m%dT%H%M%SZ).tar.gz" \
       -C <host-data-root> home workspace
   ```

##### Phase 3: Migrate Storage and Replace the Immutable Deployment Selector

Choose **Path A** if your existing PV is a static local `Retain` PV whose `local.path` (`<host-data-root>`) already contains `home/` and `workspace/` subdirectories, or **Path B** if your existing single PVC is backed by a dynamic/CSI StorageClass (or you prefer to leave `<old-data-pvc>` completely untouched as a rollback volume).

###### Path A: Static Local `Retain` PV (Zero-Copy Transition to Separate PVC Roots)

Because `<host-data-root>` already contains `<host-data-root>/home` and `<host-data-root>/workspace`, Soveraign's generic `local-storage.yml` binds directly to those exact existing directories without copying data.

1. **[Workstation]** After verifying `reclaim=Retain` and the Phase 2 backup, delete the old Deployment (resolving the immutable `spec.selector`), delete the old single PVC, and delete the old `Retain` PV Kubernetes API object (**host files under `<host-data-root>/home` and `<host-data-root>/workspace` remain completely untouched**):

   ```bash
   kubectl -n <namespace> delete deployment <old-deployment>
   kubectl -n <namespace> delete pvc <old-data-pvc>
   kubectl delete pv "${OLD_PV}"
   ```

2. **[Workstation]** Render the generic `v0.1.1` manifests into a dedicated output directory pointing to the **same** `--host-data-root` and matching the existing Git identity recorded in Phase 1 (or omit both `--git-user-name` and `--git-user-email` if you manage `~/.gitconfig` manually):

   ```bash
   NODE_NAME='<your-node-name>'
   TARGET_ARCH="$(kubectl get node "${NODE_NAME}" -o jsonpath='{.metadata.labels.kubernetes\.io/arch}')"

   ./soveraign-k8s/render-manifests.sh \
       --output-dir ./rendered-<instance>-v0.1.1 \
       --namespace <namespace> \
       --instance-name <instance> \
       --target-arch "${TARGET_ARCH}" \
       --node-name "${NODE_NAME}" \
       --agent-name <agent-name> \
       --agent-display-name '<agent-display-name>' \
       --git-user-name '<existing-git-user-name>' \
       --git-user-email '<existing-git-user-email>' \
       --timezone '<existing-tz>' \
       --include-local-storage \
       --host-data-root <host-data-root> \
       --enable-ssh \
       --ssh-authorized-keys-file ~/.ssh/<operator-key>.pub
   ```

   *(Add `--ssh-listen-address 0.0.0.0 --include-ssh-service ...` or `--include-tailscale-ssh-service ...` if exposing a private SSH Service. On Windows, run `./soveraign-k8s/render-manifests.ps1` with the equivalent PowerShell parameters.)*

3. **[Workstation]** Inspect the rendered YAML, apply, and wait for rollout:

   ```bash
   ls -la ./rendered-<instance>-v0.1.1
   kubectl apply -f ./rendered-<instance>-v0.1.1
   kubectl -n <namespace> rollout status deployment/<instance>
   ```

###### Path B: Dynamic / Non-Local Single `subPath` PVC (Non-Destructive Copy Migration)

When `<old-data-pvc>` is backed by a dynamic/CSI StorageClass (or you want to retain `<old-data-pvc>` untouched for instant rollback):

1. **[Workstation]** Create two new empty PVCs (`<instance>-home` and `<instance>-workspace`) using your cluster StorageClass.
2. **[Workstation]** Run a one-shot migration Pod mounting `<old-data-pvc>` **read-only** and copying `home/` and `workspace/` into the two new PVCs with `sudo -n tar --numeric-owner` (using the same non-root `1000:1000` security context as `soveraign.yml` while preserving both `1000:1000` agent files and `0600 root:root` SSH host keys, symlinks, and hidden files):

   ```yaml
   # Save to ./migrate-pvc.yml, substitute placeholders, apply, wait for Succeeded, then delete the Pod.
   apiVersion: v1
   kind: Pod
   metadata:
     name: soveraign-pvc-migrate
     namespace: <namespace>
   spec:
     restartPolicy: Never
     automountServiceAccountToken: false
     nodeSelector:
       kubernetes.io/os: linux
       kubernetes.io/arch: <target-arch>
     containers:
       - name: migrate
         image: docker.io/codebeltnet/soveraign:0.1.1
         imagePullPolicy: IfNotPresent
         securityContext:
           privileged: false
           allowPrivilegeEscalation: true
           runAsUser: 1000
           runAsGroup: 1000
           runAsNonRoot: true
         command:
           - /bin/bash
           - -euo
           - pipefail
           - -c
           - |
             test -d /source/home && test -d /source/workspace
             test -z "$(find /target/home -mindepth 1 -maxdepth 1 ! -name 'lost+found' -print)"
             test -z "$(find /target/workspace -mindepth 1 -maxdepth 1 ! -name 'lost+found' -print)"
             sudo -n tar --numeric-owner -C /source/home -cf - . | sudo -n tar --numeric-owner -C /target/home -xpf -
             sudo -n tar --numeric-owner -C /source/workspace -cf - . | sudo -n tar --numeric-owner -C /target/workspace -xpf -
             sudo -n chown 1000:1000 /target/home /target/workspace
             echo "MIGRATION_COPY_OK"
         volumeMounts:
           - name: old-data
             mountPath: /source
             readOnly: true
           - name: new-home
             mountPath: /target/home
           - name: new-workspace
             mountPath: /target/workspace
     volumes:
       - name: old-data
         persistentVolumeClaim:
           claimName: <old-data-pvc>
           readOnly: true
       - name: new-home
         persistentVolumeClaim:
           claimName: <instance>-home
       - name: new-workspace
         persistentVolumeClaim:
           claimName: <instance>-workspace
   ```

   ```bash
   kubectl apply -f ./migrate-pvc.yml
   kubectl -n <namespace> wait --for=jsonpath='{.status.phase}'=Succeeded pod/soveraign-pvc-migrate --timeout=600s
   kubectl -n <namespace> logs pod/soveraign-pvc-migrate
   kubectl -n <namespace> delete pod soveraign-pvc-migrate
   ```

3. **[Workstation]** Delete the old Deployment (`kubectl -n <namespace> delete deployment <old-deployment>`), keeping `<old-data-pvc>` intact until post-migration verification succeeds.
4. **[Workstation]** Render the generic `v0.1.1` manifests **without** `--include-local-storage`, passing `--home-pvc <instance>-home --workspace-pvc <instance>-workspace` (plus your instance, Git identity, and SSH flags), inspect, and apply:

   ```bash
   kubectl apply -f ./rendered-<instance>-v0.1.1
   kubectl -n <namespace> rollout status deployment/<instance>
   ```

5. Only after Phase 4 verification passes completely, optionally back up and delete `<old-data-pvc>`.

*(Note: If your existing pilot already has **two separate PVCs** whose roots map directly to `/home/agent` and `/workspace`, and differs **only** in its legacy `Deployment.spec.selector`, simply run Phase 1, Phase 2, delete the old Deployment (`kubectl -n <namespace> delete deployment <old-deployment>` — leaving both existing PVCs untouched), and apply the rendered v0.1.1 manifests with `--home-pvc` and `--workspace-pvc`.)*

##### Phase 4: Verify Preserved State

**[Workstation / Soveraign Container]** Verify every persistent surface before retiring backups:

```bash
kubectl -n <namespace> exec deployment/<instance> -- bash -lc '
  set -euo pipefail
  df -h /home/agent /workspace /home/agent/.cache
  if [[ "${SOVERAIGN_SSH_ENABLED:-false}" =~ ^(1|true|TRUE|yes|YES|on|ON)$ ]]; then
    ssh-keygen -lf /home/agent/.config/soveraign/ssh/host_keys/ssh_host_ed25519_key.pub
  fi
  soveraign-install-runtime list
  git config --global --list
  soveraign-sync-skills status
  soveraign-sync-skills verify
  ls -la /workspace
'
```

Confirm:

- **SSH host identity:** The SHA256 fingerprint matches Phase 1 identically (existing `ssh_host_*_key` and pilot `sshd_host_*_key` keys under `~/.ssh` are preserved automatically), existing `~/.ssh/authorized_keys` remain accepted, and `ssh` reconnects without `known_hosts` warnings.
- **Runtimes & authentication:** Previously installed runtimes under `/home/agent/.local`, provider auth (`codex login status`, `claude auth status --text`, etc.), and `gh auth status --hostname github.com` work without reauthentication.
- **Git identity & `git-visual-commits`:** `user.name`, `user.email`, `alias.bot`, and `gh` credential helpers are intact, and both `git commit` and `git bot commit` attribute commits accurately.
- **Codebelt Agentic skills:** Pre-existing `codebeltnet/agentic` skills recorded in `~/.agents/.skill-lock.json` and relative runtime symlinks are adopted cleanly into `skills-state.json` while third-party skills remain untouched.
- **Repositories:** Git clones and worktrees under `/workspace/<org>/<repo>` are intact.

##### Phase 5: Deterministic Rollback (If Needed)

1. **[Workstation]** Scale down and remove the `v0.1.1` Deployment (and any newly added `configmap.yml` / optional SSH Service):
   ```bash
   kubectl -n <namespace> scale deployment/<instance> --replicas=0
   kubectl -n <namespace> wait --for=delete pod -l app.kubernetes.io/instance=<instance> --timeout=60s
   kubectl delete -f ./rendered-<instance>-v0.1.1
   ```
   *(For **Path A**, deleting `local-storage.yml` removes only the two new PVC and `Retain` PV API objects; host files under `<host-data-root>/home` and `<host-data-root>/workspace` remain untouched. Any prior host files inside `<host-data-root>/home/.cache` were only shadowed by `emptyDir`, never deleted.)*
2. **[Workstation]** Re-apply your original v0.1.0 PV/PVC (Path A only; Path B never modified `<old-data-pvc>`) and original v0.1.0 Deployment manifest (using your original manifest files, or stripping server-assigned `metadata.uid`, `metadata.resourceVersion`, `metadata.creationTimestamp`, `status`, and `spec.claimRef.uid` from `./pre-v0.1.1-backup/*.yml`), and confirm the v0.1.0 Pod returns `Ready`.

### Operator-Controlled Stop and Emergency Kill Switch

**Important:** Deleting a Pod (`kubectl delete pod ...`) does **not** stop a Kubernetes Deployment because the Deployment controller immediately creates a replacement Pod.

**[Workstation]** Durable stop / emergency kill switch:

```bash
# Durable stop: scales Deployment to 0 so Kubernetes will not recreate the Pod
kubectl -n soveraign scale deployment/colleague-01 --replicas=0
kubectl -n soveraign wait --for=delete pod -l app.kubernetes.io/instance=colleague-01 --timeout=60s

# Emergency immediate termination after scaling to 0 (if a runaway process ignores SIGTERM)
kubectl -n soveraign delete pod -l app.kubernetes.io/instance=colleague-01 --grace-period=0 --force

# Resume later when authorized
kubectl -n soveraign scale deployment/colleague-01 --replicas=1
```

### File-First Backup and Isolated Recovery

Always scale the Deployment to `0` before backing up so SQLite databases, auth files, and Git objects are consistent.

**[Kubernetes Host]** (for local PV directories):

```bash
# 1. Scale Deployment to 0 from workstation first, then archive on the host:
sudo tar --numeric-owner -czpf "/var/backups/soveraign-colleague-01-$(date -u +%Y%m%dT%H%M%SZ).tar.gz" \
    -C /srv/soveraign/colleague-01 home workspace
# Encrypt off-host copies (archive contains OAuth tokens, gh auth, SSH host keys, and history)
```

**Isolated recovery drill (never overwrite a live instance):**

1. Create a fresh directory root (for example `/srv/soveraign/colleague-restore-test`) with `home` and `workspace` subdirs.
2. Extract the archive with `sudo tar --numeric-owner -xzpf <archive>.tar.gz -C /srv/soveraign/colleague-restore-test`.
3. Render manifests with a new `--instance-name colleague-restore-test` and `--host-data-root /srv/soveraign/colleague-restore-test`, apply, and verify restored files, permissions, runtimes, and skills independently before replacing any production instance.

## 13. Troubleshooting Pilot Failure Modes

| Symptom | Likely Cause | Diagnostic / Resolution |
|---|---|---|
| Codex auth or inference fails with DNS errors | Pod missing `dnsConfig.options[ndots=1]` | Check `kubectl -n <ns> get pod <pod> -o yaml \| grep -A3 dnsConfig` and apply rendered `soveraign.yml`. |
| SSH fails with `chroot("/run/sshd"): Operation not permitted [preauth]` | Missing `SYS_CHROOT` capability on CRI-O | Re-render with `--enable-ssh` (`-EnableSsh`) so `SYS_CHROOT` and `AUDIT_WRITE` are present in `securityContext.capabilities.add`. |
| Non-interactive SSH works, interactive terminal fails (`linux_audit_write_entry failed`) | Missing `AUDIT_WRITE` capability on CRI-O | Re-render with `--enable-ssh` (`-EnableSsh`) and verify `AUDIT_WRITE` is added. |
| SSH connection refused on `127.0.0.1:2222` | `SOVERAIGN_SSH_ENABLED` is `false` or port-forward stopped | Check `kubectl -n <ns> logs deployment/<instance>` for `Soveraign SSH enabled` and confirm `kubectl port-forward` is active. |
| SSH works over `kubectl port-forward` but fails through a Kubernetes Service | `SOVERAIGN_SSH_LISTEN_ADDRESS` is still `127.0.0.1` or firewall/NetworkPolicy blocks traffic | Re-render with `--ssh-listen-address 0.0.0.0` alongside `--include-ssh-service` or `--include-tailscale-ssh-service`, verify `kubectl -n <ns> get endpoints <instance>-ssh`, and check firewall/NetworkPolicy/VPN ACL rules. |
| Pod exits on startup with `Conflicting global Git identity` or `Incomplete declarative Git identity` | Only one of `SOVERAIGN_GIT_USER_NAME` / `SOVERAIGN_GIT_USER_EMAIL` is set, or an unmanaged `~/.gitconfig` / `include.path` / `GIT_AUTHOR_*` value disagrees | Set both `SOVERAIGN_GIT_USER_NAME` and `SOVERAIGN_GIT_USER_EMAIL` in `configmap.yml`, and remove or align the conflicting entry in `/home/agent/.gitconfig` or environment variables. |
| `Permission denied (publickey)` | Public key missing or wrong permissions on `~/.ssh` | Confirm `~/.ssh` is `0700`, `~/.ssh/authorized_keys` is `0600` owned by `1000:1000`, and your public key is present. |
| Pod stuck in `Pending` | Local PV node name or host directory mismatch | Run `kubectl -n <ns> describe pod -l app.kubernetes.io/instance=<instance>` and verify `nodeAffinity` matches `kubectl get nodes` and PVCs are `Bound`. |
| Orca opens a plain folder instead of Git repo | Project path pointed to `/workspace` instead of a Git checkout | Clone into `/workspace/<org>/<repo>` and open `/workspace/<org>/<repo>` in Orca. |
| Skills missing after installing a new runtime | Runtime installed outside `soveraign-install-runtime` | Run `soveraign-sync-skills reconcile` and `soveraign-sync-skills verify` inside the container. |
