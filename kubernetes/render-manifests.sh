#!/usr/bin/env bash
set -euo pipefail
shopt -u patsub_replacement 2>/dev/null || true

# Deterministically renders Soveraign Kubernetes manifests from the sibling .yml
# templates into an output directory for operator inspection before kubectl apply.
#
# Validates all parameter values, preserves YAML types and quoting, rejects
# unresolved placeholders and accidental private-key inputs, and never applies
# changes to a cluster automatically.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

OUTPUT_DIR=""
SOURCE_DIR="${SCRIPT_DIR}"
NAMESPACE="soveraign"
INSTANCE_NAME="soveraign-agent"
IMAGE_VERSION="0.1.1"
IMAGE_VERSION_EXPLICIT=false
TARGET_ARCH="arm64"
NODE_NAME=""

AGENT_NAME="agent"
AGENT_DISPLAY_NAME="Soveraign Agent"
GIT_USER_NAME=""
GIT_USER_EMAIL=""
TIMEZONE="UTC"

ENABLE_SSH=false
SSH_PORT="2222"
SSH_LISTEN_ADDRESS="127.0.0.1"
SSH_AUTHORIZED_KEYS=""
SSH_AUTHORIZED_KEYS_FILE=""

INCLUDE_SSH_SERVICE=false
SSH_SERVICE_TYPE="ClusterIP"
SSH_SERVICE_PORT=""
SSH_LOAD_BALANCER_CLASS=""

INCLUDE_TAILSCALE_SSH_SERVICE=false
TAILSCALE_HOSTNAME=""
TAILSCALE_TAGS=""

DISABLE_CODEBELT_SKILLS=false
SKILLS_REFRESH_INTERVAL="86400"

CPU_REQUEST="500m"
MEMORY_REQUEST="1Gi"
CPU_LIMIT="4"
MEMORY_LIMIT="8Gi"

HOME_PVC_NAME=""
WORKSPACE_PVC_NAME=""

INCLUDE_LOCAL_STORAGE=false
HOST_DATA_ROOT=""
STORAGE_CLASS_NAME=""
HOME_STORAGE_SIZE="20Gi"
WORKSPACE_STORAGE_SIZE="50Gi"

usage() {
    cat <<'EOF'
Usage:
  ./render-manifests.sh --output-dir <dir> [options]

Options:
  --output-dir <dir>                     Required directory for rendered manifests (separate from source dir)
  --source-dir <dir>                     Template directory (default: directory containing this script)
  --namespace <name>                     Kubernetes namespace (default: soveraign)
  --instance-name <name>                 Instance / Deployment name (default: soveraign-agent)
  --image-version <semver[@sha256:...]>  Exact Soveraign OCI version or digest (default: 0.1.1)
  --target-arch <amd64|arm64>            Target Linux node architecture (default: arm64)
  --node-name <hostname>                 Optional Kubernetes node hostname for placement / local PV affinity
  --agent-name <name>                    Logical agent name (default: agent)
  --agent-display-name <name>            Display name (default: Soveraign Agent)
  --git-user-name <name>                 Git author/committer user.name
  --git-user-email <email>               Git author/committer user.email
  --timezone <tz>                        IANA timezone (default: UTC)
  --enable-ssh                           Enable optional OpenSSH Server + SYS_CHROOT/AUDIT_WRITE capabilities
  --ssh-port <1-65535>                   SSH listen port (default: 2222)
  --ssh-listen-address <ip>              SSH listen address (default: 127.0.0.1)
  --ssh-authorized-keys <pubkey>         Inline OpenSSH public key(s) (never a private key)
  --ssh-authorized-keys-file <path>      File containing OpenSSH public key(s) (for example ~/.ssh/id_ed25519.pub)
  --include-ssh-service                  Also render generic ssh-service.yml (requires --enable-ssh and non-loopback --ssh-listen-address)
  --ssh-service-type <type>              Service type: ClusterIP (default), LoadBalancer, or NodePort
  --ssh-service-port <1-65535>           Service TCP port (default: matches --ssh-port)
  --ssh-load-balancer-class <class>      Optional spec.loadBalancerClass when --ssh-service-type is LoadBalancer
  --include-tailscale-ssh-service        Also render ssh-service-tailscale.yml (requires --enable-ssh and non-loopback --ssh-listen-address)
  --tailscale-hostname <name>            Tailscale MagicDNS hostname (default: --instance-name)
  --tailscale-tags <tags>                Optional comma-separated Tailscale ACL tags (for example tag:soveraign-ssh)
  --disable-codebelt-skills              Opt out of default Codebelt Agentic skills provisioning
  --skills-refresh-interval <seconds>    Skills refresh interval in seconds (default: 86400; 0 disables auto-refresh)
  --cpu-request <qty>                    CPU request (default: 500m)
  --memory-request <qty>                 Memory request (default: 1Gi)
  --cpu-limit <qty>                      CPU limit (default: 4)
  --memory-limit <qty>                   Memory limit (default: 8Gi)
  --home-pvc <name>                      Existing or target home PVC name (default: <instance>-home)
  --workspace-pvc <name>                 Existing or target workspace PVC name (default: <instance>-workspace)
  --include-local-storage                Also render local-storage.yml (requires --node-name and --host-data-root)
  --host-data-root <path>                Absolute Linux host path for local PVs (creates /home and /workspace paths)
  --storage-class <name>                 StorageClass name for local PVs/PVCs (default: empty string "")
  --home-storage-size <qty>              Home PV/PVC size declaration (default: 20Gi)
  --workspace-storage-size <qty>         Workspace PV/PVC size declaration (default: 50Gi)
  -h, --help                             Show this help
EOF
}

die() {
    echo "ERROR: $*" >&2
    exit 1
}

assert_dns1123_label() {
    local name="$1" value="$2"
    if [[ ! "${value}" =~ ^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$ ]]; then
        die "Invalid ${name} '${value}'. Must be a lowercase DNS-1123 label (1-63 chars, [a-z0-9-])."
    fi
}

assert_dns1123_subdomain() {
    local name="$1" value="$2" label
    local -a labels
    local valid=true
    if (( ${#value} > 253 )) || [[ -z "${value}" ]]; then
        valid=false
    else
        IFS='.' read -r -a labels <<< "${value}"
        # read drops empty trailing fields, so reject empty labels explicitly.
        if [[ "${value}" == *. || "${value}" == .* || "${value}" == *..* ]]; then
            valid=false
        fi
        for label in "${labels[@]}"; do
            [[ "${label}" =~ ^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$ ]] || valid=false
        done
    fi
    if [[ "${valid}" != "true" ]]; then
        die "Invalid ${name} '${value}'. Must be a lowercase DNS-1123 subdomain (at most 253 chars of dot-separated DNS-1123 labels, each 1-63 chars of [a-z0-9-] starting and ending with alphanumeric)."
    fi
}

# Strict dotted-quad IPv4 (each octet 0-255, no leading zeros, no shorthand such as 127.1).
is_strict_ipv4() {
    local octet='(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])'
    [[ "$1" =~ ^${octet}\.${octet}\.${octet}\.${octet}$ ]]
}

# Parses an IPv6 literal (optionally with an embedded dotted-quad IPv4 suffix) and prints its
# eight 16-bit groups as decimal numbers separated by spaces. Returns non-zero when invalid.
# Scope IDs (%eth0), brackets, and prefix lengths are rejected.
parse_ipv6_groups() {
    local value="$1" needed=8 ipv4_groups="" head tail group
    local -a head_groups=() tail_groups=() all_groups=()
    [[ "${value}" == *:* && "${value}" =~ ^[0-9A-Fa-f:.]+$ ]] || return 1

    if [[ "${value}" == *.* ]]; then
        local ipv4="${value##*:}"
        is_strict_ipv4 "${ipv4}" || return 1
        local o1 o2 o3 o4
        IFS='.' read -r o1 o2 o3 o4 <<< "${ipv4}"
        ipv4_groups="$(( o1 * 256 + o2 )) $(( o3 * 256 + o4 ))"
        value="${value%:*}:"
        needed=6
        # A trailing single ':' now separates the IPv4 suffix; drop it unless it ends '::'.
        [[ "${value}" == *:: ]] || value="${value%:}"
    fi

    local rest="${value#*::}"
    [[ "${rest}" == *::* ]] && return 1
    if [[ "${value}" == *::* ]]; then
        head="${value%%::*}"
        tail="${value#*::}"
    else
        head="${value}"
        tail=""
    fi

    if [[ -n "${head}" ]]; then
        [[ "${head}" == :* || "${head}" == *: ]] && return 1
        IFS=':' read -r -a head_groups <<< "${head}"
    fi
    if [[ -n "${tail}" ]]; then
        [[ "${tail}" == :* || "${tail}" == *: ]] && return 1
        IFS=':' read -r -a tail_groups <<< "${tail}"
    fi
    for group in "${head_groups[@]}" "${tail_groups[@]}"; do
        [[ "${group}" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
    done

    local count=$(( ${#head_groups[@]} + ${#tail_groups[@]} ))
    if [[ "${value}" == *::* ]]; then
        (( count < needed )) || return 1
    else
        (( count == needed )) || return 1
    fi

    for group in "${head_groups[@]}"; do all_groups+=("$(( 16#${group} ))"); done
    if [[ "${value}" == *::* ]]; then
        local i
        for (( i = count; i < needed; i++ )); do all_groups+=(0); done
    fi
    for group in "${tail_groups[@]}"; do all_groups+=("$(( 16#${group} ))"); done
    printf '%s' "${all_groups[*]}${ipv4_groups:+ ${ipv4_groups}}"
}

# Succeeds when the (already validated) address is loopback: 127.0.0.0/8, ::1 in any spelling,
# or IPv4-mapped IPv6 loopback (::ffff:127.x.y.z).
is_loopback_address() {
    local value="$1" groups
    if [[ "${value}" != *:* ]]; then
        [[ "${value}" =~ ^127\. ]]
        return
    fi
    groups="$(parse_ipv6_groups "${value}")" || return 1
    local -a g
    read -r -a g <<< "${groups}"
    if (( g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0 && g[5] == 0 && g[6] == 0 && g[7] == 1 )); then
        return 0
    fi
    (( g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0 && g[5] == 65535 && (g[6] >> 8) == 127 ))
}

is_valid_listen_address() {
    local value="$1"
    if [[ "${value}" == *:* ]]; then
        parse_ipv6_groups "${value}" >/dev/null
    else
        is_strict_ipv4 "${value}"
    fi
}

assert_no_control_chars() {
    local name="$1" value="$2"
    if printf '%s' "${value}" | LC_ALL=C grep -q '[[:cntrl:]]'; then
        die "Invalid ${name}. Control characters are not permitted."
    fi
}

assert_k8s_quantity() {
    local name="$1" value="$2"
    # Kubernetes quantity grammar without a sign: <number><suffix>, where the suffix is a
    # binary SI suffix, a decimal SI suffix, or a decimal exponent (e/E followed by a signed integer).
    if [[ ! "${value}" =~ ^([0-9]+(\.[0-9]*)?|\.[0-9]+)(Ki|Mi|Gi|Ti|Pi|Ei|n|u|m|k|M|G|T|P|E|[eE][-+]?[0-9]+)?$ ]]; then
        die "Invalid ${name} '${value}'. Expected a non-negative Kubernetes resource quantity (for example 500m, 2, 1Gi, 50Gi, 1e3)."
    fi
}

yaml_double_quote() {
    local val="$1"
    val="${val//\\/\\\\}"
    val="${val//\"/\\\"}"
    val="${val//$'\r'/}"
    val="${val//$'\n'/\\n}"
    printf '"%s"' "${val}"
}

resolve_authorized_keys() {
    local combined=""
    if [[ -n "${SSH_AUTHORIZED_KEYS}" ]]; then
        combined="${SSH_AUTHORIZED_KEYS}"
    fi
    if [[ -n "${SSH_AUTHORIZED_KEYS_FILE}" ]]; then
        [[ -f "${SSH_AUTHORIZED_KEYS_FILE}" && -r "${SSH_AUTHORIZED_KEYS_FILE}" ]] \
            || die "SSH authorized keys file '${SSH_AUTHORIZED_KEYS_FILE}' does not exist or is unreadable."
        if [[ -n "${combined}" ]]; then
            combined="${combined}"$'\n'"$(cat "${SSH_AUTHORIZED_KEYS_FILE}")"
        else
            combined="$(cat "${SSH_AUTHORIZED_KEYS_FILE}")"
        fi
    fi

    combined="${combined//$'\r'/}"
    if printf '%s\n' "${combined}" | grep -Eq 'BEGIN[[:space:]]+[A-Z0-9 ]*PRIVATE KEY'; then
        die "Refusing to place a private SSH key in ConfigMap data. Supply only the public key (*.pub)."
    fi

    local pub_regex='^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)[[:space:]]+[A-Za-z0-9+/=]+([[:space:]]+.*)?$'
    local result="" line trimmed
    while IFS= read -r line; do
        trimmed="$(printf '%s' "${line}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
        [[ -n "${trimmed}" ]] || continue
        [[ "${trimmed}" == \#* ]] && continue
        if printf '%s' "${trimmed}" | LC_ALL=C grep -q '[[:cntrl:]]'; then
            die "Invalid control character in SSH authorized keys."
        fi
        if [[ ! "${trimmed}" =~ ${pub_regex} ]]; then
            die "Invalid SSH public key entry: '${trimmed}'. Expected an OpenSSH public key (for example ssh-ed25519 AAAA...)."
        fi
        if [[ -n "${result}" ]]; then
            result="${result}"$'\n'"${trimmed}"
        else
            result="${trimmed}"
        fi
    done <<< "${combined}"

    printf '%s' "${result}"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --output-dir)              OUTPUT_DIR="${2:-}"; shift 2 ;;
        --source-dir)              SOURCE_DIR="${2:-}"; shift 2 ;;
        --namespace)               NAMESPACE="${2:-}"; shift 2 ;;
        --instance-name)           INSTANCE_NAME="${2:-}"; shift 2 ;;
        --image-version)           IMAGE_VERSION="${2:-}"; IMAGE_VERSION_EXPLICIT=true; shift 2 ;;
        --target-arch)             TARGET_ARCH="${2:-}"; shift 2 ;;
        --node-name)               NODE_NAME="${2:-}"; shift 2 ;;
        --agent-name)              AGENT_NAME="${2:-}"; shift 2 ;;
        --agent-display-name)      AGENT_DISPLAY_NAME="${2:-}"; shift 2 ;;
        --git-user-name)           GIT_USER_NAME="${2:-}"; shift 2 ;;
        --git-user-email)          GIT_USER_EMAIL="${2:-}"; shift 2 ;;
        --timezone)                TIMEZONE="${2:-}"; shift 2 ;;
        --enable-ssh)              ENABLE_SSH=true; shift ;;
        --ssh-port)                SSH_PORT="${2:-}"; shift 2 ;;
        --ssh-listen-address)      SSH_LISTEN_ADDRESS="${2:-}"; shift 2 ;;
        --ssh-authorized-keys)     SSH_AUTHORIZED_KEYS="${2:-}"; shift 2 ;;
        --ssh-authorized-keys-file) SSH_AUTHORIZED_KEYS_FILE="${2:-}"; shift 2 ;;
        --include-ssh-service)     INCLUDE_SSH_SERVICE=true; shift ;;
        --ssh-service-type)        SSH_SERVICE_TYPE="${2:-}"; shift 2 ;;
        --ssh-service-port)        SSH_SERVICE_PORT="${2:-}"; shift 2 ;;
        --ssh-load-balancer-class) SSH_LOAD_BALANCER_CLASS="${2:-}"; shift 2 ;;
        --include-tailscale-ssh-service) INCLUDE_TAILSCALE_SSH_SERVICE=true; shift ;;
        --tailscale-hostname)      TAILSCALE_HOSTNAME="${2:-}"; shift 2 ;;
        --tailscale-tags)          TAILSCALE_TAGS="${2:-}"; shift 2 ;;
        --disable-codebelt-skills) DISABLE_CODEBELT_SKILLS=true; shift ;;
        --skills-refresh-interval) SKILLS_REFRESH_INTERVAL="${2:-}"; shift 2 ;;
        --cpu-request)             CPU_REQUEST="${2:-}"; shift 2 ;;
        --memory-request)          MEMORY_REQUEST="${2:-}"; shift 2 ;;
        --cpu-limit)               CPU_LIMIT="${2:-}"; shift 2 ;;
        --memory-limit)            MEMORY_LIMIT="${2:-}"; shift 2 ;;
        --home-pvc)                HOME_PVC_NAME="${2:-}"; shift 2 ;;
        --workspace-pvc)           WORKSPACE_PVC_NAME="${2:-}"; shift 2 ;;
        --include-local-storage)   INCLUDE_LOCAL_STORAGE=true; shift ;;
        --host-data-root)          HOST_DATA_ROOT="${2:-}"; shift 2 ;;
        --storage-class)           STORAGE_CLASS_NAME="${2:-}"; shift 2 ;;
        --home-storage-size)       HOME_STORAGE_SIZE="${2:-}"; shift 2 ;;
        --workspace-storage-size)  WORKSPACE_STORAGE_SIZE="${2:-}"; shift 2 ;;
        -h|--help)                 usage; exit 0 ;;
        *)                         die "Unknown argument '$1'. Run with --help for usage." ;;
    esac
done

[[ -n "${OUTPUT_DIR}" ]] || die "--output-dir is required."
assert_dns1123_label "namespace" "${NAMESPACE}"
assert_dns1123_label "instance-name" "${INSTANCE_NAME}"

# Exact SemVer 2.0.0 (with optional prerelease) or exact SemVer@sha256:...; never :latest.
# Prerelease identifiers must be non-empty, and numeric identifiers must not have leading zeros.
SEMVER_PRERELEASE_ID='(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)'
SEMVER_REGEX="^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-${SEMVER_PRERELEASE_ID}(\.${SEMVER_PRERELEASE_ID})*)?(@sha256:[0-9a-f]{64})?$"
if [[ ! "${IMAGE_VERSION}" =~ ${SEMVER_REGEX} ]]; then
    die "Invalid image-version '${IMAGE_VERSION}'. Pin an exact semantic version (for example 0.1.1) or immutable digest; floating tags like latest are rejected."
fi

case "${TARGET_ARCH}" in
    amd64|arm64) ;;
    *) die "Invalid target-arch '${TARGET_ARCH}'. Expected 'amd64' or 'arm64'." ;;
esac

if [[ -n "${NODE_NAME}" ]]; then
    assert_dns1123_subdomain "node-name" "${NODE_NAME}"
fi

assert_no_control_chars "agent-name" "${AGENT_NAME}"
[[ -n "${AGENT_NAME// /}" ]] || die "agent-name must not be empty."
assert_no_control_chars "agent-display-name" "${AGENT_DISPLAY_NAME}"
[[ -n "${AGENT_DISPLAY_NAME// /}" ]] || die "agent-display-name must not be empty."
assert_no_control_chars "git-user-name" "${GIT_USER_NAME}"
assert_no_control_chars "git-user-email" "${GIT_USER_EMAIL}"
if [[ ( -n "${GIT_USER_NAME// /}" && -z "${GIT_USER_EMAIL// /}" ) || ( -z "${GIT_USER_NAME// /}" && -n "${GIT_USER_EMAIL// /}" ) ]]; then
    die "Both --git-user-name and --git-user-email must be specified together so Soveraign configures global Git identity and the git bot alias consistently."
fi
if [[ -n "${GIT_USER_EMAIL}" && ! "${GIT_USER_EMAIL}" =~ ^[^@[:space:]]+@[^@[:space:]]+$ ]]; then
    die "Invalid git-user-email '${GIT_USER_EMAIL}'."
fi
if [[ ! "${TIMEZONE}" =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ ]]; then
    die "Invalid timezone '${TIMEZONE}'."
fi

if [[ ! "${SSH_PORT}" =~ ^[0-9]+$ ]] || (( SSH_PORT < 1 || SSH_PORT > 65535 )); then
    die "Invalid ssh-port '${SSH_PORT}'. Expected an integer between 1 and 65535."
fi
if ! is_valid_listen_address "${SSH_LISTEN_ADDRESS}"; then
    die "Invalid ssh-listen-address '${SSH_LISTEN_ADDRESS}'. Expected an IPv4 or IPv6 address literal (default 127.0.0.1)."
fi
case "${SSH_SERVICE_TYPE}" in
    ClusterIP|LoadBalancer|NodePort) ;;
    *) die "Invalid ssh-service-type '${SSH_SERVICE_TYPE}'. Expected ClusterIP, LoadBalancer, or NodePort." ;;
esac
if [[ "${INCLUDE_SSH_SERVICE}" == "true" && "${INCLUDE_TAILSCALE_SSH_SERVICE}" == "true" ]]; then
    die "--include-ssh-service and --include-tailscale-ssh-service are mutually exclusive."
fi
if [[ ( "${INCLUDE_SSH_SERVICE}" == "true" || "${INCLUDE_TAILSCALE_SSH_SERVICE}" == "true" ) && "${ENABLE_SSH}" != "true" ]]; then
    die "Rendering an SSH Kubernetes Service requires --enable-ssh."
fi
if [[ ( "${INCLUDE_SSH_SERVICE}" == "true" || "${INCLUDE_TAILSCALE_SSH_SERVICE}" == "true" ) ]] && is_loopback_address "${SSH_LISTEN_ADDRESS}"; then
    die "Kubernetes SSH Services route traffic to the Pod IP and cannot reach loopback '${SSH_LISTEN_ADDRESS}'. Pass an explicit network-accessible listener address such as --ssh-listen-address 0.0.0.0."
fi
EFFECTIVE_SSH_SERVICE_PORT="${SSH_SERVICE_PORT:-${SSH_PORT}}"
if [[ ! "${EFFECTIVE_SSH_SERVICE_PORT}" =~ ^[0-9]+$ ]] || (( EFFECTIVE_SSH_SERVICE_PORT < 1 || EFFECTIVE_SSH_SERVICE_PORT > 65535 )); then
    die "Invalid ssh-service-port '${EFFECTIVE_SSH_SERVICE_PORT}'. Expected an integer between 1 and 65535."
fi
if [[ -n "${SSH_LOAD_BALANCER_CLASS}" ]]; then
    if [[ "${INCLUDE_SSH_SERVICE}" != "true" || "${SSH_SERVICE_TYPE}" != "LoadBalancer" ]]; then
        die "--ssh-load-balancer-class is valid only with --include-ssh-service and --ssh-service-type LoadBalancer."
    fi
    if [[ ! "${SSH_LOAD_BALANCER_CLASS}" =~ ^[a-z0-9]([-a-z0-9./]{0,251}[a-z0-9])?$ ]]; then
        die "Invalid ssh-load-balancer-class '${SSH_LOAD_BALANCER_CLASS}'."
    fi
fi
EFFECTIVE_TAILSCALE_HOSTNAME="${TAILSCALE_HOSTNAME:-${INSTANCE_NAME}}"
if [[ "${INCLUDE_TAILSCALE_SSH_SERVICE}" == "true" ]]; then
    assert_dns1123_label "tailscale-hostname" "${EFFECTIVE_TAILSCALE_HOSTNAME}"
    if [[ -n "${TAILSCALE_TAGS}" && ! "${TAILSCALE_TAGS}" =~ ^tag:[A-Za-z0-9-]+(,tag:[A-Za-z0-9-]+)*$ ]]; then
        die "Invalid tailscale-tags '${TAILSCALE_TAGS}'. Expected comma-separated Tailscale tags (for example tag:soveraign-ssh)."
    fi
fi
RESOLVED_AUTH_KEYS="$(resolve_authorized_keys)"

if [[ ! "${SKILLS_REFRESH_INTERVAL}" =~ ^[0-9]+$ ]]; then
    die "Invalid skills-refresh-interval '${SKILLS_REFRESH_INTERVAL}'. Expected 0 or a positive integer."
fi

assert_k8s_quantity "cpu-request" "${CPU_REQUEST}"
assert_k8s_quantity "memory-request" "${MEMORY_REQUEST}"
assert_k8s_quantity "cpu-limit" "${CPU_LIMIT}"
assert_k8s_quantity "memory-limit" "${MEMORY_LIMIT}"

CONFIGMAP_NAME="${INSTANCE_NAME}-config"
SSH_SERVICE_NAME="${INSTANCE_NAME}-ssh"
EFFECTIVE_HOME_PVC="${HOME_PVC_NAME:-${INSTANCE_NAME}-home}"
EFFECTIVE_WORKSPACE_PVC="${WORKSPACE_PVC_NAME:-${INSTANCE_NAME}-workspace}"
assert_dns1123_label "configmap-name" "${CONFIGMAP_NAME}"
assert_dns1123_label "home-pvc" "${EFFECTIVE_HOME_PVC}"
assert_dns1123_label "workspace-pvc" "${EFFECTIVE_WORKSPACE_PVC}"
if [[ "${INCLUDE_SSH_SERVICE}" == "true" || "${INCLUDE_TAILSCALE_SSH_SERVICE}" == "true" ]]; then
    assert_dns1123_label "ssh-service-name" "${SSH_SERVICE_NAME}"
fi

HOME_PV_NAME="${NAMESPACE}-${EFFECTIVE_HOME_PVC}-pv"
WORKSPACE_PV_NAME="${NAMESPACE}-${EFFECTIVE_WORKSPACE_PVC}-pv"
HOST_HOME_PATH=""
HOST_WORKSPACE_PATH=""

if [[ "${INCLUDE_LOCAL_STORAGE}" == "true" ]]; then
    [[ -n "${NODE_NAME}" ]] || die "--include-local-storage requires --node-name."
    [[ -n "${HOST_DATA_ROOT}" ]] || die "--include-local-storage requires --host-data-root."
    # Reject '.'/'..' segments and any value that is only slashes ('/', '//', '///'),
    # which would otherwise normalize to the host root before /home and /workspace are appended.
    host_data_root_trimmed="${HOST_DATA_ROOT}"
    while [[ "${host_data_root_trimmed}" == */ ]]; do
        host_data_root_trimmed="${host_data_root_trimmed%/}"
    done
    if [[ ! "${HOST_DATA_ROOT}" =~ ^/[A-Za-z0-9._/-]+$ || -z "${host_data_root_trimmed}" || "${HOST_DATA_ROOT}" =~ (^|/)\.{1,2}(/|$) ]]; then
        die "Invalid host-data-root '${HOST_DATA_ROOT}'. Expected a clean absolute Linux directory path below the host root without '.' or '..' segments."
    fi
    if [[ -n "${STORAGE_CLASS_NAME}" ]]; then
        assert_dns1123_subdomain "storage-class" "${STORAGE_CLASS_NAME}"
    fi
    assert_k8s_quantity "home-storage-size" "${HOME_STORAGE_SIZE}"
    assert_k8s_quantity "workspace-storage-size" "${WORKSPACE_STORAGE_SIZE}"
    assert_dns1123_label "home-pv" "${HOME_PV_NAME}"
    assert_dns1123_label "workspace-pv" "${WORKSPACE_PV_NAME}"

    HOST_HOME_PATH="${host_data_root_trimmed}/home"
    HOST_WORKSPACE_PATH="${host_data_root_trimmed}/workspace"
fi

NODE_HOSTNAME_SELECTOR=""
if [[ -n "${NODE_NAME}" ]]; then
    NODE_HOSTNAME_SELECTOR="        kubernetes.io/hostname: $(yaml_double_quote "${NODE_NAME}")"$'\n'
fi

SSH_CAPABILITIES=""
SSH_CONTAINER_PORTS=""
if [[ "${ENABLE_SSH}" == "true" ]]; then
    SSH_CAPABILITIES="            capabilities:"$'\n'"              add:"$'\n'"                - SYS_CHROOT"$'\n'"                - AUDIT_WRITE"$'\n'
    SSH_CONTAINER_PORTS="          ports:"$'\n'"            - name: ssh"$'\n'"              containerPort: ${SSH_PORT}"$'\n'"              protocol: TCP"$'\n'
fi

SSH_LOAD_BALANCER_CLASS_BLOCK=""
if [[ -n "${SSH_LOAD_BALANCER_CLASS}" ]]; then
    SSH_LOAD_BALANCER_CLASS_BLOCK="  loadBalancerClass: $(yaml_double_quote "${SSH_LOAD_BALANCER_CLASS}")"$'\n'
fi

TAILSCALE_TAGS_ANNOTATION=""
if [[ -n "${TAILSCALE_TAGS}" ]]; then
    TAILSCALE_TAGS_ANNOTATION="    tailscale.com/tags: $(yaml_double_quote "${TAILSCALE_TAGS}")"$'\n'
fi

SSH_ENABLED_STR="false"
[[ "${ENABLE_SSH}" == "true" ]] && SSH_ENABLED_STR="true"

SKILLS_ENABLED_STR="true"
[[ "${DISABLE_CODEBELT_SKILLS}" == "true" ]] && SKILLS_ENABLED_STR="false"

declare -A TOKENS=(
    [SOVERAIGN_NAMESPACE]="${NAMESPACE}"
    [SOVERAIGN_INSTANCE_NAME]="${INSTANCE_NAME}"
    [SOVERAIGN_CONFIGMAP_NAME]="${CONFIGMAP_NAME}"
    [SOVERAIGN_SSH_SERVICE_NAME]="${SSH_SERVICE_NAME}"
    [SOVERAIGN_SSH_SERVICE_TYPE]="${SSH_SERVICE_TYPE}"
    [SOVERAIGN_SSH_SERVICE_PORT]="${EFFECTIVE_SSH_SERVICE_PORT}"
    [SOVERAIGN_SSH_PORT]="${SSH_PORT}"
    [SOVERAIGN_SSH_LOAD_BALANCER_CLASS]="${SSH_LOAD_BALANCER_CLASS_BLOCK}"
    [SOVERAIGN_SSH_CONTAINER_PORTS]="${SSH_CONTAINER_PORTS}"
    [SOVERAIGN_TAILSCALE_HOSTNAME_QUOTED]="$(yaml_double_quote "${EFFECTIVE_TAILSCALE_HOSTNAME}")"
    [SOVERAIGN_TAILSCALE_TAGS_ANNOTATION]="${TAILSCALE_TAGS_ANNOTATION}"
    [SOVERAIGN_IMAGE_VERSION]="${IMAGE_VERSION}"
    [SOVERAIGN_TARGET_ARCH]="${TARGET_ARCH}"
    [SOVERAIGN_NODE_HOSTNAME_SELECTOR]="${NODE_HOSTNAME_SELECTOR}"
    [SOVERAIGN_SSH_CAPABILITIES]="${SSH_CAPABILITIES}"
    [SOVERAIGN_HOME_PVC]="${EFFECTIVE_HOME_PVC}"
    [SOVERAIGN_WORKSPACE_PVC]="${EFFECTIVE_WORKSPACE_PVC}"
    [SOVERAIGN_HOME_PV]="${HOME_PV_NAME}"
    [SOVERAIGN_WORKSPACE_PV]="${WORKSPACE_PV_NAME}"
    [SOVERAIGN_HOME_STORAGE_SIZE]="${HOME_STORAGE_SIZE}"
    [SOVERAIGN_WORKSPACE_STORAGE_SIZE]="${WORKSPACE_STORAGE_SIZE}"
    [SOVERAIGN_STORAGE_CLASS_QUOTED]="$(yaml_double_quote "${STORAGE_CLASS_NAME}")"
    [SOVERAIGN_HOST_HOME_PATH_QUOTED]="$(yaml_double_quote "${HOST_HOME_PATH}")"
    [SOVERAIGN_HOST_WORKSPACE_PATH_QUOTED]="$(yaml_double_quote "${HOST_WORKSPACE_PATH}")"
    [SOVERAIGN_NODE_NAME_QUOTED]="$(yaml_double_quote "${NODE_NAME}")"
    [SOVERAIGN_INSTANCE_NAME_QUOTED]="$(yaml_double_quote "${INSTANCE_NAME}")"
    [SOVERAIGN_AGENT_NAME_QUOTED]="$(yaml_double_quote "${AGENT_NAME}")"
    [SOVERAIGN_AGENT_DISPLAY_NAME_QUOTED]="$(yaml_double_quote "${AGENT_DISPLAY_NAME}")"
    [SOVERAIGN_GIT_USER_NAME_QUOTED]="$(yaml_double_quote "${GIT_USER_NAME}")"
    [SOVERAIGN_GIT_USER_EMAIL_QUOTED]="$(yaml_double_quote "${GIT_USER_EMAIL}")"
    [SOVERAIGN_TZ_QUOTED]="$(yaml_double_quote "${TIMEZONE}")"
    [SOVERAIGN_SSH_ENABLED_QUOTED]="$(yaml_double_quote "${SSH_ENABLED_STR}")"
    [SOVERAIGN_SSH_PORT_QUOTED]="$(yaml_double_quote "${SSH_PORT}")"
    [SOVERAIGN_SSH_LISTEN_ADDRESS_QUOTED]="$(yaml_double_quote "${SSH_LISTEN_ADDRESS}")"
    [SOVERAIGN_SSH_AUTHORIZED_KEYS_QUOTED]="$(yaml_double_quote "${RESOLVED_AUTH_KEYS}")"
    [SOVERAIGN_CODEBELT_SKILLS_ENABLED_QUOTED]="$(yaml_double_quote "${SKILLS_ENABLED_STR}")"
    [SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS_QUOTED]="$(yaml_double_quote "${SKILLS_REFRESH_INTERVAL}")"
    [SOVERAIGN_CPU_REQUEST_QUOTED]="$(yaml_double_quote "${CPU_REQUEST}")"
    [SOVERAIGN_MEMORY_REQUEST_QUOTED]="$(yaml_double_quote "${MEMORY_REQUEST}")"
    [SOVERAIGN_CPU_LIMIT_QUOTED]="$(yaml_double_quote "${CPU_LIMIT}")"
    [SOVERAIGN_MEMORY_LIMIT_QUOTED]="$(yaml_double_quote "${MEMORY_LIMIT}")"
)

RESOLVED_SOURCE_DIR="$(cd "${SOURCE_DIR}" && pwd)"
mkdir -p "${OUTPUT_DIR}"
RESOLVED_OUTPUT_DIR="$(cd "${OUTPUT_DIR}" && pwd)"
if [[ "${RESOLVED_OUTPUT_DIR}" == "${RESOLVED_SOURCE_DIR}" ]]; then
    die "--output-dir must be separate from --source-dir so source templates are never overwritten in place."
fi

# Prints the rendered content of one template to stdout (written to disk only after every
# template rendered successfully).
render_template() {
    local file_name="$1"
    local src_path="${RESOLVED_SOURCE_DIR}/${file_name}"
    [[ -f "${src_path}" ]] || die "Required Kubernetes manifest template '${src_path}' not found."

    local content key
    content="$(sed 's/\r$//' "${src_path}")"
    for key in "${!TOKENS[@]}"; do
        content="${content//"{{${key}}}"/"${TOKENS[${key}]}"}"
    done

    if [[ "${file_name}" == "soveraign.yml" && "${IMAGE_VERSION_EXPLICIT}" == "true" ]]; then
        content="$(printf '%s\n' "${content}" | sed -E "s|^([[:space:]]*image:[[:space:]]*docker\.io/codebeltnet/soveraign:)[^[:space:]]+$|\1${IMAGE_VERSION}|")"
    fi

    local unresolved
    unresolved="$(printf '%s\n' "${content}" | grep -Eo '\{\{[A-Z0-9_]+\}\}' | sort -u | tr '\n' ' ' || true)"
    if [[ -n "${unresolved}" ]]; then
        die "Unresolved placeholder(s) remaining in '${file_name}': ${unresolved}"
    fi

    printf '%s\n' "${content}"
}

MANIFESTS=(configmap.yml)
if [[ "${INCLUDE_LOCAL_STORAGE}" == "true" ]]; then
    MANIFESTS+=(local-storage.yml)
fi
MANIFESTS+=(soveraign.yml)
if [[ "${INCLUDE_SSH_SERVICE}" == "true" ]]; then
    MANIFESTS+=(ssh-service.yml)
fi
if [[ "${INCLUDE_TAILSCALE_SSH_SERVICE}" == "true" ]]; then
    MANIFESTS+=(ssh-service-tailscale.yml)
fi

# Every manifest file name this renderer can produce. Before writing, managed files that
# this render does not produce are removed so a reused --output-dir never keeps stale optional
# manifests (for example a previous SSH Service or local PVs) for kubectl apply -f to pick up.
# Unrelated files in --output-dir are never touched.
MANAGED_MANIFESTS=(configmap.yml local-storage.yml soveraign.yml ssh-service.yml ssh-service-tailscale.yml)

declare -A RENDERED=()
for m in "${MANIFESTS[@]}"; do
    RENDERED["${m}"]="$(render_template "${m}")" || exit 1
done

# Validate every destination path before creating staged files or backups so an existing
# directory or non-regular file can never be silently moved into or leave a partial render.
for m in "${MANIFESTS[@]}"; do
    dst_path="${RESOLVED_OUTPUT_DIR}/${m}"
    if [[ -d "${dst_path}" ]]; then
        die "Cannot write rendered manifest '${m}': destination '${dst_path}' is a directory."
    fi
    if [[ -e "${dst_path}" && ! -f "${dst_path}" ]]; then
        die "Cannot write rendered manifest '${m}': destination '${dst_path}' is not a regular file."
    fi
done

STALE_MANIFESTS=()
for stale in "${MANAGED_MANIFESTS[@]}"; do
    stale_path="${RESOLVED_OUTPUT_DIR}/${stale}"
    if [[ -z "${RENDERED[${stale}]+set}" && ! -d "${stale_path}" && ( -f "${stale_path}" || -L "${stale_path}" ) ]]; then
        STALE_MANIFESTS+=("${stale}")
    fi
done

# Stage every rendered manifest as a hidden temporary file (an extension kubectl apply -f
# ignores) without following pre-existing symlinks or clobbering existing staging/backup
# files, then commit using tracked rename-based backups (which also work for unreadable
# existing files in a writable directory). If committing or removing a stale manifest fails
# partway through, roll back all earlier changes so --output-dir never ends up partial.
declare -A STAGED=()
declare -A BACKUPS=()
declare -A HAD_BACKUP=()
COMMITTED=()
REMOVED_STALE=()

MV_EXTRA_FLAGS=()
mv_version="$(mv --version 2>/dev/null || true)"
if [[ "${mv_version}" == *"GNU coreutils"* ]]; then
    MV_EXTRA_FLAGS=(-T)
fi

cleanup_temp_files() {
    local p
    for p in ${STAGED[@]+"${STAGED[@]}"}; do
        if [[ ! -d "${p}" || -L "${p}" ]]; then
            rm -f -- "${p}" 2>/dev/null || true
        fi
    done
    for p in ${BACKUPS[@]+"${BACKUPS[@]}"}; do
        if [[ ! -d "${p}" || -L "${p}" ]]; then
            rm -f -- "${p}" 2>/dev/null || true
        fi
    done
}

rollback_commit() {
    local rollback_failed="false"
    local name dst_path backup_path p

    if (( ${#BACKUPS[@]} > 0 )); then
        for name in "${!BACKUPS[@]}"; do
            dst_path="${RESOLVED_OUTPUT_DIR}/${name}"
            backup_path="${BACKUPS[${name}]}"
            if [[ -d "${dst_path}" && ! -L "${dst_path}" ]] || ! mv -f ${MV_EXTRA_FLAGS[@]+"${MV_EXTRA_FLAGS[@]}"} -- "${backup_path}" "${dst_path}"; then
                echo "Error: Failed to restore previous manifest '${dst_path}' from backup '${backup_path}'." >&2
                rollback_failed="true"
            else
                unset "BACKUPS[${name}]"
            fi
        done
    fi

    for name in ${COMMITTED[@]+"${COMMITTED[@]}"}; do
        if [[ -z "${HAD_BACKUP[${name}]+set}" ]]; then
            dst_path="${RESOLVED_OUTPUT_DIR}/${name}"
            if [[ -d "${dst_path}" && ! -L "${dst_path}" ]] || ! rm -f -- "${dst_path}"; then
                echo "Error: Failed to remove newly committed manifest '${dst_path}' during rollback." >&2
                rollback_failed="true"
            fi
        fi
    done

    for p in ${STAGED[@]+"${STAGED[@]}"}; do
        if [[ ! -d "${p}" || -L "${p}" ]]; then
            rm -f -- "${p}" 2>/dev/null || true
        fi
    done
    if [[ "${rollback_failed}" == "false" ]]; then
        for p in ${BACKUPS[@]+"${BACKUPS[@]}"}; do
            if [[ ! -d "${p}" || -L "${p}" ]]; then
                rm -f -- "${p}" 2>/dev/null || true
            fi
        done
    fi

    [[ "${rollback_failed}" == "false" ]]
}

for m in "${MANIFESTS[@]}"; do
    staged_path="${RESOLVED_OUTPUT_DIR}/.${m}.$$.tmp"
    if [[ -e "${staged_path}" || -L "${staged_path}" ]]; then
        cleanup_temp_files
        if [[ -d "${staged_path}" && ! -L "${staged_path}" ]]; then
            die "Failed to write rendered manifest '${m}' into '${RESOLVED_OUTPUT_DIR}': staging path '${staged_path}' is a directory. Existing files were left unchanged."
        fi
        die "Failed to write rendered manifest '${m}' into '${RESOLVED_OUTPUT_DIR}': staging path '${staged_path}' already exists. Existing files were left unchanged."
    fi
    if ! ( set -C; : > "${staged_path}" ); then
        cleanup_temp_files
        die "Failed to create staging file '${staged_path}' in '${RESOLVED_OUTPUT_DIR}'. Existing files were left unchanged."
    fi
    STAGED["${m}"]="${staged_path}"
    if ! printf '%s\n' "${RENDERED[${m}]}" > "${staged_path}"; then
        cleanup_temp_files
        die "Failed to write rendered manifest '${m}' into '${RESOLVED_OUTPUT_DIR}'. Existing files were left unchanged."
    fi
done

BACKUP_TARGETS=("${MANIFESTS[@]}" ${STALE_MANIFESTS[@]+"${STALE_MANIFESTS[@]}"})
for m in "${BACKUP_TARGETS[@]}"; do
    dst_path="${RESOLVED_OUTPUT_DIR}/${m}"
    if [[ -d "${dst_path}" && ! -L "${dst_path}" ]]; then
        cleanup_temp_files
        die "Cannot commit rendered manifest '${m}': destination '${dst_path}' is a directory. Existing files were left unchanged."
    fi
    if [[ -e "${dst_path}" || -L "${dst_path}" ]]; then
        backup_path="${RESOLVED_OUTPUT_DIR}/.${m}.$$.bak"
        if [[ -e "${backup_path}" || -L "${backup_path}" ]]; then
            cleanup_temp_files
            if [[ -d "${backup_path}" && ! -L "${backup_path}" ]]; then
                die "Failed to back up existing manifest '${m}' in '${RESOLVED_OUTPUT_DIR}': backup path '${backup_path}' is a directory. Existing files were left unchanged."
            fi
            die "Failed to back up existing manifest '${m}' in '${RESOLVED_OUTPUT_DIR}': backup path '${backup_path}' already exists. Existing files were left unchanged."
        fi
    fi
done

for m in "${MANIFESTS[@]}"; do
    dst_path="${RESOLVED_OUTPUT_DIR}/${m}"
    if [[ -d "${dst_path}" && ! -L "${dst_path}" ]]; then
        if rollback_commit; then
            die "Failed to commit rendered manifest '${m}' into '${RESOLVED_OUTPUT_DIR}'. Previous files were restored."
        else
            die "Failed to commit rendered manifest '${m}' into '${RESOLVED_OUTPUT_DIR}', and rollback was incomplete. Inspect '${RESOLVED_OUTPUT_DIR}' and any remaining .*.$$.bak files."
        fi
    fi
    if [[ -e "${dst_path}" || -L "${dst_path}" ]]; then
        backup_path="${RESOLVED_OUTPUT_DIR}/.${m}.$$.bak"
        if [[ -e "${backup_path}" || -L "${backup_path}" ]] || ! mv ${MV_EXTRA_FLAGS[@]+"${MV_EXTRA_FLAGS[@]}"} -- "${dst_path}" "${backup_path}"; then
            if rollback_commit; then
                die "Failed to back up existing manifest '${m}' in '${RESOLVED_OUTPUT_DIR}'. Previous files were restored."
            else
                die "Failed to back up existing manifest '${m}' in '${RESOLVED_OUTPUT_DIR}', and rollback was incomplete. Inspect '${RESOLVED_OUTPUT_DIR}' and any remaining .*.$$.bak files."
            fi
        fi
        BACKUPS["${m}"]="${backup_path}"
        HAD_BACKUP["${m}"]=1
    fi
    if ! mv -f ${MV_EXTRA_FLAGS[@]+"${MV_EXTRA_FLAGS[@]}"} -- "${STAGED[${m}]}" "${dst_path}"; then
        if rollback_commit; then
            die "Failed to commit rendered manifest '${m}' into '${RESOLVED_OUTPUT_DIR}'. Previous files were restored."
        else
            die "Failed to commit rendered manifest '${m}' into '${RESOLVED_OUTPUT_DIR}', and rollback was incomplete. Inspect '${RESOLVED_OUTPUT_DIR}' and any remaining .*.$$.bak files."
        fi
    fi
    unset "STAGED[${m}]"
    COMMITTED+=("${m}")
done

for stale in ${STALE_MANIFESTS[@]+"${STALE_MANIFESTS[@]}"}; do
    stale_path="${RESOLVED_OUTPUT_DIR}/${stale}"
    backup_path="${RESOLVED_OUTPUT_DIR}/.${stale}.$$.bak"
    if [[ -e "${backup_path}" || -L "${backup_path}" ]] || ! mv ${MV_EXTRA_FLAGS[@]+"${MV_EXTRA_FLAGS[@]}"} -- "${stale_path}" "${backup_path}"; then
        if rollback_commit; then
            die "Failed to remove stale managed manifest '${stale_path}'. Previous files were restored."
        else
            die "Failed to remove stale managed manifest '${stale_path}', and rollback was incomplete. Inspect '${RESOLVED_OUTPUT_DIR}' and any remaining .*.$$.bak files."
        fi
    fi
    BACKUPS["${stale}"]="${backup_path}"
    HAD_BACKUP["${stale}"]=1
    REMOVED_STALE+=("${stale}")
done

cleanup_temp_files

for stale in ${REMOVED_STALE[@]+"${REMOVED_STALE[@]}"}; do
    echo "Removed stale managed manifest '${RESOLVED_OUTPUT_DIR}/${stale}' not produced by this render."
done

echo "Rendered ${#MANIFESTS[@]} Kubernetes manifest(s) into '${RESOLVED_OUTPUT_DIR}':"
for m in "${MANIFESTS[@]}"; do
    echo "  - ${RESOLVED_OUTPUT_DIR}/${m}"
done
echo "Inspect the rendered YAML files before applying them with kubectl apply."
