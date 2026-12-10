#!/usr/bin/env bash
# 将定制优化版 Rex 配置（rex-optimized/）安全接入当前 Mac Studio（默认仅预览，加 --apply 才执行）。
# 额外传入 --with-hooks 可一并接入 Antigravity (agy) 状态栏 Quota/会话恢复脚本与 Amp 会话恢复插件。
# 绝不触碰、退出或卸载 herdr，绝不重启 Rex Server 或关闭任何正在运行的终端任务。
set -euo pipefail

APPLY=0
WITH_HOOKS=0
for arg in "$@"; do
  case "${arg}" in
    --apply) APPLY=1 ;;
    --with-hooks) WITH_HOOKS=1 ;;
    *)
      echo "用法: bash $0 [--apply] [--with-hooks]" >&2
      exit 1
      ;;
  esac
done

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=mac-studio-optimized/host-guard.sh
source "${REPO_DIR}/mac-studio-optimized/host-guard.sh"
require_allowed_host

OPT_DIR="${REPO_DIR}/rex-optimized"
SRC_REX="${OPT_DIR}/rex"
SRC_RXS="${OPT_DIR}/bin/rxs"
SRC_AGY_SL="${REPO_DIR}/reference/.gemini/antigravity-cli/statusline.py"
SRC_AGY_TL="${REPO_DIR}/reference/.gemini/antigravity-cli/title.py"
SRC_AMP_PL="${REPO_DIR}/reference/.config/amp/plugins/rex-resume.ts"

DST_REX="${HOME}/.config/rex"
DST_BIN="${HOME}/.local/bin"
DST_RXS="${DST_BIN}/rxs"
DST_AGY_DIR="${HOME}/.gemini/antigravity-cli"
DST_AMP_DIR="${HOME}/.config/amp/plugins"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_ROOT="${HOME}/.config/rex-backups/${STAMP}"

echo "=== Mac Studio 定制优化版 Rex 配置部署 ==="
echo "优化版目录: ${SRC_REX}"
echo "目标配置位: ${DST_REX}"
echo "安全保证  : 不停止/不卸载 herdr，不中断任何现有 Rex 窗格或后台任务。"
echo ""

if [[ "${APPLY}" -eq 0 ]]; then
  echo "[只读预览] 将执行以下操作（当前未改动任何文件）："
  [[ -e "${DST_REX}" || -L "${DST_REX}" ]] && echo "  - 备份原 ${DST_REX} -> ${BACKUP_ROOT}/rex"
  echo "  - 软链 ${DST_REX} -> ${SRC_REX}"
  echo "  - 软链 ${DST_RXS} -> ${SRC_RXS}"
  if [[ "${WITH_HOOKS}" -eq 1 ]]; then
    echo "  - 软链 ${DST_AGY_DIR}/{statusline.py,title.py}（agy Quota 状态栏 + 会话恢复上报）"
    echo "  - 软链 ${DST_AMP_DIR}/rex-resume.ts（Amp 会话恢复上报）"
  fi
  echo ""
  echo "确认后执行以下命令正式生效："
  echo "  bash \"${REPO_DIR}/setup-mac-studio-rex.sh\" --apply --with-hooks"
  exit 0
fi

mkdir -p "${HOME}/.config" "${DST_BIN}"
chmod +x "${SRC_RXS}" "${SRC_REX}/osc7501-wrap.py" "${SRC_REX}/osc7577-report.py"

backup_if_needed() {
  local target="$1"
  local desired="$2"
  local name="$3"
  if [[ -L "${target}" && "$(readlink "${target}")" == "${desired}" ]]; then
    echo "[已是最新] ${target}"
    return 1
  fi
  if [[ -e "${target}" || -L "${target}" ]]; then
    mkdir -p "${BACKUP_ROOT}"
    mv "${target}" "${BACKUP_ROOT}/${name}"
    echo "[已备份] ${target} -> ${BACKUP_ROOT}/${name}"
  fi
  return 0
}

if backup_if_needed "${DST_REX}" "${SRC_REX}" "rex"; then
  ln -s "${SRC_REX}" "${DST_REX}"
  echo "[已生效] ${DST_REX} -> ${SRC_REX}"
fi

if backup_if_needed "${DST_RXS}" "${SRC_RXS}" "rxs"; then
  ln -s "${SRC_RXS}" "${DST_RXS}"
  echo "[已生效] ${DST_RXS} -> ${SRC_RXS}"
fi

if [[ "${WITH_HOOKS}" -eq 1 ]]; then
  mkdir -p "${DST_AGY_DIR}" "${DST_AMP_DIR}"
  chmod +x "${SRC_AGY_SL}" "${SRC_AGY_TL}"
  if backup_if_needed "${DST_AGY_DIR}/statusline.py" "${SRC_AGY_SL}" "agy-statusline.py"; then
    ln -s "${SRC_AGY_SL}" "${DST_AGY_DIR}/statusline.py"
    echo "[已生效] ${DST_AGY_DIR}/statusline.py"
  fi
  if backup_if_needed "${DST_AGY_DIR}/title.py" "${SRC_AGY_TL}" "agy-title.py"; then
    ln -s "${SRC_AGY_TL}" "${DST_AGY_DIR}/title.py"
    echo "[已生效] ${DST_AGY_DIR}/title.py"
  fi
  if backup_if_needed "${DST_AMP_DIR}/rex-resume.ts" "${SRC_AMP_PL}" "amp-rex-resume.ts"; then
    ln -s "${SRC_AMP_PL}" "${DST_AMP_DIR}/rex-resume.ts"
    echo "[已生效] ${DST_AMP_DIR}/rex-resume.ts"
  fi
fi

if [[ ! -f "${DST_REX}/projects.txt" ]]; then
  cat > "${DST_REX}/projects.txt" <<'EOF'
# 每行填写一个你的代码根目录（支持 ~ 路径与外接硬盘 /Volumes/... 路径）
# Option + Cmd + P 会自动扫描这些目录下的所有 Git 仓库与 Worktree
~/Desktop/codeforfun
EOF
  echo "[已初始化] ${DST_REX}/projects.txt（可随时往里面追加你的主力业务项目目录）"
fi

echo ""
echo "=== 部署完成！现有 Herdr 任务未受任何影响 ==="
echo "1. 切回 Rex 按 Cmd + Shift + P 输入 Reload 重载配置；"
echo "2. 按 Cmd + Shift + P 运行 'Watch: Start Auto-Label & Mac Alerts' 开启自动窗格命名与阻塞系统通知；"
echo "3. 按 Option + Cmd + P 即可直接打开单/双 Agent 工作台。"
