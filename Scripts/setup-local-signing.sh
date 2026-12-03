#!/bin/bash
# 在这台 Mac 上生成轻枢专用的自签名证书「QingShu Local Signing」（有效 10 年）。
# 用途：每次重新编译后签名身份不变，「辅助功能」授权就不会失效。
# 证书只在本机钥匙串里，只对本机有效；私钥不会写到磁盘上的普通文件里。
# 已经有这张证书时什么都不做。安装脚本找不到签名身份时会自动调用本脚本。
set -euo pipefail
name="QingShu Local Signing"
keychain="${QINGSHU_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
openssl=/usr/bin/openssl

trust() {
  [[ -n "${QINGSHU_SKIP_TRUST:-}" ]] && return 0
  printf '%s\n' '接下来 macOS 会请你输入登录密码，用来信任这张证书做代码签名（只影响本机）。'
  security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" <(printf '%s\n' "$1")
}
if security find-identity -v -p codesigning "$keychain" 2>/dev/null | grep -Fq "\"$name\""; then
  printf '已有签名证书「%s」，无需重新生成。\n' "$name"; exit 0
fi
if security find-identity -p codesigning "$keychain" 2>/dev/null | grep -Fq "\"$name\""; then
  # 证书在，但还没被信任（比如上次取消了密码框）：只补信任这一步。
  trust "$(security find-certificate -c "$name" -p "$keychain")"
  printf '已信任签名证书「%s」。\n' "$name"; exit 0
fi

printf '正在生成本机签名证书「%s」……\n' "$name"
config="[req]
distinguished_name=dn
prompt=no
x509_extensions=ext
[dn]
CN=$name
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning"

key="$("$openssl" genrsa 2048 2>/dev/null)"
cert="$("$openssl" req -x509 -new -days 3650 -key <(printf '%s\n' "$key") -config <(printf '%s\n' "$config"))"
pass="$("$openssl" rand -hex 16)"

# 私钥和证书只经过管道，打包成 PKCS#12 后直接导入钥匙串，只允许 codesign 使用。
security import <("$openssl" pkcs12 -export -name "$name" -passout "pass:$pass" \
    -inkey <(printf '%s\n' "$key") -in <(printf '%s\n' "$cert")) \
  -f pkcs12 -k "$keychain" -P "$pass" -T /usr/bin/codesign >/dev/null
unset key pass

trust "$cert"

if security find-identity -p codesigning "$keychain" | grep -Fq "\"$name\""; then
  printf '已生成签名证书「%s」。可以在「钥匙串访问」里看到它。\n' "$name"
else
  printf '%s\n' '证书导入后没有找到对应的签名身份，请打开「钥匙串访问」检查。' >&2; exit 1
fi
