# Colored per-host badge for interactive Zsh prompts so Rex panes across Macs
# (Mac Studio / Mac mini / MacBook Pro) are distinguishable at a glance.

[[ -o interactive ]] || return 0

case "${HOST:-}" in
  *[Jj][Uu][Ss][Tt][Ii][Nn]*) return 0 ;;
esac

[[ -n "${_DOTFILES_HOST_BADGE_APPLIED:-}" ]] && return 0
_DOTFILES_HOST_BADGE_APPLIED=1

_dotfiles_apply_host_badge() {
  local raw_host="${DOTFILES_HOST_BADGE:-}"
  if [[ -z "$raw_host" ]]; then
    if [[ ${OSTYPE:-} == darwin* ]]; then
      raw_host=$(/usr/sbin/scutil --get LocalHostName 2>/dev/null || hostname -s 2>/dev/null || print -r -- "${HOST%%.*}")
    else
      raw_host=$(hostname -s 2>/dev/null || print -r -- "${HOST%%.*}")
    fi
  fi

  local lower="${raw_host:l}"
  case "$lower" in
    *justin*) return 0 ;;
  esac

  local label="$raw_host"
  local color="%F{214}"
  case "$lower" in
    *studio*)
      label="Studio"
      color="%F{39}"
      ;;
    *mac-mini*|*macmini*)
      label="Mini"
      color="%F{42}"
      ;;
    *macbook-pro*|*mbp*)
      label="MBP"
      color="%F{177}"
      ;;
  esac

  local badge="%B${color}[${label}]%f%b"
  if [[ -z "${PROMPT:-}" || "$PROMPT" == "%n@%m %1~ %# " || "$PROMPT" == "%m%# " ]]; then
    PROMPT="${badge} %1~ %# "
  elif [[ "$PROMPT" != *"[${label}]"* ]]; then
    PROMPT="${badge} ${PROMPT}"
  fi
}

_dotfiles_apply_host_badge
unfunction _dotfiles_apply_host_badge 2>/dev/null || true
