# Silent, fast PATH bootstrap for non-login & non-interactive zsh shells
# (used by AI agents, Herdr, IDE subshells, and inbound SSH commands).
# Never print output or run slow interactive hooks here.

case "${HOST:-}" in
  *[Jj][Uu][Ss][Tt][Ii][Nn]*) return 0 ;;
esac

typeset -U path

_mac_studio_opt_path() {
  if [[ ${OSTYPE:-} == darwin* ]]; then
    local rex_bin="$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"
    local rex_app_bin="/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS"
    if [[ -d "$rex_bin" ]]; then
      path=("$rex_bin" $path)
    elif [[ -d "$rex_app_bin" ]]; then
      path=("$rex_app_bin" $path)
    fi

    [[ -d /usr/local/sbin ]] && path=(/usr/local/sbin $path)
    [[ -d /usr/local/bin ]] && path=(/usr/local/bin $path)
    [[ -d /opt/homebrew/sbin ]] && path=(/opt/homebrew/sbin $path)
    [[ -d /opt/homebrew/bin ]] && path=(/opt/homebrew/bin $path)
  fi

  [[ -d "$HOME/.bun/bin" ]] && path=("$HOME/.bun/bin" $path)
  [[ -d "$HOME/.local/bin" ]] && path=("$HOME/.local/bin" $path)
  [[ -d "$HOME/.local/share/mise/shims" ]] && path=("$HOME/.local/share/mise/shims" $path)
  [[ -d "$HOME/.orbstack/bin" ]] && path+=("$HOME/.orbstack/bin")

  export PATH
}

_mac_studio_opt_path

export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export HOMEBREW_NO_ANALYTICS=1
