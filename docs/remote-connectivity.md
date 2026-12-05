# Flexible and Durable Remote SSH Connectivity

Soveraign retains `kubectl port-forward` and host loopback binding (`127.0.0.1:2222`) as secure, zero-additional-infrastructure defaults and diagnostic mechanisms, while supporting durable private SSH connectivity across Kubernetes and Docker Compose (including Linux AMD64 containers via Docker Desktop on Windows).

The desired daily workflow is a **single, stable private SSH endpoint** configured once in `~/.ssh/config` and referenced from Orca or another SSH-compatible remote IDE — without requiring a continuously running workstation `kubectl port-forward` terminal, without bundling VPN software into the Soveraign image, and without exposing SSH publicly to the Internet.

## Core Security and Persistence Contract

Every remote connectivity pattern below preserves the same Soveraign operating contract:

- **Disabled by default:** OpenSSH Server (`sshd`) runs only when `SOVERAIGN_SSH_ENABLED="true"`.
- **Loopback-only secure default:** `SOVERAIGN_SSH_LISTEN_ADDRESS` defaults to `127.0.0.1` inside the container (base image, `docker/compose.yaml`, and Kubernetes manifests), and `SOVERAIGN_SSH_BIND_ADDRESS` defaults to `127.0.0.1` on the Docker host. The Compose SSH override (`compose.ssh.yml`) sets the in-container listener to `0.0.0.0` so Docker's port mapping can reach `sshd` over the container bridge, while host exposure stays governed by the loopback `SOVERAIGN_SSH_BIND_ADDRESS` default. Network-accessible host or Service binding is always an explicit operator choice.
- **Public-key authentication only:** `PermitRootLogin no`, `AllowUsers agent`, `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `AuthenticationMethods publickey`, and `StrictModes yes`.
- **Persistent instance host identity:** Host keys live in `/home/agent/.config/soveraign/ssh/host_keys` (`0600 root:root` private keys, `0644` public keys) on persistent storage, so `known_hosts` verification remains stable across Pod and container replacements.
- **VPN software stays outside the image:** Tailscale, WireGuard, IPsec, and other networking tools belong in your cluster or host infrastructure, never inside the Soveraign OCI image.
- **No public SSH exposure and never Tailscale Funnel:** Never publish TCP SSH to public internet interfaces (`0.0.0.0/0` on public WAN) and never use Tailscale Funnel.
- **Replacement session boundary:** **Existing live SSH sessions do not survive Pod or container replacement.** When a Pod or container is replaced, active TCP connections close, and new connections succeed immediately through the same private endpoint and `known_hosts` entry without reinstalling or reconfiguring SSH.

---

## 1. Kubernetes Port Forwarding (Zero-Infrastructure Fallback & Diagnostics)

`kubectl port-forward` requires no Kubernetes `Service`, LoadBalancer, or VPN overlay inside the cluster. Keep it as your zero-infrastructure baseline and diagnostic fallback.

1. Render manifests with SSH enabled and the default loopback listener (`127.0.0.1`):
   ```bash
   ./render-manifests.sh \
     --output-dir ./rendered-colleague-01 \
     --namespace soveraign \
     --instance-name colleague-01 \
     --enable-ssh \
     --ssh-authorized-keys-file ~/.ssh/id_ed25519_soveraign.pub
   ```
2. Open a loopback-only tunnel from your workstation:
   ```bash
   kubectl -n soveraign port-forward deployment/colleague-01 2222:2222
   ```
3. Connect to `127.0.0.1:2222` as user `agent`.

Use this path whenever diagnosing Service routing, VPN issues, or firewall rules: if `kubectl port-forward` succeeds while a Service endpoint fails, `sshd` inside the Pod is reachable and the issue is most likely in cluster/network routing. A successful port-forward proves reachability, not authentication: test authentication separately by connecting with `ssh -p 2222 agent@127.0.0.1` through the tunnel.

---

## 2. Private LAN and LoadBalancer Connectivity (Kubernetes)

For durable private connectivity on a homelab LAN, private VLAN, or private cloud VPC, expose the instance through the optional generic Kubernetes Service (`kubernetes/ssh-service.yml`) backed by an existing private `LoadBalancer` implementation (such as MetalLB, `kube-vip`, Cilium L2/BGP, or an internal-only cloud load balancer).

Because a Kubernetes `Service` forwards traffic to the Pod's network IP (not Pod loopback), you must **explicitly** configure `SOVERAIGN_SSH_LISTEN_ADDRESS="0.0.0.0"` when rendering:

PowerShell 7:

```powershell
./render-manifests.ps1 `
    -OutputDir ./rendered-colleague-01 `
    -Namespace soveraign `
    -InstanceName colleague-01 `
    -TargetArch amd64 `
    -EnableSsh `
    -SshPort 2222 `
    -SshListenAddress 0.0.0.0 `
    -SshAuthorizedKeysFile ~/.ssh/id_ed25519_soveraign.pub `
    -IncludeSshService `
    -SshServiceType LoadBalancer `
    -SshServicePort 2222
```

Bash:

```bash
./render-manifests.sh \
    --output-dir ./rendered-colleague-01 \
    --namespace soveraign \
    --instance-name colleague-01 \
    --target-arch amd64 \
    --enable-ssh \
    --ssh-port 2222 \
    --ssh-listen-address 0.0.0.0 \
    --ssh-authorized-keys-file ~/.ssh/id_ed25519_soveraign.pub \
    --include-ssh-service \
    --ssh-service-type LoadBalancer \
    --ssh-service-port 2222
```

Optional `-SshLoadBalancerClass` (`--ssh-load-balancer-class`) can target a specific private LoadBalancer controller when multiple exist.

Verify the private endpoint assigned to the Service:

```bash
kubectl -n soveraign get service colleague-01-ssh -o wide
kubectl -n soveraign get endpoints colleague-01-ssh
```

> [!IMPORTANT]
> Confirm your LoadBalancer controller allocates **RFC 1918 / private addresses only** (for example `192.168.x.x`, `10.x.x.x`, `172.16.x.x`). On managed cloud clusters (such as Oracle Cloud OKE), default `LoadBalancer` services often provision a **public** IP unless explicitly annotated for an internal private subnet — inspect your cloud provider's internal LoadBalancer annotations or prefer an operator-controlled VPN (WireGuard or Tailscale) instead.

---

## 3. Existing Operator-Controlled VPN Infrastructure (Including WireGuard)

If you already operate WireGuard, IPsec, or another private VPN connecting your workstations to your homelab or cloud VCN/VPC:

### Option A: Kubernetes `ClusterIP` or Private `LoadBalancer` Over WireGuard

1. Render `ssh-service.yml` with `-SshListenAddress 0.0.0.0`:
   - Use `-SshServiceType LoadBalancer` with a private IP reachable across your WireGuard router/gateway, **or**
   - Use `-SshServiceType ClusterIP` if your WireGuard gateway routes the Kubernetes Service CIDR privately, **or**
   - Use `-SshServiceType NodePort` if your WireGuard peers reach cluster node private IPs only through the VPN interface and node firewalls block all non-VPN ingress.
2. Restrict WireGuard peer `AllowedIPs` and gateway firewall rules so **only authorized operator workstations** can initiate TCP connections to the Soveraign Service IP and SSH port (`2222`).
3. Keep WireGuard on the VPN gateway / cluster host — never inside the Soveraign container.

### Option B: Docker Host Over WireGuard

Bind Docker's published SSH port specifically to the Docker host's WireGuard interface IP in your private `.env`:

```dotenv
SOVERAIGN_SSH_BIND_ADDRESS=10.8.0.10
SOVERAIGN_SSH_HOST_PORT=2222
SOVERAIGN_SSH_PORT=2222
```

Start with `compose.ssh.yml`:

```bash
# From GitHub Release assets:
docker compose -f compose.yml -f compose.ssh.yml --env-file .env up -d
# From a repository checkout:
docker compose -f docker/compose.yaml -f examples/compose.ssh.yml --env-file .env up -d
```

The SSH port is reachable exclusively over the WireGuard interface (`10.8.0.10:2222`) and is not bound to public NICs.

---

## 4. Optional Tailscale Connectivity

Soveraign never bundles Tailscale inside the OCI image. When you already use Tailscale as your private overlay network, use Tailscale's officially supported external integration mechanisms:

### Option A: Kubernetes via the Official Tailscale Kubernetes Operator

`kubernetes/ssh-service-tailscale.yml` uses Tailscale's officially supported Layer-3 TCP `LoadBalancer` exposure (`spec.type: LoadBalancer` + `spec.loadBalancerClass: tailscale`):

1. Ensure the official **Tailscale Kubernetes Operator** is installed and owned by your cluster administration workflow.
2. Render manifests with `-IncludeTailscaleSshService` (`--include-tailscale-ssh-service`) and explicit `-SshListenAddress 0.0.0.0`:

   PowerShell 7:
   ```powershell
   ./render-manifests.ps1 `
       -OutputDir ./rendered-colleague-01 `
       -Namespace soveraign `
       -InstanceName colleague-01 `
       -TargetArch arm64 `
       -EnableSsh `
       -SshPort 2222 `
       -SshListenAddress 0.0.0.0 `
       -SshAuthorizedKeysFile ~/.ssh/id_ed25519_soveraign.pub `
       -IncludeTailscaleSshService `
       -TailscaleHostname colleague-01 `
       -TailscaleTags tag:soveraign-ssh
   ```

   Bash:
   ```bash
   ./render-manifests.sh \
       --output-dir ./rendered-colleague-01 \
       --namespace soveraign \
       --instance-name colleague-01 \
       --target-arch arm64 \
       --enable-ssh \
       --ssh-port 2222 \
       --ssh-listen-address 0.0.0.0 \
       --ssh-authorized-keys-file ~/.ssh/id_ed25519_soveraign.pub \
       --include-tailscale-ssh-service \
       --tailscale-hostname colleague-01 \
       --tailscale-tags tag:soveraign-ssh
   ```

3. Apply the rendered manifests and confirm the Tailscale Operator assigns a private Tailnet IP / MagicDNS name to the Service:
   ```bash
   kubectl -n soveraign get service colleague-01-ssh -o wide
   ```
4. Restrict Tailnet access using explicit Tailscale ACLs / grants (example):
   ```json
   {
     "tagOwners": {
       "tag:soveraign-ssh": ["tag:k8s-operator"]
     },
     "acls": [
       {
         "action": "accept",
         "src": ["group:soveraign-operators"],
         "dst": ["tag:soveraign-ssh:2222"]
       }
     ]
   }
   ```

> [!CAUTION]
> **Never enable Tailscale Funnel** for Soveraign SSH. Funnel publishes endpoints to the public Internet and breaks Soveraign's private connectivity boundary.

### Option B: Docker Compose / Docker Desktop With Host-Level Tailscale

Run Tailscale directly on the Linux or Windows host (outside the Soveraign container):

- **Local workstation only (default):** Keep `SOVERAIGN_SSH_BIND_ADDRESS=127.0.0.1`.
- **Private Tailnet access to a remote Docker host:** Set `SOVERAIGN_SSH_BIND_ADDRESS` in your private `.env` to the host's Tailscale IPv4 address (`tailscale ip -4`, e.g., `100.x.y.z`), restrict access to TCP port `2222` in your Tailscale ACL policy, and allow TCP `2222` only on the Tailscale interface (`tailscale0` / Tailscale adapter) in the host firewall.

---

## 5. Docker Compose and Docker Desktop Connectivity Matrix

Combine the standalone release `compose.yml` (or repository `docker/compose.yaml`) with `compose.ssh.yml` (or `examples/compose.ssh.yml`):

| Access Pattern | `SOVERAIGN_SSH_BIND_ADDRESS` | `SOVERAIGN_SSH_HOST_PORT` | Host Firewall / Scope |
|---|---|---|---|
| **Localhost only (default)** | `127.0.0.1` | `2222` (or unique per instance) | Reachable only from the local host / Windows workstation |
| **Private LAN** | `<host-private-lan-ip>` (e.g. `192.168.10.25`) | `2222` | Allow TCP `2222` only from authorized LAN operator IPs; block WAN |
| **Host-level VPN (WireGuard / Tailscale)** | `<host-vpn-ip>` (e.g. `10.8.0.10` or `100.x.y.z`) | `2222` | Allow TCP `2222` only on VPN interface + VPN ACLs |

When running multiple Soveraign instances on the same host, assign each instance a unique `SOVERAIGN_INSTANCE_NAME` and a distinct `SOVERAIGN_SSH_HOST_PORT` (for example `2222`, `2223`).

---

## 6. Standard SSH Client Configuration and Remote IDE Integration (Orca)

Configure a single durable host entry once in `~/.ssh/config` on your workstation (Linux, macOS, or Windows `%USERPROFILE%\.ssh\config`):

```sshconfig
Host colleague-01
  HostName colleague-01.your-tailnet.ts.net   # or private LAN IP, WireGuard IP, or 127.0.0.1
  Port 2222
  User agent
  IdentityFile ~/.ssh/id_ed25519_soveraign
  IdentitiesOnly yes
  StrictHostKeyChecking ask
  ServerAliveInterval 60
  ServerAliveCountMax 3
```

### Verification Checklist (End-to-End Through the Private Endpoint)

1. **Verify host fingerprint first** against container/Pod logs (`SHA256:...`):
   ```bash
   # Kubernetes:
   kubectl -n soveraign logs deployment/colleague-01 | grep -E 'SHA256:|Soveraign SSH'
   # Docker Compose:
   docker logs colleague-01 | grep -E 'SHA256:|Soveraign SSH'
   ```
2. **Non-interactive command & full Soveraign `PATH`/environment:**
   ```bash
   ssh colleague-01 'whoami && hostname && uname -m && dotnet --list-sdks && pwsh -NoProfile -Command "\$PSVersionTable.PSVersion.ToString()"'
   ```
3. **Interactive PTY terminal:**
   ```bash
   ssh colleague-01
   ```
4. **SFTP file transfer:**
   ```bash
   sftp colleague-01 <<< 'ls /workspace'
   ```
5. **TCP port forwarding (required by remote IDEs):**
   ```bash
   ssh -N -L 18080:127.0.0.1:18080 colleague-01
   ```
6. **Remote IDE integration (Orca or another SSH-compatible IDE):**
   - Point Orca once at your `~/.ssh/config` host alias (`colleague-01`).
   - Open an actual Git repository checkout under `/workspace/<organization>/<repository>` rather than `/workspace` itself.
7. **Post-replacement verification:**
   - Replace the Pod (`kubectl -n soveraign rollout restart deployment/colleague-01`) or container (`docker compose ... up -d --force-recreate`).
   - Active SSH sessions close as expected during replacement.
   - Immediately open a new SSH or Orca connection to `colleague-01`: it succeeds through the same endpoint with the **identical** host key fingerprint and zero manual SSH reinstallation or reconfiguration.

---

## 7. Network Isolation, Firewall Requirements, and Access-Control Policies

Defense in depth requires network controls outside the container in addition to OpenSSH public-key authentication:

1. **Zero public ingress:** Never map Soveraign SSH to a public WAN IP, public cloud LoadBalancer, NodePort on an internet-exposed node, or Tailscale Funnel.
2. **Ingress allowlists:**
   - **Kubernetes `NetworkPolicy` (where supported by your CNI):** Allow ingress to TCP `2222` on pods labeled `app.kubernetes.io/name: soveraign, app.kubernetes.io/instance: <instance>` **only** from your ingress proxy namespace (for example `tailscale`) or trusted private operator CIDRs:
     ```yaml
     apiVersion: networking.k8s.io/v1
     kind: NetworkPolicy
     metadata:
       name: colleague-01-ssh-ingress
       namespace: soveraign
     spec:
       podSelector:
         matchLabels:
           app.kubernetes.io/name: soveraign
           app.kubernetes.io/instance: colleague-01
       policyTypes:
         - Ingress
       ingress:
         - from:
             - ipBlock:
                 cidr: 192.168.10.0/24   # Replace with your trusted operator CIDR or namespaceSelector
           ports:
             - protocol: TCP
               port: 2222
     ```
   - **Host firewalls (`nftables` / `ufw` / Windows Defender Firewall):** Explicitly restrict inbound TCP `2222` to the private LAN subnet or VPN interface/subnet only, with default-deny on WAN/untrusted interfaces.
   - **VPN ACLs:** Restrict WireGuard `AllowedIPs`/forward rules or Tailscale ACLs so only designated operator devices can reach the Soveraign SSH tag/IP on TCP `2222`.
3. **Lateral isolation:** Restrict egress from Soveraign pods/containers to prevent lateral access to cluster control planes, host hypervisors, NAS management UIs, or unrelated internal services unless explicitly authorized.
4. **Separate credentials:** Operator SSH private keys remain strictly on operator workstations (`0600`); only public keys (`*.pub`) are placed in `SOVERAIGN_SSH_AUTHORIZED_KEYS`.
