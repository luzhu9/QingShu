#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output="${QINGSHU_OUTPUT_DIR:-$PWD/out}"
app="$output/轻枢.app"
icons="$PWD/.build/brand"
# Only the copy inside this output folder must not be running; the installed copy can keep running.
if pgrep -f "$app/Contents/MacOS/QingShu" >/dev/null; then
  printf '%s\n' '输出目录里的这份轻枢正在运行，请先在菜单栏退出它，再重新构建。' >&2; exit 1
fi
if ! command -v swift >/dev/null || ! xcrun --find swift >/dev/null 2>&1; then
  printf '%s\n' '没有找到 Swift 编译器。请先运行 xcode-select --install 安装「命令行开发工具」，装好后再运行本脚本。' >&2; exit 1
fi
# Production builds must never silently replace a certificate identity with a cdhash-only signature.
identity="${QINGSHU_SIGN_IDENTITY:-}"
if [[ "${QINGSHU_DEV_ADHOC:-0}" == 1 && -z "$identity" ]]; then
  identity="-"
  printf '%s\n' '本次显式使用临时签名；更新后可能需要重新授权。' >&2
else
  usable="$(security find-identity -v -p codesigning)"
  # 第一次在这台 Mac 上构建：没有任何签名身份时，自动生成本机自签名证书。
  if [[ -z "$identity" ]] && ! printf '%s\n' "$usable" | grep -Eq '"(Apple Development|Developer ID Application):|"QingShu Local Signing"'; then
    bash Scripts/setup-local-signing.sh
    usable="$(security find-identity -v -p codesigning)"
  fi
  if [[ -z "$identity" ]]; then
    candidates="$(printf '%s\n' "$usable" | grep -E '"(Apple Development|Developer ID Application):' | grep -Eo '[A-Fa-f0-9]{40}' || true)"
    # Fall back to this Mac's self-signed identity: stable across rebuilds, so Accessibility stays granted.
    if [[ -z "$candidates" ]]; then
      candidates="$(printf '%s\n' "$usable" | grep -F '"QingShu Local Signing"' | grep -Eo '[A-Fa-f0-9]{40}' || true)"
    fi
    if [[ "$candidates" =~ ^[A-Fa-f0-9]{40}$ ]]; then identity="$candidates"; fi
  fi
  if ! [[ "$identity" =~ ^[A-Fa-f0-9]{40}$ ]] || ! printf '%s\n' "$usable" | grep -Fq "$identity"; then
    printf '%s\n' '未选定可用的代码签名身份。请运行 bash Scripts/setup-local-signing.sh 生成本机证书，或配置 Apple Development / Developer ID Application 证书；有多个身份时用 QINGSHU_SIGN_IDENTITY 指定指纹。未生成应用。' >&2; exit 2
  fi
fi
swift build -c release --product QingShu
bin="$(swift build -c release --show-bin-path)/QingShu"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$icons"
swift Scripts/make-icons.swift "$icons"
iconutil -c icns "$icons/QingShu.iconset" -o "$app/Contents/Resources/QingShu.icns"
cp "$icons/MenuMark.png" "$app/Contents/Resources/MenuMark.png"
cp Packaging/Info.plist "$app/Contents/Info.plist"
cp "$bin" "$app/Contents/MacOS/QingShu"
# Finder/File Provider may mark this new bundle in synced Documents folders.
# Strip only that bundle-level metadata, not attributes on source files.
if xattr -p com.apple.FinderInfo "$app" >/dev/null 2>&1; then
  xattr -d com.apple.FinderInfo "$app"
fi
codesign --force --sign "$identity" "$app"
if [[ "$identity" != "-" ]]; then
  signature="$(codesign -dv --verbose=2 "$app" 2>&1)"
  if [[ "$signature" == *Signature=adhoc* ]]; then printf '%s\n' '验签失败：发布版不得使用临时签名。' >&2; exit 3; fi
fi
codesign --verify --strict "$app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
# File Provider may restore FinderInfo in Documents. Ship clean bundle contents.
ditto -c -k --keepParent --norsrc --noextattr "$app" "$output/QingShu-$version.zip"
printf '已构建：%s\n' "$app"
