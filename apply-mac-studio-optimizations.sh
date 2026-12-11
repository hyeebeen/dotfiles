#!/usr/bin/env bash
set -euo pipefail

apply=false
with_sudo_services=false
for arg in "$@"; do
  case "$arg" in
    --apply) apply=true ;;
    --with-sudo-services) with_sudo_services=true ;;
    -h|--help)
      echo "Usage: bash $0 [--apply] [--with-sudo-services]"
      echo "Preview by default. --with-sudo-services selects the optional macOS services."
      exit 0
      ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

repo_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=mac-studio-optimized/host-guard.sh
source "$repo_dir/mac-studio-optimized/host-guard.sh"
require_allowed_host

platform=$(uname -s)
case "$platform" in
  Darwin|Linux) ;;
  *) echo "Unsupported platform: $platform" >&2; exit 1 ;;
esac

python3 - "$apply" "$platform" "$repo_dir/mac-studio-optimized" <<'PY'
import os
import re
import shlex
import shutil
import stat
import sys
import tempfile
from datetime import datetime
from pathlib import Path

apply = sys.argv[1] == "true"
platform = sys.argv[2]
overlay = Path(sys.argv[3])
home = Path.home()
changes = []


def read(path):
    try:
        return path.read_bytes()
    except FileNotFoundError:
        if path.is_symlink():
            raise
        return b""


def append_block(existing, block):
    separator = b"\n" if existing.endswith(b"\n") else b"\n\n"
    return existing + separator + block if existing else block


def plan(path, original, updated, backup_name):
    if updated == original:
        print(f"已就绪：{path}")
        return
    detail = "（保留链接目标，将此处转换为本机副本）" if path.is_symlink() else ""
    print(f"计划更新：{path}{detail}")
    changes.append((path, original, updated, backup_name))


def include(path, name, body, *, prepend=False, backup_name=None):
    original = read(path)
    start = f"# >>> mac-studio-optimized {name} >>>".encode()
    end = f"# <<< mac-studio-optimized {name} <<<".encode()
    block = start + b"\n" + body.encode() + b"\n" + end + b"\n"
    pattern = rb"(?ms)^" + re.escape(start) + rb"\r?\n.*?^" + re.escape(end) + rb"(?:\r?\n|$)"
    matches = list(re.finditer(pattern, original))
    if len(matches) > 1 or (start in original and not matches):
        raise SystemExit(f"配置块异常，请先检查：{path}")
    if matches:
        match = matches[0]
        before, after = original[: match.start()], original[match.end() :]
        if prepend and before:
            updated = block + before + after
        else:
            updated = before + block + after
    else:
        updated = block + original if prepend else append_block(original, block)
    plan(path, original, updated, backup_name or path.name)


def shell_source(relative_path):
    snippet = shlex.quote(str((overlay / relative_path).resolve(strict=True)))
    return f"if [ -r {snippet} ]; then . {snippet}; fi"


git_include = str((overlay / "git/gitconfig-enhanced").resolve(strict=True))
git_include = git_include.replace("\\", "\\\\").replace('"', '\\"')
git_include = git_include.replace("\n", "\\n").replace("\t", "\\t")
include(home / ".gitconfig", "git", f'[include]\n\tpath = "{git_include}"', prepend=True)
include(home / ".zshenv", "zshenv", shell_source("zsh/zshenv-agent-path.zsh"))
include(home / ".zshrc", "zshrc", shell_source("zsh/zshrc-host-badge.zsh"))

ignore = home / ".ignore"
original_ignore = read(ignore)
existing_rules = {line.strip() for line in original_ignore.splitlines()}
wanted_rules = [
    line.strip()
    for line in (overlay / "ignore").read_bytes().splitlines()
    if line.strip() and not line.lstrip().startswith(b"#")
]
missing_rules = [line for line in wanted_rules if line not in existing_rules]
if missing_rules:
    addition = b"# mac-studio-optimized ignore rules\n" + b"\n".join(missing_rules) + b"\n"
    plan(ignore, original_ignore, append_block(original_ignore, addition), ".ignore")
else:
    print(f"已就绪：{ignore}")

if platform == "Linux":
    include(
        home / ".bashrc",
        "bashrc",
        shell_source("bash/bashrc-agent-path.sh"),
        prepend=True,
    )
else:
    ghostty = home / ".config/ghostty/config"
    if ghostty.exists() or Path("/Applications/Ghostty.app").exists():
        enhanced = (overlay / "ghostty/enhanced.conf").resolve(strict=True)
        original = read(ghostty)
        if os.fsencode(enhanced) in original:
            print(f"已就绪：{ghostty}")
        else:
            include(ghostty, "ghostty", f'config-file = ?"{enhanced}"', backup_name="ghostty-config")
    else:
        print("未检测到 Ghostty，跳过。")

if apply and changes:
    backup_root = home / ".config/dotfiles-opt-backups"
    backup_root.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S-")
    backup = Path(tempfile.mkdtemp(dir=backup_root, prefix=stamp))
    print(f"备份目录：{backup}")
    for path, original, updated, backup_name in changes:
        if read(path) != original:
            raise SystemExit(f"配置在预检后变动，请重试：{path}")
        path.parent.mkdir(parents=True, exist_ok=True)
        mode = None
        if path.exists():
            shutil.copy2(path, backup / backup_name)
            mode = stat.S_IMODE(path.stat().st_mode)
        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
            temporary = Path(stream.name)
            try:
                stream.write(updated)
                stream.close()
                if mode is not None:
                    temporary.chmod(mode)
                temporary.replace(path)
            finally:
                temporary.unlink(missing_ok=True)
        print(f"已更新：{path}")
PY

if [[ "$platform" == Darwin ]]; then
  health_cli="$repo_dir/services/macos-session-health/macos-session-health"
  if "$apply"; then
    "$health_cli" install --apply
    "$HOME/.local/bin/macos-session-health" status --format json
  else
    "$health_cli" install
  fi

  if "$with_sudo_services"; then
    if "$apply"; then
      bash "$repo_dir/upgrade-mac-studio-services.sh" --apply
    else
      bash "$repo_dir/upgrade-mac-studio-services.sh"
    fi
  fi
else
  echo "Linux 跳过 Ghostty 与 macOS 服务。"
fi

if "$apply"; then
  if command -v zsh >/dev/null; then
    if startup_output=$(zsh -c true 2>&1) && [[ -z "$startup_output" ]]; then
      echo "Zsh 非交互启动检查通过。"
    else
      echo "请检查 Zsh 非交互启动，检测到输出或错误。" >&2
    fi
  fi
  echo "配置应用完成。"
else
  echo "只读预览完成。使用 --apply 应用。"
fi
