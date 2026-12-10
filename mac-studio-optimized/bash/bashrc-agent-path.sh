#!/usr/bin/env bash
# Source before the non-interactive return in ~/.bashrc. Keep startup silent.
case "${HOSTNAME:-}" in
  *[Jj][Uu][Ss][Tt][Ii][Nn]*) return 0 ;;
esac

_dotfiles_prepend_path() {
  if [[ -d "$1" && ":${PATH:-}:" != *":$1:"* ]]; then
    PATH="$1${PATH:+:$PATH}"
  fi
}

_dotfiles_prepend_path "$HOME/.bun/bin"
_dotfiles_prepend_path "$HOME/.local/bin"
_dotfiles_prepend_path "$HOME/.local/share/mise/shims"
unset -f _dotfiles_prepend_path
export PATH
