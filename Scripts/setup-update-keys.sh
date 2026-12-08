#!/bin/bash
# 在登录钥匙串中生成（或读取已有的）Sparkle EdDSA 更新签名密钥，仅输出公钥。
# 幂等：已有密钥时不会覆盖。私钥保存在登录钥匙串中，不输出、不写入仓库。
set -euo pipefail
cd "$(dirname "$0")/.."

find_tool() {
  find .build/artifacts -type f -name generate_keys -perm +111 2>/dev/null | head -n 1 || true
}

tool="$(find_tool)"
if [[ -z "$tool" ]]; then
  swift package resolve >/dev/null
  tool="$(find_tool)"
fi
if [[ -z "$tool" ]]; then
  printf '%s\n' '未找到 Sparkle 的 generate_keys 工具，请检查 Package.swift 依赖解析。' >&2
  exit 1
fi

if ! pub="$("$tool" -p 2>/dev/null)" || [[ -z "$pub" ]]; then
  "$tool" >/dev/null
  pub="$("$tool" -p)"
fi

pub="$(printf '%s' "$pub" | tr -d '[:space:]')"
if [[ -z "$pub" ]]; then
  printf '%s\n' '未能获取 Sparkle EdDSA 公钥，请检查登录钥匙串访问权限。' >&2
  exit 1
fi

printf '%s\n' "$pub"
