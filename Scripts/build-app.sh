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
  if [[ "${QINGSHU_RELEASE:-0}" == 1 ]]; then
    printf '%s\n' '发布构建（QINGSHU_RELEASE=1）不得使用临时签名。' >&2; exit 2
  fi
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
swift_build_flags=(-c release)
if [[ -f Package.resolved ]]; then
  swift_build_flags+=(--only-use-versions-from-resolved-file)
fi
printf '%s\n' '正在编译 QingShu（release）…'
swift build "${swift_build_flags[@]}" --product QingShu
bin_dir="$(swift build "${swift_build_flags[@]}" --show-bin-path)"
bin="$bin_dir/QingShu"
sparkle_fw=""
if [[ -d "$bin_dir/Sparkle.framework" ]]; then
  sparkle_fw="$bin_dir/Sparkle.framework"
else
  sparkle_candidates=()
  while IFS= read -r candidate; do
    [[ -n "$candidate" ]] && sparkle_candidates+=("$candidate")
  done < <(find .build/artifacts -type d -path '*/Sparkle.xcframework/macos-*/Sparkle.framework' 2>/dev/null)
  if [[ "${#sparkle_candidates[@]}" -eq 1 ]]; then
    sparkle_fw="${sparkle_candidates[0]}"
  elif [[ "${#sparkle_candidates[@]}" -gt 1 ]]; then
    printf '%s\n' '在 .build/artifacts 中找到多个 Sparkle.framework 切片，无法唯一确定：' >&2
    printf '  %s\n' "${sparkle_candidates[@]}" >&2
    exit 1
  fi
fi
if [[ -z "$sparkle_fw" || ! -d "$sparkle_fw" ]]; then
  printf '%s\n' '未找到 Sparkle.framework，请确认 swift package resolve 已成功。' >&2; exit 1
fi

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks" "$icons"
swift Scripts/make-icons.swift "$icons"
iconutil -c icns "$icons/QingShu.iconset" -o "$app/Contents/Resources/QingShu.icns"
cp "$icons/MenuMark.png" "$app/Contents/Resources/MenuMark.png"
cp Packaging/Info.plist "$app/Contents/Info.plist"
if [[ -n "${QINGSHU_VERSION:-}" ]]; then
  plutil -replace CFBundleShortVersionString -string "$QINGSHU_VERSION" "$app/Contents/Info.plist"
fi
if [[ -n "${QINGSHU_BUILD_NUMBER:-}" ]]; then
  plutil -replace CFBundleVersion -string "$QINGSHU_BUILD_NUMBER" "$app/Contents/Info.plist"
fi
if [[ "${QINGSHU_RELEASE:-0}" == 1 ]]; then
  pub_key_file="Packaging/update-public-key.txt"
  if [[ ! -f "$pub_key_file" ]]; then
    printf '%s\n' '缺少 Packaging/update-public-key.txt，请先运行 bash Scripts/setup-update-keys.sh 生成公钥。' >&2; exit 1
  fi
  pub_key="$(tr -d '[:space:]' < "$pub_key_file")"
  if [[ -z "$pub_key" ]]; then
    printf '%s\n' 'Packaging/update-public-key.txt 为空，无法写入 SUPublicEDKey。' >&2; exit 1
  fi
  plutil -replace SUFeedURL -string "https://github.com/luzhu9/QingShu/releases/latest/download/appcast.xml" "$app/Contents/Info.plist"
  plutil -replace SUPublicEDKey -string "$pub_key" "$app/Contents/Info.plist"
  plutil -replace SUEnableAutomaticChecks -bool YES "$app/Contents/Info.plist"
  plutil -replace SUEnableSystemProfiling -bool NO "$app/Contents/Info.plist"
fi

cp "$bin" "$app/Contents/MacOS/QingShu"
ditto --norsrc --noextattr "$sparkle_fw" "$app/Contents/Frameworks/Sparkle.framework"

# 清理构建目录的绝对 rpath，确保独立运行时只加载包内 Frameworks/Sparkle.framework。
has_fw_rpath=0
while IFS= read -r rp; do
  [[ -z "$rp" ]] && continue
  if [[ "$rp" == "@executable_path/../Frameworks" ]]; then
    has_fw_rpath=1
  elif [[ "$rp" == /* && "$rp" != "/usr/lib/swift" ]]; then
    install_name_tool -delete_rpath "$rp" "$app/Contents/MacOS/QingShu"
  fi
done < <(otool -l "$app/Contents/MacOS/QingShu" | awk '
  $1 == "cmd" && $2 == "LC_RPATH" { in_rpath = 1; next }
  in_rpath && $1 == "path" {
    sub(/^[[:space:]]*path /, "")
    sub(/ \(offset [0-9]+\)$/, "")
    print
    in_rpath = 0
  }
')
if [[ "$has_fw_rpath" -eq 0 ]]; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$app/Contents/MacOS/QingShu"
fi

# Finder/File Provider may mark this new bundle in synced Documents folders.
# Strip only that bundle-level metadata, not attributes on source files.
if xattr -p com.apple.FinderInfo "$app" >/dev/null 2>&1; then
  xattr -d com.apple.FinderInfo "$app"
fi

# 由内向外签名 Sparkle 嵌套组件，最后签整个 App。
# 本应用为非沙盒、非公证的自签名（QingShu Local Signing）发布：
# - 不加 --preserve-metadata=entitlements：上游 XPCServices/Updater.app 本身无 entitlements，而上游 Autoupdate 携带的
#   com.apple.application-identifier 在自签名环境下无法匹配 Apple 描述文件，不应保留到自签名产物中；
# - 不加 -o runtime：Hardened Runtime 仅在 Apple Developer ID 公证分发时需要，自签名证书保持普通签名即可与主 App 一致
#   （Sparkle SUCodeSigningVerifier 校验旧/新版本主 App 的 Designated Requirement，Security.md 要求组件与主 App 签名身份一致）。
if [[ "$identity" != "-" ]]; then
  printf '%s\n' '正在签名应用包（如弹出钥匙串授权窗口请点击「允许」或「始终允许」）…'
fi
sparkle_ver="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
if [[ -d "$sparkle_ver/XPCServices" ]]; then
  for xpc in "$sparkle_ver/XPCServices"/*.xpc; do
    [[ -d "$xpc" ]] && codesign --force --sign "$identity" "$xpc"
  done
fi
[[ -f "$sparkle_ver/Autoupdate" ]] && codesign --force --sign "$identity" "$sparkle_ver/Autoupdate"
[[ -d "$sparkle_ver/Updater.app" ]] && codesign --force --sign "$identity" "$sparkle_ver/Updater.app"
codesign --force --sign "$identity" "$app/Contents/Frameworks/Sparkle.framework"
codesign --force --sign "$identity" "$app"
if [[ "$identity" != "-" ]]; then
  signature="$(codesign -dv --verbose=2 "$app" 2>&1)"
  if [[ "$signature" == *Signature=adhoc* ]]; then printf '%s\n' '验签失败：发布版不得使用临时签名。' >&2; exit 3; fi
fi
codesign --verify --deep --strict "$app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
# File Provider may restore FinderInfo in Documents. Ship clean bundle contents.
ditto -c -k --keepParent --norsrc --noextattr "$app" "$output/QingShu-$version.zip"
printf '已构建：%s\n' "$app"
