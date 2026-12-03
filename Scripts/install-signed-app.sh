#!/bin/bash
# 安装或更新轻枢到固定位置 ~/Applications/轻枢.app。
# 签名身份不变时，macOS 的「辅助功能」授权在更新后继续有效，不用重新授权。
# 用法：
#   Scripts/install-signed-app.sh             先构建，再安装并重新打开
#   Scripts/install-signed-app.sh <轻枢.app|QingShu-*.zip>   安装已构建好的包
set -euo pipefail
cd "$(dirname "$0")/.."
fixed="$HOME/Applications/轻枢.app"
# 以 .noindex 结尾的文件夹不会被聚焦收录，搜索「轻枢」时只会出现已安装的那一份。
stage="$(mktemp -d "${TMPDIR:-/tmp}/qingshu-install.XXXXXX")/work.noindex"
mkdir -p "$stage"
if [[ $# -eq 0 ]]; then
  # 构建到系统临时目录，项目里不留第二份轻枢，免得在访达和系统设置里分不清。
  QINGSHU_OUTPUT_DIR="$stage/build" bash Scripts/build-app.sh
  src="$stage/build/轻枢.app"
else
  src="$1"
fi
staged="$stage/轻枢.app"
if [[ "$src" == *.zip ]]; then ditto -x -k "$src" "$stage"; else ditto --norsrc --noextattr "$src" "$staged"; fi
[[ -d "$staged" && "$(plutil -extract CFBundleIdentifier raw "$staged/Contents/Info.plist")" == io.github.luzhu9.qingshu ]] || { printf '不是轻枢应用。\n' >&2; exit 1; }
codesign --verify --strict "$staged"
signer() { codesign -dvvv "$1" 2>&1 | sed -n 's/^Authority=//p' | head -1; }
new_signer="$(signer "$staged")"
[[ -n "$new_signer" ]] || { printf '这是临时签名（测试版）的构建，每次更新都要重新授权，未安装。\n' >&2; exit 2; }

if [[ -d "$fixed" ]]; then
  if [[ "$(plutil -extract CFBundleIdentifier raw "$fixed/Contents/Info.plist" 2>/dev/null)" != io.github.luzhu9.qingshu ]]; then
    printf '%s\n' '注意：轻枢的应用标识已更新，安装后需要在「辅助功能」里重新授权一次；「登录时自动打开」也需要在设置里重新打开。' >&2
  fi
  old_signer="$(signer "$fixed" || true)"
  if [[ "$old_signer" != "$new_signer" ]]; then
    printf '注意：签名身份从「%s」变成了「%s」，安装后需要在「辅助功能」里重新授权一次。\n' "${old_signer:-临时签名}" "$new_signer" >&2
  fi
fi

# 退出正在运行的已安装版本，避免两份同时监听快捷键。
if pids="$(pgrep -f "$fixed/Contents/MacOS/QingShu")"; then
  kill -TERM $pids
  for _ in $(seq 50); do pgrep -f "$fixed/Contents/MacOS/QingShu" >/dev/null || break; sleep 0.1; done
fi

mkdir -p "$HOME/Applications"
# 原地覆盖（不删除旧包）；包内文件固定，覆盖后下面的验签会发现任何残留。
ditto --norsrc --noextattr "$staged" "$fixed"
codesign --verify --strict "$fixed"
# 用干净的环境打开：AI 工具（如 Orca）会给自己启动的进程打上环境变量标记，
# 对话结束时按标记结束进程。直接 open 会把标记带给轻枢，导致它跟着被关掉。
env -i HOME="$HOME" USER="$USER" LOGNAME="${LOGNAME:-$USER}" PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/open "$fixed"
printf '已安装并打开：%s（%s）\n' "$fixed" "$new_signer"
