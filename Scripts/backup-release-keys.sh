#!/bin/bash
# 备份轻枢发布版所需的两份核心密钥：
#   1. 「QingShu Local Signing」代码签名证书与私钥（导出为带密码保护的 .p12）
#   2. Sparkle EdDSA 更新签名私钥（由 generate_keys -x 导出）
#
# ⚠️ 重要提醒：
#   这两样密钥丢了任何一样，都无法再给现有用户推送应用内更新：
#   - 丢失「QingShu Local Signing」证书/私钥：新包无法保持相同的 Designated Requirement，
#     不仅 Sparkle 代码签名校验可能拒绝安装，现有用户的「辅助功能」授权也会全部失效；
#   - 丢失 Sparkle EdDSA 私钥：新发布的更新包无法通过现有用户端内置公钥（SUPublicEDKey）的验签。
#   请务必将导出的文件离线加密保管（如密码管理器或加密磁盘映像），切勿提交到 Git 仓库。
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -ne 1 || -z "${1:-}" ]]; then
  printf '用法：%s <备份目录>\n' "$0" >&2
  exit 1
fi

dest="$1"
keychain="${QINGSHU_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
signing_name="QingShu Local Signing"
p12_file="$dest/qingshu-local-signing.p12"
sparkle_key="$dest/sparkle-ed25519-private.key"

if ! security find-identity -v -p codesigning "$keychain" 2>/dev/null | grep -Fq "\"$signing_name\""; then
  printf '在钥匙串 %s 中未找到「%s」签名身份。\n' "$keychain" "$signing_name" >&2
  exit 1
fi

find_tool() {
  find .build/artifacts -type f -name generate_keys -perm +111 2>/dev/null | head -n 1 || true
}

tool="$(find_tool)"
if [[ -z "$tool" ]]; then
  swift package resolve >/dev/null
  tool="$(find_tool)"
fi
if [[ -z "$tool" ]]; then
  printf '%s\n' '未找到 Sparkle 的 generate_keys 工具，请先执行 swift package resolve。' >&2
  exit 1
fi

mkdir -p "$dest"
chmod 700 "$dest"

if [[ -e "$p12_file" || -e "$sparkle_key" ]]; then
  printf '备份目录中已存在目标文件（%s 或 %s），为防止覆盖旧备份已中止。\n' "$p12_file" "$sparkle_key" >&2
  exit 1
fi

printf '%s\n' '⚠️ 注意：「QingShu Local Signing」.p12 与 Sparkle EdDSA 私钥丢了任何一样，都将无法再给现有用户推送应用内更新。'
identity_count="$(security find-identity -v -p codesigning "$keychain" 2>/dev/null | grep -Ec '^[[:space:]]*[0-9]+\)' || true)"
if [[ "${identity_count:-0}" -gt 1 ]]; then
  printf '提示：当前钥匙串中存在 %s 个签名身份，security export 将导出这些身份，macOS 会弹出设置 .p12 保护密码的提示。\n' "$identity_count"
fi

printf '正在导出代码签名证书与私钥到：%s\n' "$p12_file"
security export -k "$keychain" -t identities -f pkcs12 -o "$p12_file"

printf '正在导出 Sparkle EdDSA 私钥到：%s\n' "$sparkle_key"
"$tool" -x "$sparkle_key"

chmod 600 "$p12_file" "$sparkle_key"

cat <<EOF

备份完成：
  1) 代码签名证书与私钥：$p12_file
  2) Sparkle EdDSA 私钥：$sparkle_key

请妥善离线加密保存，切勿提交到仓库。在新 Mac 上恢复方法：
  security import "$p12_file" -k "\$HOME/Library/Keychains/login.keychain-db" -f pkcs12 -T /usr/bin/codesign
  "$tool" -f "$sparkle_key"
EOF
