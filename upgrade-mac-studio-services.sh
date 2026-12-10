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

if ! "$apply"; then
  "$maxfiles" install
  "$net_tuning" install
  "$watchdog" install --auto-recycle
  exit 0
fi

sudo -v
"$maxfiles" install --apply
"$net_tuning" install --apply
"$watchdog" install --auto-recycle --apply

/usr/local/bin/macos-maxfiles status --json
/usr/local/bin/macos-net-tuning status --json
"$HOME/.local/bin/cursoruiviewservice-watchdog" status --json
