#!/usr/bin/env bash
# Shared by the local installers and the remote rollout payload.

reject_justin() {
  local name
  for name in "$@"; do
    case "$name" in
      *[Jj][Uu][Ss][Tt][Ii][Nn]*)
        printf '安全熔断：禁止涉及 Justin 的主机或别名 %s\n' "$name" >&2
        return 1
        ;;
    esac
  done
}

require_allowed_host() {
  local name key
  name=$(hostname) || return 1
  if [[ -z "$name" ]]; then
    printf '无法确定当前主机名，已中止。\n' >&2
    return 1
  fi
  reject_justin "$@" "$name" "${HOSTNAME:-}" || return 1
  if [[ $(uname -s) == Darwin ]]; then
    for key in ComputerName LocalHostName HostName; do
      if name=$(scutil --get "$key" 2>/dev/null); then
        reject_justin "$name" || return 1
      fi
    done
  fi
}

resolve_direct_ssh_host() {
  local ssh_config="$HOME/.ssh/config" target=$1 config field value host=
  reject_justin "$target" || return 1
  # Match exec and included files could run commands during ssh -G.
  if [[ -e "$ssh_config" ]]; then
    if [[ ! -r "$ssh_config" ]] ||
       LC_ALL=C grep -Eiq '^[[:space:]]*(include|match)([[:space:]=]|$)' "$ssh_config"; then
      printf '无法安全地解析 SSH 配置 %s，需使用静态 Host 条目。\n' "$ssh_config" >&2
      return 1
    fi
  else
    ssh_config=/dev/null
  fi
  if ! config=$(ssh -G -F "$ssh_config" -o CanonicalizeHostname=no -- "$target" 2>/dev/null); then
    printf '无法解析 SSH 目标 %s\n' "$target" >&2
    return 1
  fi
  while read -r field value; do
    case "$field" in
      hostname)
        reject_justin "$value" || return 1
        host=$value
        ;;
      hostkeyalias)
        reject_justin "$value" || return 1
        ;;
      proxycommand|proxyjump|knownhostscommand)
        if [[ -n "$value" && "$value" != none ]]; then
          printf '仅支持可验证的直连 SSH 目标 %s\n' "$target" >&2
          return 1
        fi
        ;;
    esac
  done <<< "$config"
  if [[ ! "$host" =~ ^[[:alnum:]_.:-]+$ ]]; then
    printf 'SSH 目标 %s 缺少有效的 HostName。\n' "$target" >&2
    return 1
  fi
  printf '%s\n' "$host"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -euo pipefail
  require_allowed_host "$@"
  for target in "$@"; do
    resolve_direct_ssh_host "$target" >/dev/null
  done
fi
