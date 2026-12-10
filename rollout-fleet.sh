#!/usr/bin/env bash
set -euo pipefail

apply=false
with_sudo_services=false
filter=
for arg in "$@"; do
  case "$arg" in
    --apply) apply=true ;;
    --with-sudo-services) with_sudo_services=true ;;
    --host=*)
      filter=${arg#--host=}
      if [[ -z "$filter" ]]; then
        echo "--host= requires an SSH alias" >&2
        exit 2
      fi
      ;;
    -h|--help)
      echo "Usage: bash $0 [--host=<alias>] [--apply] [--with-sudo-services]"
      echo "Preview validates the allowlist locally. --apply connects to the selected hosts."
      exit 0
      ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

repo_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=mac-studio-optimized/host-guard.sh
source "$repo_dir/mac-studio-optimized/host-guard.sh"
require_allowed_host "$filter"

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

hosts="$repo_dir/hosts.fleet.conf"
if [[ -f "$repo_dir/hosts.fleet.local.conf" ]]; then
  hosts="$repo_dir/hosts.fleet.local.conf"
fi
ssh_config="$HOME/.ssh/config"

count=0
seen=' '
while read -r alias os remote_dir || [[ -n "$alias" ]]; do
  case "$alias" in
    ""|\#*) continue ;;
  esac
  reject_justin "$alias"
  [[ "$alias" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || die "无效的 SSH 别名：$alias"
  case "$os" in
    macos|linux) ;;
    *) die "别名 $alias 的 OS 必须为 macos 或 linux。" ;;
  esac
  case "$remote_dir" in
    /*|\~/*|\$HOME/*) ;;
    *) die "别名 $alias 的路径必须为绝对路径或以 ~/、\$HOME/ 开头。" ;;
  esac
  alias_lower=$(printf '%s' "$alias" | tr '[:upper:]' '[:lower:]')
  [[ "$seen" != *" $alias_lower "* ]] || die "白名单别名重复：$alias"
  seen="$seen$alias_lower "

  # Validate every entry before any real SSH connection, including unselected entries.
  [[ -r "$ssh_config" ]] || die "无法读取 $ssh_config"
  resolved=$(resolve_direct_ssh_host "$alias")
  if [[ -n "$filter" && "$alias" != "$filter" ]]; then
    continue
  fi
  aliases[count]=$alias
  platforms[count]=$os
  directories[count]=$remote_dir
  hostnames[count]=$resolved
  ((count += 1))
done < "$hosts"

if [[ "$count" -eq 0 ]]; then
  [[ -z "$filter" ]] || die "白名单没有启用别名 ${filter}。"
  echo "白名单为空。确认目标后，配置 hosts.fleet.local.conf。"
  exit 0
fi

if ! "$apply"; then
  for ((i = 0; i < count; i++)); do
    suffix=
    if "$with_sudo_services" && [[ "${platforms[i]}" == macos ]]; then
      suffix=' --with-sudo-services'
    fi
    printf '%s (%s) %s: git pull --ff-only origin main → apply-mac-studio-optimizations.sh --apply%s\n' \
      "${aliases[i]}" "${platforms[i]}" "${directories[i]}" "$suffix"
  done
  exit 0
fi

shell_quote() {
  local value=${1//\'/\'\\\'\'}
  printf "'%s'" "$value"
}

IFS= read -r -d '' remote_body <<'BASH' || true
set -euo pipefail
alias=$1
platform=$2
repo_dir=$3
with_sudo_services=$4
require_allowed_host "$alias"

case "$(uname -s):$platform" in
  Darwin:macos|Linux:linux) ;;
  *) die "主机 $alias 的系统与白名单不符。" ;;
esac
case "$repo_dir" in
  "~/"*|\$HOME/*) repo_dir="$HOME/${repo_dir#*/}" ;;
esac
cd -P -- "$repo_dir"
[[ "$(git rev-parse --show-toplevel)" == "$PWD" ]] || die "目标路径不是仓库根目录。"
[[ "$(git symbolic-ref --quiet --short HEAD)" == main ]] || die "目标仓库需要位于 main。"
status=$(git status --porcelain)
[[ -z "$status" ]] || die "目标仓库有本地改动。"
case "$(git remote get-url origin)" in
  git@github.com:hyeebeen/dotfiles.git|https://github.com/hyeebeen/dotfiles.git|https://github.com/hyeebeen/dotfiles) ;;
  *) die "目标仓库的 origin 必须是 hyeebeen/dotfiles。" ;;
esac
git pull --ff-only --no-rebase origin main
head=$(git rev-parse HEAD)
fetched=$(git rev-parse FETCH_HEAD)
[[ "$head" == "$fetched" ]] || die "目标 main 含有本地提交。"
if "$with_sudo_services"; then
  exec bash ./apply-mac-studio-optimizations.sh --apply --with-sudo-services
fi
exec bash ./apply-mac-studio-optimizations.sh --apply
BASH
remote_script="$(declare -f reject_justin require_allowed_host die)"$'\n'"$remote_body"

for ((i = 0; i < count; i++)); do
  tty=(-n -T)
  sudo_for_host=false
  if "$with_sudo_services" && [[ "${platforms[i]}" == macos ]]; then
    tty=(-t)
    sudo_for_host=true
  fi
  remote_command="bash -c $(shell_quote "$remote_script") dotfiles-rollout \
$(shell_quote "${aliases[i]}") $(shell_quote "${platforms[i]}") $(shell_quote "${directories[i]}") $sudo_for_host"
  printf '同步 %s\n' "${aliases[i]}"
  ssh -F "$ssh_config" "${tty[@]}" \
    -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=yes -o UpdateHostKeys=no \
    -o CanonicalizeHostname=no -o ProxyJump=none -o ProxyCommand=none -o KnownHostsCommand=none \
    -o ControlPath=none -o PermitLocalCommand=no -o RemoteCommand=none \
    -o ClearAllForwardings=yes -o ForwardAgent=no -o ForwardX11=no \
    -o "HostName=${hostnames[i]}" -- "${aliases[i]}" "$remote_command"
done
