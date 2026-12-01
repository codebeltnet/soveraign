#!/usr/bin/env bash
set -euo pipefail

# Soveraign container entrypoint.
# Runs as the dedicated non-root runtime user (agent, UID 1000 / GID 1000).
# Separates immutable software distribution from mutable persistent state and
# applies runtime agent identity configuration without rebuilding the image.

SKEL_DIR="/etc/soveraign/skel"
WORKSPACE_DIR="${SOVERAIGN_WORKSPACE_DIR:-/workspace}"
CONFIG_DIR="${HOME}/.config/soveraign"
MANAGED_GITCONFIG="${CONFIG_DIR}/gitconfig"

ensure_directories() {
    mkdir -p \
        "${HOME}/.local/bin" \
        "${HOME}/.local/npm-global/bin" \
        "${HOME}/.local/share/go" \
        "${HOME}/.config/powershell" \
        "${HOME}/.cache" \
        "${HOME}/.agent/skills" \
        "${HOME}/.agent/mcp" \
        "${CONFIG_DIR}"

    if [[ ! -d "${HOME}/.ssh" ]]; then
        mkdir -p "${HOME}/.ssh"
        chmod 0700 "${HOME}/.ssh"
    fi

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

apply_runtime_identity() {
    # Persist non-secret runtime identity metadata for interactive shells and tools.
    {
        printf 'SOVERAIGN_AGENT_NAME=%q\n' "${SOVERAIGN_AGENT_NAME:-agent}"
        printf 'SOVERAIGN_AGENT_DISPLAY_NAME=%q\n' "${SOVERAIGN_AGENT_DISPLAY_NAME:-${SOVERAIGN_AGENT_NAME:-agent}}"
        printf 'SOVERAIGN_INSTANCE_NAME=%q\n' "${SOVERAIGN_INSTANCE_NAME:-$(hostname)}"
        printf 'SOVERAIGN_WORKSPACE_DIR=%q\n' "${WORKSPACE_DIR}"
        printf 'SOVERAIGN_PERSONALITY_DIR=%q\n' "${SOVERAIGN_PERSONALITY_DIR:-/etc/soveraign/identity}"
    } > "${CONFIG_DIR}/identity.env"

    # Configure Git identity declaratively via an included config file so image
    # rebuilds are never required and supervisor/agent local overrides are preserved.
    if [[ -n "${SOVERAIGN_GIT_USER_NAME:-}" || -n "${SOVERAIGN_GIT_USER_EMAIL:-}" ]]; then
        : > "${MANAGED_GITCONFIG}"
        if [[ -n "${SOVERAIGN_GIT_USER_NAME:-}" ]]; then
            git config --file "${MANAGED_GITCONFIG}" user.name "${SOVERAIGN_GIT_USER_NAME}"
        fi
        if [[ -n "${SOVERAIGN_GIT_USER_EMAIL:-}" ]]; then
            git config --file "${MANAGED_GITCONFIG}" user.email "${SOVERAIGN_GIT_USER_EMAIL}"
        fi

        if ! git config --file "${HOME}/.gitconfig" --get-all include.path 2>/dev/null | grep -Fxq "${MANAGED_GITCONFIG}"; then
            git config --file "${HOME}/.gitconfig" --add include.path "${MANAGED_GITCONFIG}"
        fi
    fi

    # Set sensible Git defaults only if unset by the user.
    if ! git config --file "${HOME}/.gitconfig" --get init.defaultBranch >/dev/null 2>&1; then
        git config --file "${HOME}/.gitconfig" init.defaultBranch main
    fi
}

ensure_directories
seed_defaults
apply_runtime_identity

if [[ $# -eq 0 ]]; then
    exec sleep infinity
fi

exec "$@"
