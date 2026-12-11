#!/usr/bin/env bash
set -euo pipefail

apply=false
case "${1:-}" in
  "") ;;
  --apply) apply=true ;;
  -h|--help) echo "Usage: bash $0 [--apply]"; exit 0 ;;
  *) echo "Unknown option: $1" >&2; exit 2 ;;
esac
if [[ $# -gt 1 ]]; then
  echo "Usage: bash $0 [--apply]" >&2
  exit 2
fi

repo_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=mac-studio-optimized/host-guard.sh
source "$repo_dir/mac-studio-optimized/host-guard.sh"
require_allowed_host

if [[ $(uname -s) != Darwin ]]; then
  echo "此脚本仅用于 macOS。" >&2
  exit 1
fi

export PATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"
maxfiles="$repo_dir/services/macos-maxfiles/macos-maxfiles"
net_tuning="$repo_dir/services/macos-net-tuning/macos-net-tuning"
watchdog="$repo_dir/services/cursoruiviewservice-watchdog/cursoruiviewservice-watchdog"

nmbclusters=$(/usr/sbin/sysctl -n kern.ipc.nmbclusters 2>/dev/null || echo 0)
supports_net_tuning=false
if [[ "$nmbclusters" =~ ^[0-9]+$ ]] && (( nmbclusters >= 262144 )); then
  supports_net_tuning=true
fi

if ! "$apply"; then
  "$maxfiles" install
  if "$supports_net_tuning"; then
    "$net_tuning" install
  else
    printf '跳过 macos-net-tuning：当前主机 kern.ipc.nmbclusters=%s (< 262144)，内核不支持 32 MiB maxsockbuf。\n' "$nmbclusters"
  fi
  "$watchdog" install --auto-recycle
  exit 0
fi

sudo -v
"$maxfiles" install --apply
if "$supports_net_tuning"; then
  "$net_tuning" install --apply
else
  printf '跳过 macos-net-tuning：当前主机 kern.ipc.nmbclusters=%s (< 262144)，内核不支持 32 MiB maxsockbuf。\n' "$nmbclusters"
fi
"$watchdog" install --auto-recycle --apply

/usr/local/bin/macos-maxfiles status --json
if "$supports_net_tuning"; then
  /usr/local/bin/macos-net-tuning status --json
fi
"$HOME/.local/bin/cursoruiviewservice-watchdog" status --json
