#!/usr/bin/env bash
set -euo pipefail

# Soveraign container entrypoint.
# Runs as the dedicated non-root runtime user (agent, UID 1000 / GID 1000).
# Separates immutable software distribution from mutable persistent state,
# initializes persistent mount ownership safely without privileged init containers,
# applies runtime agent identity configuration, reconciles/provisions Codebelt
# Agentic skills, and optionally starts deterministic OpenSSH Server when enabled.

SKEL_DIR="/etc/soveraign/skel"
WORKSPACE_DIR="${SOVERAIGN_WORKSPACE_DIR:-/workspace}"
CONFIG_DIR="${HOME}/.config/soveraign"
MANAGED_GITCONFIG="${CONFIG_DIR}/gitconfig"
GIT_IDENTITY_STATE="${CONFIG_DIR}/git-identity.env"
AUTH_KEYS_START="# soveraign:authorized-keys:start"
AUTH_KEYS_END="# soveraign:authorized-keys:end"

is_truthy() {
    local val="${1:-}"
    case "${val,,}" in
        1|true|yes|on) return 0 ;;
        *)             return 1 ;;
    esac
}

is_default_command() {
    if [[ $# -eq 0 ]]; then
        return 0
    fi
    if [[ $# -eq 2 && "$1" == "sleep" && "$2" == "infinity" ]]; then
        return 0
    fi
    return 1
}

ensure_mount_ownership() {
    # Freshly provisioned Kubernetes PVCs or emptyDir mounts (for example ext4,
    # hostpath, or cache volumes without fsGroup) may mount owned by root:root
    # or with mode 0777. Fix only each mountpoint root directory non-recursively
    # via in-container sudo so existing SSH host keys or nested permissions are
    # never altered and privileged init containers are not needed. OpenSSH
    # StrictModes also requires ${HOME} not to be group- or world-writable.
    local uid gid dir
    uid="$(id -u)"
    gid="$(id -g)"
    for dir in "${HOME}" "${WORKSPACE_DIR}" "${HOME}/.cache"; do
        if [[ -d "${dir}" && ! -L "${dir}" && "$(stat -c '%u:%g' "${dir}" 2>/dev/null || echo '')" != "${uid}:${gid}" ]]; then
            sudo -n chown "${uid}:${gid}" "${dir}"
        fi
    done
    if [[ -d "${HOME}" && ! -L "${HOME}" ]]; then
        chmod go-w "${HOME}" 2>/dev/null || sudo -n chmod go-w "${HOME}"
    fi
}

ensure_directories() {
    mkdir -p \
        "${HOME}/.local/bin" \
        "${HOME}/.local/npm-global/bin" \
        "${HOME}/.local/share/go" \
        "${HOME}/.config/powershell" \
        "${HOME}/.cache" \
        "${HOME}/.agent/skills" \
        "${HOME}/.agent/mcp" \
        "${HOME}/.agents/skills" \
        "${CONFIG_DIR}"

    if [[ -L "${HOME}/.ssh" ]]; then
        echo "ERROR: ${HOME}/.ssh must not be a symlink." >&2
        exit 1
    fi
    if [[ ! -d "${HOME}/.ssh" ]]; then
        mkdir -p "${HOME}/.ssh"
    fi
    # A pre-existing ~/.ssh may be root-owned (for example created by a manual
    # `sudo` step or restored from a root-run archive). Reclaim only the directory
    # itself, non-recursively, so the agent can manage authorized_keys and
    # OpenSSH StrictModes accepts it.
    if [[ -d "${HOME}/.ssh" && "$(stat -c '%u:%g' "${HOME}/.ssh" 2>/dev/null || echo '')" != "$(id -u):$(id -g)" ]]; then
        sudo -n chown "$(id -u):$(id -g)" "${HOME}/.ssh"
    fi
    chmod 0700 "${HOME}/.ssh"

    if [[ -w "${WORKSPACE_DIR}" ]] || mkdir -p "${WORKSPACE_DIR}" 2>/dev/null; then
        :
    fi
}

seed_skeleton_file() {
    local rel_path="$1"
    local src="${SKEL_DIR}/${rel_path}"
    local dst="${HOME}/${rel_path}"

    if [[ -f "${src}" && ! -e "${dst}" ]]; then
        mkdir -p "$(dirname "${dst}")"
        cp "${src}" "${dst}"
    fi
}

seed_defaults() {
    seed_skeleton_file ".bashrc"
    seed_skeleton_file ".bash_profile"
    seed_skeleton_file ".tmux.conf"
    seed_skeleton_file ".config/starship.toml"
    seed_skeleton_file ".config/powershell/Microsoft.PowerShell_profile.ps1"
}

escape_sh_double_quoted() {
    local val="$1"
    val="${val//\\/\\\\}"
    val="${val//\"/\\\"}"
    val="${val//\$/\\\$}"
    val="${val//\`/\\\`}"
    printf '%s' "${val}"
}

escape_ere() {
    # Single quotes are intentional so ERE metacharacters like $() stay literal for sed.
    # shellcheck disable=SC2016
    printf '%s' "$1" | sed -e 's/[.[\*^$()+?{|\\]/\\&/g'
}

has_control_chars() {
    local val="${1:-}"
    printf '%s' "${val}" | LC_ALL=C grep -q '[[:cntrl:]]'
}

reconcile_git_identity() {
    local git_name="${SOVERAIGN_GIT_USER_NAME:-}"
    local git_email="${SOVERAIGN_GIT_USER_EMAIL:-}"
    local global_gitconfig="${HOME}/.gitconfig"

    if [[ -z "${git_name}" && -z "${git_email}" ]]; then
        return 0
    fi

    if [[ -z "${git_name// /}" || -z "${git_email// /}" ]]; then
        echo "ERROR: Incomplete declarative Git identity. Set BOTH SOVERAIGN_GIT_USER_NAME and SOVERAIGN_GIT_USER_EMAIL together for the digital colleague (never the human operator) so global Git identity and the 'git bot' alias stay consistent." >&2
        exit 1
    fi

    if has_control_chars "${git_name}" || has_control_chars "${git_email}"; then
        echo "ERROR: Invalid SOVERAIGN_GIT_USER_NAME or SOVERAIGN_GIT_USER_EMAIL. Control characters and newlines are not permitted." >&2
        exit 1
    fi

    # Detect conflicting Git identity environment overrides that would silently misattribute commits.
    if [[ -n "${GIT_AUTHOR_NAME:-}" && "${GIT_AUTHOR_NAME}" != "${git_name}" ]]; then
        echo "ERROR: Conflicting Git identity: GIT_AUTHOR_NAME='${GIT_AUTHOR_NAME}' conflicts with SOVERAIGN_GIT_USER_NAME='${git_name}'." >&2
        exit 1
    fi
    if [[ -n "${GIT_COMMITTER_NAME:-}" && "${GIT_COMMITTER_NAME}" != "${git_name}" ]]; then
        echo "ERROR: Conflicting Git identity: GIT_COMMITTER_NAME='${GIT_COMMITTER_NAME}' conflicts with SOVERAIGN_GIT_USER_NAME='${git_name}'." >&2
        exit 1
    fi
    if [[ -n "${GIT_AUTHOR_EMAIL:-}" && "${GIT_AUTHOR_EMAIL}" != "${git_email}" ]]; then
        echo "ERROR: Conflicting Git identity: GIT_AUTHOR_EMAIL='${GIT_AUTHOR_EMAIL}' conflicts with SOVERAIGN_GIT_USER_EMAIL='${git_email}'." >&2
        exit 1
    fi
    if [[ -n "${GIT_COMMITTER_EMAIL:-}" && "${GIT_COMMITTER_EMAIL}" != "${git_email}" ]]; then
        echo "ERROR: Conflicting Git identity: GIT_COMMITTER_EMAIL='${GIT_COMMITTER_EMAIL}' conflicts with SOVERAIGN_GIT_USER_EMAIL='${git_email}'." >&2
        exit 1
    fi

    local expected_bot_alias
    expected_bot_alias="!git -c user.name=\"$(escape_sh_double_quoted "${git_name}")\" -c user.email=\"$(escape_sh_double_quoted "${git_email}")\""

    # Load last Soveraign-managed Git identity values so intentional declarative updates reconcile
    # cleanly while unmanaged operator/pre-existing conflicts are detected and reported.
    local prev_name="" prev_email="" prev_bot_alias=""
    if [[ -f "${GIT_IDENTITY_STATE}" ]]; then
        local SOVERAIGN_MANAGED_GIT_USER_NAME=""
        local SOVERAIGN_MANAGED_GIT_USER_EMAIL=""
        local SOVERAIGN_MANAGED_GIT_BOT_ALIAS=""
        # shellcheck disable=SC1090
        source "${GIT_IDENTITY_STATE}"
        prev_name="${SOVERAIGN_MANAGED_GIT_USER_NAME:-}"
        prev_email="${SOVERAIGN_MANAGED_GIT_USER_EMAIL:-}"
        prev_bot_alias="${SOVERAIGN_MANAGED_GIT_BOT_ALIAS:-}"
    elif [[ -f "${MANAGED_GITCONFIG}" ]]; then
        prev_name="$(git config --file "${MANAGED_GITCONFIG}" --no-includes --get user.name 2>/dev/null || true)"
        prev_email="$(git config --file "${MANAGED_GITCONFIG}" --no-includes --get user.email 2>/dev/null || true)"
        if [[ -n "${prev_name}" && -n "${prev_email}" ]]; then
            prev_bot_alias="!git -c user.name=\"$(escape_sh_double_quoted "${prev_name}")\" -c user.email=\"$(escape_sh_double_quoted "${prev_email}")\""
        fi
    fi

    local key desired prev current
    local -a existing_values=()
    local -A desired_map=(
        [user.name]="${git_name}"
        [user.email]="${git_email}"
        [alias.bot]="${expected_bot_alias}"
    )
    local -A prev_map=(
        [user.name]="${prev_name}"
        [user.email]="${prev_email}"
        [alias.bot]="${prev_bot_alias}"
    )

    if [[ -f "${global_gitconfig}" ]]; then
        for key in user.name user.email alias.bot; do
            desired="${desired_map[${key}]}"
            prev="${prev_map[${key}]}"
            mapfile -t existing_values < <(git config --file "${global_gitconfig}" --no-includes --get-all "${key}" 2>/dev/null || true)
            if (( ${#existing_values[@]} > 1 )); then
                echo "ERROR: Conflicting duplicate global Git config entries for '${key}' in '${global_gitconfig}'. Resolve the duplicates so commits are not misattributed." >&2
                exit 1
            fi
            if (( ${#existing_values[@]} == 1 )); then
                current="${existing_values[0]}"
                if [[ "${current}" != "${desired}" ]]; then
                    if [[ -z "${prev}" || "${current}" != "${prev}" ]]; then
                        echo "ERROR: Conflicting global Git identity in '${global_gitconfig}' for '${key}': found '${current}', but declarative configuration specifies '${desired}'. Update SOVERAIGN_GIT_USER_NAME/SOVERAIGN_GIT_USER_EMAIL or remove the conflicting entry in '${global_gitconfig}'." >&2
                        exit 1
                    fi
                fi
            fi
        done

        # Remove legacy v0.1.0 include.path pointing only to Soveraign's old managed include file
        # so it cannot shadow ~/.gitconfig, while preserving any operator-added include.path entries.
        local managed_regex
        managed_regex="^$(escape_ere "${MANAGED_GITCONFIG}")$"
        if git config --file "${global_gitconfig}" --no-includes --get-all include.path 2>/dev/null | grep -Fxq "${MANAGED_GITCONFIG}"; then
            git config --file "${global_gitconfig}" --unset-all include.path "${managed_regex}" || true
        fi
    fi

    rm -f "${MANAGED_GITCONFIG}"

    # Reconcile directly in ~/.gitconfig so both `git config --get` and `git config --global --get`
    # (required by git-visual-commits for alias.bot) resolve consistently without modifying unrelated settings.
    for key in user.name user.email alias.bot; do
        desired="${desired_map[${key}]}"
        current="$(git config --file "${global_gitconfig}" --no-includes --get "${key}" 2>/dev/null || true)"
        if [[ "${current}" != "${desired}" ]]; then
            git config --file "${global_gitconfig}" "${key}" "${desired}"
        fi
    done

    {
        printf 'SOVERAIGN_MANAGED_GIT_USER_NAME=%q\n' "${git_name}"
        printf 'SOVERAIGN_MANAGED_GIT_USER_EMAIL=%q\n' "${git_email}"
        printf 'SOVERAIGN_MANAGED_GIT_BOT_ALIAS=%q\n' "${expected_bot_alias}"
    } > "${GIT_IDENTITY_STATE}"

    # Verify effective resolution (including custom include.path or /etc/gitconfig) cannot silently
    # conflict with or override the declared digital colleague identity regardless of include order.
    local effective global_val eff_entry
    local -a effective_values=()
    for key in user.name user.email alias.bot; do
        desired="${desired_map[${key}]}"
        global_val="$(git config --global --get "${key}" 2>/dev/null || true)"
        effective="$(cd /tmp && git config --get "${key}" 2>/dev/null || true)"
        if [[ "${global_val}" != "${desired}" ]]; then
            echo "ERROR: Global Git config verification failed for '${key}': expected '${desired}', got '${global_val}'." >&2
            exit 1
        fi
        if [[ "${effective}" != "${desired}" ]]; then
            echo "ERROR: Conflicting effective Git identity for '${key}': resolved to '${effective}' instead of declared '${desired}'. Check custom include.path entries in '${global_gitconfig}' or /etc/gitconfig." >&2
            exit 1
        fi
        mapfile -t effective_values < <(cd /tmp && git config --get-all "${key}" 2>/dev/null || true)
        for eff_entry in "${effective_values[@]}"; do
            if [[ "${eff_entry}" != "${desired}" ]]; then
                echo "ERROR: Conflicting effective Git identity for '${key}': found '${eff_entry}' alongside declared '${desired}'. Check custom include.path entries in '${global_gitconfig}' or /etc/gitconfig." >&2
                exit 1
            fi
        done
    done
}

apply_runtime_identity() {
    # Persist non-secret runtime identity metadata for interactive shells and tools.
    {
        printf 'SOVERAIGN_AGENT_NAME=%q\n' "${SOVERAIGN_AGENT_NAME:-agent}"
        printf 'SOVERAIGN_AGENT_DISPLAY_NAME=%q\n' "${SOVERAIGN_AGENT_DISPLAY_NAME:-${SOVERAIGN_AGENT_NAME:-agent}}"
        printf 'SOVERAIGN_INSTANCE_NAME=%q\n' "${SOVERAIGN_INSTANCE_NAME:-$(hostname)}"
        printf 'SOVERAIGN_WORKSPACE_DIR=%q\n' "${WORKSPACE_DIR}"
        printf 'SOVERAIGN_PERSONALITY_DIR=%q\n' "${SOVERAIGN_PERSONALITY_DIR:-/etc/soveraign/identity}"
        if [[ -n "${SOVERAIGN_GIT_USER_NAME:-}" ]]; then
            printf 'SOVERAIGN_GIT_USER_NAME=%q\n' "${SOVERAIGN_GIT_USER_NAME}"
        fi
        if [[ -n "${SOVERAIGN_GIT_USER_EMAIL:-}" ]]; then
            printf 'SOVERAIGN_GIT_USER_EMAIL=%q\n' "${SOVERAIGN_GIT_USER_EMAIL}"
        fi
        printf 'SOVERAIGN_CODEBELT_SKILLS_ENABLED=%q\n' "${SOVERAIGN_CODEBELT_SKILLS_ENABLED:-true}"
        printf 'SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS=%q\n' "${SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS:-86400}"
        if [[ -n "${SOVERAIGN_SKILLS_REPO:-}" ]]; then
            printf 'SOVERAIGN_SKILLS_REPO=%q\n' "${SOVERAIGN_SKILLS_REPO}"
        fi
        if [[ -n "${SOVERAIGN_SKILLS_REF:-}" ]]; then
            printf 'SOVERAIGN_SKILLS_REF=%q\n' "${SOVERAIGN_SKILLS_REF}"
        fi
    } > "${CONFIG_DIR}/identity.env"

    reconcile_git_identity

    # Set sensible Git defaults only if unset by the user.
    if ! git config --file "${HOME}/.gitconfig" --no-includes --get init.defaultBranch >/dev/null 2>&1; then
        git config --file "${HOME}/.gitconfig" init.defaultBranch main
    fi
}

write_etc_env_line() {
    local key="$1"
    local val="${2:-}"
    # Escape backslashes and double quotes for pam_env /etc/environment syntax.
    val="${val//\\/\\\\}"
    val="${val//\"/\\\"}"
    printf '%s="%s"\n' "${key}" "${val}"
}

sync_system_environment() {
    # Populate /etc/environment so PAM-initialized SSH sessions (both interactive
    # and non-interactive command execution) inherit the full Soveraign PATH,
    # toolchain variables, timezone, and non-secret instance metadata.
    local tmp_env
    tmp_env="$(mktemp /tmp/soveraign-env.XXXXXX)"
    {
        write_etc_env_line LANG "${LANG:-en_US.UTF-8}"
        write_etc_env_line LC_ALL "${LC_ALL:-en_US.UTF-8}"
        write_etc_env_line LANGUAGE "${LANGUAGE:-en_US:en}"
        write_etc_env_line TZ "${TZ:-UTC}"
        write_etc_env_line DOTNET_ROOT "${DOTNET_ROOT:-/usr/share/dotnet}"
        write_etc_env_line DOTNET_CLI_TELEMETRY_OPTOUT "${DOTNET_CLI_TELEMETRY_OPTOUT:-1}"
        write_etc_env_line DOTNET_NOLOGO "${DOTNET_NOLOGO:-1}"
        write_etc_env_line GOROOT "${GOROOT:-/usr/local/go}"
        write_etc_env_line GOPATH "${GOPATH:-${HOME}/.local/share/go}"
        write_etc_env_line NPM_CONFIG_PREFIX "${NPM_CONFIG_PREFIX:-${HOME}/.local/npm-global}"
        write_etc_env_line POWERSHELL_TELEMETRY_OPTOUT "${POWERSHELL_TELEMETRY_OPTOUT:-1}"
        write_etc_env_line POWERSHELL_UPDATECHECK "${POWERSHELL_UPDATECHECK:-Off}"
        write_etc_env_line PATH "${PATH}"
        write_etc_env_line SOVERAIGN_AGENT_NAME "${SOVERAIGN_AGENT_NAME:-agent}"
        write_etc_env_line SOVERAIGN_AGENT_DISPLAY_NAME "${SOVERAIGN_AGENT_DISPLAY_NAME:-${SOVERAIGN_AGENT_NAME:-agent}}"
        write_etc_env_line SOVERAIGN_INSTANCE_NAME "${SOVERAIGN_INSTANCE_NAME:-$(hostname)}"
        write_etc_env_line SOVERAIGN_WORKSPACE_DIR "${WORKSPACE_DIR}"
        write_etc_env_line SOVERAIGN_PERSONALITY_DIR "${SOVERAIGN_PERSONALITY_DIR:-/etc/soveraign/identity}"
        if [[ -n "${SOVERAIGN_GIT_USER_NAME:-}" ]]; then
            write_etc_env_line SOVERAIGN_GIT_USER_NAME "${SOVERAIGN_GIT_USER_NAME}"
        fi
        if [[ -n "${SOVERAIGN_GIT_USER_EMAIL:-}" ]]; then
            write_etc_env_line SOVERAIGN_GIT_USER_EMAIL "${SOVERAIGN_GIT_USER_EMAIL}"
        fi
        write_etc_env_line SOVERAIGN_CODEBELT_SKILLS_ENABLED "${SOVERAIGN_CODEBELT_SKILLS_ENABLED:-true}"
        write_etc_env_line SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS "${SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS:-86400}"
        if [[ -n "${SOVERAIGN_SKILLS_REPO:-}" ]]; then
            write_etc_env_line SOVERAIGN_SKILLS_REPO "${SOVERAIGN_SKILLS_REPO}"
        fi
        if [[ -n "${SOVERAIGN_SKILLS_REF:-}" ]]; then
            write_etc_env_line SOVERAIGN_SKILLS_REF "${SOVERAIGN_SKILLS_REF}"
        fi
    } > "${tmp_env}"

    sudo -n install -o root -g root -m 0644 "${tmp_env}" /etc/environment
    rm -f "${tmp_env}"
}

bootstrap_codebelt_skills() {
    if ! is_truthy "${SOVERAIGN_CODEBELT_SKILLS_ENABLED:-true}"; then
        return 0
    fi
    if ! command -v soveraign-sync-skills >/dev/null 2>&1; then
        return 0
    fi

    # Fast synchronous offline path: when valid skills are already present on
    # persistent storage, reconcile runtime links offline without contacting GitHub.
    # Lock contention returns exit code 75 instead of 0 so we never mistake a
    # concurrent sync (which may fail on an empty home) for a verified install.
    local offline_rc=0
    soveraign-sync-skills sync --initial --offline-only --non-blocking >/dev/null 2>&1 || offline_rc=$?
    if [[ "${offline_rc}" -eq 0 ]]; then
        return 0
    fi

    # Fresh empty persistent home, invalid state, reconciliation failure, or lock
    # contention: decouple initial provisioning from container and SSH startup so
    # unreachable upstream services (or waiting for a concurrent sync lock) cannot
    # delay SSH availability or Kubernetes readiness. tini (PID 1) reaps this
    # background subshell cleanly when the bounded sync completes.
    (
        if ! soveraign-sync-skills sync --initial; then
            echo "WARNING: Initial Codebelt Agentic skills provisioning did not complete; container startup continues and you can retry with 'soveraign-sync-skills sync'." >&2
        fi
    ) </dev/null &
}

merge_declarative_authorized_keys() {
    local auth_keys="${HOME}/.ssh/authorized_keys"
    local declared=""
    local tmp_out

    if [[ -n "${SOVERAIGN_SSH_AUTHORIZED_KEYS:-}" ]]; then
        declared="${SOVERAIGN_SSH_AUTHORIZED_KEYS}"
    fi
    if [[ -n "${SOVERAIGN_SSH_AUTHORIZED_KEYS_FILE:-}" ]]; then
        if [[ ! -r "${SOVERAIGN_SSH_AUTHORIZED_KEYS_FILE}" ]]; then
            echo "ERROR: SOVERAIGN_SSH_AUTHORIZED_KEYS_FILE='${SOVERAIGN_SSH_AUTHORIZED_KEYS_FILE}' is not readable." >&2
            exit 1
        fi
        if [[ -n "${declared}" ]]; then
            declared="${declared}"$'\n'"$(cat "${SOVERAIGN_SSH_AUTHORIZED_KEYS_FILE}")"
        else
            declared="$(cat "${SOVERAIGN_SSH_AUTHORIZED_KEYS_FILE}")"
        fi
    fi

    # Strip blank lines and comments from declared keys while keeping valid key lines.
    local cleaned
    cleaned="$(printf '%s\n' "${declared}" | sed 's/\r$//' | awk 'NF > 0 && $0 !~ /^[[:space:]]*#/ { print }')"

    if [[ -z "${cleaned}" && ! -f "${auth_keys}" ]]; then
        return 0
    fi

    tmp_out="$(mktemp "${HOME}/.ssh/.auth_keys.out.XXXXXX")"

    if [[ -f "${auth_keys}" && ! -r "${auth_keys}" ]]; then
        sudo -n chown "$(id -u):$(id -g)" "${auth_keys}"
    fi
    if [[ -f "${auth_keys}" ]]; then
        # Keep every unmanaged (operator or third-party) line and drop only the
        # Soveraign-managed block. Refuse to rewrite the file when the markers are
        # not strictly paired, because guessing where an unclosed block ends could
        # either drop operator keys or silently keep revoked managed keys.
        if ! awk -v s="${AUTH_KEYS_START}" -v e="${AUTH_KEYS_END}" '
            $0 == s { if (skip) { bad = 1; exit } skip = 1; next }
            $0 == e { if (!skip) { bad = 1; exit } skip = 0; next }
            !skip { print }
            END { if (bad || skip) exit 3 }
        ' "${auth_keys}" > "${tmp_out}"; then
            rm -f "${tmp_out}"
            echo "ERROR: ${auth_keys} contains unpaired '${AUTH_KEYS_START}' / '${AUTH_KEYS_END}' markers. Repair or remove the incomplete managed block, then restart; the file was left unchanged." >&2
            exit 1
        fi
    fi

    if [[ -n "${cleaned}" ]]; then
        if [[ -s "${tmp_out}" && "$(tail -c 1 "${tmp_out}" | wc -l)" -eq 0 ]]; then
            printf '\n' >> "${tmp_out}"
        fi
        {
            printf '%s\n' "${AUTH_KEYS_START}"
            printf '%s\n' "${cleaned}"
            printf '%s\n' "${AUTH_KEYS_END}"
        } >> "${tmp_out}"
    fi

    # Atomically replace the file inside the agent-owned ~/.ssh so a previously
    # root-owned authorized_keys is also reclaimed as 0600 agent-owned.
    chmod 0600 "${tmp_out}"
    mv -f "${tmp_out}" "${auth_keys}"
}

derive_public_host_key() {
    # Pass paths as positional arguments so they are never parsed as shell syntax
    # by the root shell that performs the redirection.
    sudo -n sh -c 'ssh-keygen -y -f "$1" > "$2"' soveraign-derive-host-key "$1" "$1.pub"
}

prepare_ssh_host_keys() {
    local host_key_dir="$1"
    local key_types=(ed25519 rsa ecdsa)
    local kt cand found_any=false

    mkdir -p "$(dirname "${host_key_dir}")"
    # Directory 0755 root:root lets non-root users read public *.pub fingerprints
    # while every private host key remains strictly 0600 root:root.
    sudo -n install -d -o root -g root -m 0755 "${host_key_dir}"

    for kt in "${key_types[@]}"; do
        if sudo -n test -s "${host_key_dir}/ssh_host_${kt}_key"; then
            sudo -n chown root:root "${host_key_dir}/ssh_host_${kt}_key"
            sudo -n chmod 0600 "${host_key_dir}/ssh_host_${kt}_key"
            if ! sudo -n test -s "${host_key_dir}/ssh_host_${kt}_key.pub"; then
                derive_public_host_key "${host_key_dir}/ssh_host_${kt}_key"
            fi
            sudo -n chown root:root "${host_key_dir}/ssh_host_${kt}_key.pub"
            sudo -n chmod 0644 "${host_key_dir}/ssh_host_${kt}_key.pub"
            found_any=true
            continue
        fi

        # Preserve any missing compatible pilot host key type from prior manual setups
        # (recognizing both standard ssh_host_<type>_key and pilot sshd_host_<type>_key names).
        local legacy_dir prefix imported=false
        for legacy_dir in "${HOME}/.ssh/host_keys" "${HOME}/.ssh"; do
            for prefix in ssh_host sshd_host; do
                cand="${legacy_dir}/${prefix}_${kt}_key"
                if sudo -n test -f "${cand}" && sudo -n test ! -L "${cand}" && sudo -n test -s "${cand}" && sudo -n ssh-keygen -y -f "${cand}" >/dev/null 2>&1; then
                    sudo -n install -o root -g root -m 0600 "${cand}" "${host_key_dir}/ssh_host_${kt}_key"
                    derive_public_host_key "${host_key_dir}/ssh_host_${kt}_key"
                    sudo -n chown root:root "${host_key_dir}/ssh_host_${kt}_key.pub"
                    sudo -n chmod 0644 "${host_key_dir}/ssh_host_${kt}_key.pub"
                    echo "Preserved existing SSH ${kt} host key from '${cand}' into '${host_key_dir}'."
                    found_any=true
                    imported=true
                    break
                fi
            done
            if [[ "${imported}" == "true" ]]; then
                break
            fi
        done
    done

    if [[ "${found_any}" == "false" ]]; then
        sudo -n ssh-keygen -q -t ed25519 -N '' -f "${host_key_dir}/ssh_host_ed25519_key"
        sudo -n chown root:root "${host_key_dir}/ssh_host_ed25519_key" "${host_key_dir}/ssh_host_ed25519_key.pub"
        sudo -n chmod 0600 "${host_key_dir}/ssh_host_ed25519_key"
        sudo -n chmod 0644 "${host_key_dir}/ssh_host_ed25519_key.pub"
        echo "Generated persistent instance SSH ed25519 host key in '${host_key_dir}'."
    fi
}

configure_sshd() {
    local ssh_port="${SOVERAIGN_SSH_PORT:-2222}"
    local ssh_listen="${SOVERAIGN_SSH_LISTEN_ADDRESS:-127.0.0.1}"
    local host_key_dir="${SOVERAIGN_SSH_HOST_KEY_DIR:-${CONFIG_DIR}/ssh/host_keys}"
    local runtime_dir="/run/soveraign"
    local sshd_config="${runtime_dir}/sshd_config"
    local runtime_user tmp_cfg kt
    runtime_user="$(id -un)"

    if [[ ! "${host_key_dir}" =~ ^/[A-Za-z0-9._/-]+$ ]]; then
        # The path is written into sshd_config and handled by root; restrict it to a
        # conservative character set so it can never inject config or shell syntax.
        echo "ERROR: Invalid SOVERAIGN_SSH_HOST_KEY_DIR='${host_key_dir}'. Expected an absolute path containing only letters, digits, '.', '_', '-', and '/'." >&2
        exit 1
    fi
    if [[ ! "${ssh_port}" =~ ^[0-9]+$ ]] || (( ssh_port < 1 || ssh_port > 65535 )); then
        echo "ERROR: Invalid SOVERAIGN_SSH_PORT='${ssh_port}'. Expected integer between 1 and 65535." >&2
        exit 1
    fi
    if [[ -z "${ssh_listen}" || ! "${ssh_listen}" =~ ^[0-9A-Fa-f:.]+$ ]]; then
        echo "ERROR: Invalid SOVERAIGN_SSH_LISTEN_ADDRESS='${ssh_listen}'. Expected an IPv4 or IPv6 listen address (for example 127.0.0.1 or 0.0.0.0)." >&2
        exit 1
    fi
    if [[ ! -x /usr/sbin/sshd ]]; then
        echo "ERROR: OpenSSH Server (/usr/sbin/sshd) is not installed." >&2
        exit 1
    fi

    sync_system_environment
    merge_declarative_authorized_keys
    prepare_ssh_host_keys "${host_key_dir}"

    sudo -n install -d -o root -g root -m 0755 /run/sshd "${runtime_dir}"

    tmp_cfg="$(mktemp /tmp/soveraign-sshd-config.XXXXXX)"
    {
        printf '# Generated deterministically by soveraign-entrypoint\n'
        printf 'Port %s\n' "${ssh_port}"
        printf 'ListenAddress %s\n' "${ssh_listen}"
        printf 'PidFile %s/sshd.pid\n' "${runtime_dir}"
        for kt in ed25519 rsa ecdsa; do
            if sudo -n test -s "${host_key_dir}/ssh_host_${kt}_key"; then
                printf 'HostKey %s/ssh_host_%s_key\n' "${host_key_dir}" "${kt}"
            fi
        done
        # Allow only the image's configured runtime user (AGENT_USER build arg).
        printf 'AllowUsers %s\n' "${runtime_user}"
        cat <<'EOF'
PermitRootLogin no
StrictModes yes
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
AuthenticationMethods publickey
PasswordAuthentication no
PermitEmptyPasswords no
KbdInteractiveAuthentication no
UsePAM yes
AllowTcpForwarding yes
AllowStreamLocalForwarding yes
GatewayPorts no
X11Forwarding no
PrintMotd no
AcceptEnv LANG LC_* COLORTERM TERM
ClientAliveInterval 60
ClientAliveCountMax 3
Subsystem sftp /usr/lib/openssh/sftp-server
EOF
    } > "${tmp_cfg}"

    sudo -n install -o root -g root -m 0644 "${tmp_cfg}" "${sshd_config}"
    rm -f "${tmp_cfg}"

    # Fail fast with transparent diagnostics if sshd configuration is invalid.
    sudo -n /usr/sbin/sshd -t -f "${sshd_config}"

    echo "Soveraign SSH enabled on ${ssh_listen}:${ssh_port} (public-key auth only, user '${runtime_user}')."
    for kt in ed25519 rsa ecdsa; do
        if [[ -r "${host_key_dir}/ssh_host_${kt}_key.pub" ]]; then
            ssh-keygen -lf "${host_key_dir}/ssh_host_${kt}_key.pub"
        fi
    done

    if [[ ! -s "${HOME}/.ssh/authorized_keys" ]]; then
        echo "NOTE: ${HOME}/.ssh/authorized_keys is currently empty. Add an operator public key via SOVERAIGN_SSH_AUTHORIZED_KEYS or directly into ${HOME}/.ssh/authorized_keys to authenticate."
    fi
}

ensure_mount_ownership
ensure_directories
seed_defaults
apply_runtime_identity

if is_default_command "$@"; then
    if is_truthy "${SOVERAIGN_SSH_ENABLED:-false}"; then
        configure_sshd
        bootstrap_codebelt_skills
        exec sudo -n /usr/sbin/sshd -D -e -f /run/soveraign/sshd_config
    fi

    bootstrap_codebelt_skills
    exec sleep infinity
fi

exec "$@"
