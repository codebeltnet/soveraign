# Soveraign default Bash configuration

case $- in
    *i*) ;;
      *) return ;;
esac

HISTCONTROL=ignoreboth:erasedups
HISTSIZE=10000
HISTFILESIZE=20000
shopt -s histappend checkwinsize

if [[ -f /etc/bash_completion ]]; then
    # shellcheck disable=SC1091
    . /etc/bash_completion
fi

if [[ -f "${HOME}/.config/soveraign/identity.env" ]]; then
    # shellcheck disable=SC1091
    set -a
    . "${HOME}/.config/soveraign/identity.env"
    set +a
fi

export EDITOR=nvim
export VISUAL=nvim
export PAGER=less

alias ll='eza -la --git'
alias la='eza -a'
alias ls='eza'
alias cat='bat --paging=never'

if command -v starship >/dev/null 2>&1; then
    eval "$(starship init bash)"
fi

# Interactive maintenance boundary: trigger a non-blocking, interval-gated
# Codebelt Agentic skills refresh when stale and no AI runtime is active.
if [[ "${SOVERAIGN_CODEBELT_SKILLS_ENABLED:-true}" =~ ^(1|true|TRUE|yes|YES|on|ON)$ ]] \
    && [[ "${SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS:-86400}" =~ ^[1-9][0-9]*$ ]] \
    && command -v soveraign-sync-skills >/dev/null 2>&1 \
    && [[ -f "${HOME}/.config/soveraign/skills-state.json" ]]; then
    _soveraign_last_checked="$(jq -r '.lastCheckedEpoch // 0' "${HOME}/.config/soveraign/skills-state.json" 2>/dev/null || echo 0)"
    _soveraign_now="$(date -u '+%s')"
    if [[ "${_soveraign_last_checked}" =~ ^[0-9]+$ ]] && (( _soveraign_now - _soveraign_last_checked >= ${SOVERAIGN_SKILLS_REFRESH_INTERVAL_SECONDS:-86400} )); then
        ( soveraign-sync-skills sync --if-stale --non-blocking >>"${HOME}/.config/soveraign/skills-refresh.log" 2>&1 & )
    fi
    unset _soveraign_last_checked _soveraign_now
fi
