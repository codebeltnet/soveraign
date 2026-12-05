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
