#!/bin/bash
# Install a verified certificate-signed build in one location without replacing any existing app.
set -euo pipefail
src="${1:?请指定刚构建的轻枢.app 或 QingShu-*.zip}"
fixed="$HOME/Applications/轻枢.app"
stage="$(mktemp -d "${TMPDIR:-/tmp}/qingshu-install.XXXXXX")"
staged="$stage/轻枢.app"
if [[ "$src" == *.zip ]]; then
  ditto -x -k "$src" "$stage"
else
  ditto --norsrc --noextattr "$src" "$staged"
fi
[[ -d "$staged" && "$(plutil -extract CFBundleIdentifier raw "$staged/Contents/Info.plist")" == local.qingshu.menubar ]] || { printf '不是轻枢应用。\n' >&2; exit 1; }
codesign --verify --strict "$staged"
# Pin both Apple's signing chain and the signed identifier; a hash-only signature is not sufficient.
codesign --verify --strict -R='anchor apple generic and identifier "local.qingshu.menubar"' "$staged" || { printf '此构建没有可验证的 Apple 代码签名身份，未安装。\n' >&2; exit 2; }
if [[ -e "$fixed" || -L "$fixed" ]]; then printf '固定位置已有轻枢，未覆盖：%s\n' "$fixed" >&2; exit 3; fi
mkdir -p "$HOME/Applications"
ditto --norsrc --noextattr "$staged" "$fixed"
codesign --verify --strict -R='anchor apple generic and identifier "local.qingshu.menubar"' "$fixed"
printf '已安装，未启动：%s\n' "$fixed"
