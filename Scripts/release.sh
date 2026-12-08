#!/bin/bash
# 发布轻枢正式版：先本地预检、构建发布包、EdDSA 签名并生成/校验 appcast.xml，
# 全部成功后经用户确认，再更新 Packaging/Info.plist、提交推送到 main 并创建 GitHub Release。
# 用法：
#   Scripts/release.sh <版本号> --notes-file <发布说明文件>
#   Scripts/release.sh <版本号> --dry-run [--notes-file <发布说明文件>]
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  cat >&2 <<EOF
用法：
  $0 <版本号> --notes-file <发布说明文件>
  $0 <版本号> --dry-run [--notes-file <发布说明文件>]

示例：
  $0 0.3.4 --dry-run
  $0 0.3.4 --dry-run --notes-file release-notes.md
  $0 0.3.4 --notes-file release-notes.md
EOF
  exit 1
}

version=""
notes_file=""
dry_run=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      dry_run=1
      shift
      ;;
    --notes-file)
      [[ $# -ge 2 ]] || usage
      notes_file="$2"
      shift 2
      ;;
    -h|--help)
      usage
      ;;
    -*)
      printf '未知参数：%s\n' "$1" >&2
      usage
      ;;
    *)
      if [[ -z "$version" ]]; then
        version="$1"
        shift
      else
        printf '多余的参数：%s\n' "$1" >&2
        usage
      fi
      ;;
  esac
done

[[ -n "$version" ]] || usage
if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf '版本号格式必须为 X.Y.Z（例如 0.3.4），当前为：%s\n' "$version" >&2
  exit 1
fi

plist="Packaging/Info.plist"
pub_key_file="Packaging/update-public-key.txt"
repo_url="https://github.com/luzhu9/QingShu"

if [[ ! -f "$plist" ]]; then
  printf '缺少 %s。\n' "$plist" >&2
  exit 1
fi
if [[ ! -f "$pub_key_file" ]] || [[ -z "$(tr -d '[:space:]' < "$pub_key_file")" ]]; then
  printf '缺少或为空：%s，请先运行 bash Scripts/setup-update-keys.sh。\n' "$pub_key_file" >&2
  exit 1
fi
if [[ -n "$notes_file" && ! -f "$notes_file" ]]; then
  printf '指定的 --notes-file 不存在：%s\n' "$notes_file" >&2
  exit 1
fi

current_version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
current_build="$(plutil -extract CFBundleVersion raw "$plist")"
if ! [[ "$current_build" =~ ^[0-9]+$ ]]; then
  printf 'CFBundleVersion 不是整数：%s\n' "$current_build" >&2
  exit 1
fi

version_gt() {
  local IFS=.
  local -a a=($1) b=($2)
  local i
  for i in 0 1 2; do
    if (( 10#${a[i]} > 10#${b[i]} )); then return 0; fi
    if (( 10#${a[i]} < 10#${b[i]} )); then return 1; fi
  done
  return 1
}

if ! version_gt "$version" "$current_version"; then
  printf '新版本号（%s）必须严格大于当前版本号（%s）。\n' "$version" "$current_version" >&2
  exit 1
fi
next_build="$((current_build + 1))"

if [[ "$dry_run" -eq 0 ]]; then
  branch="$(git rev-parse --abbrev-ref HEAD)"
  if [[ "$branch" != "main" ]]; then
    printf '正式发布必须在 main 分支执行，当前在：%s\n' "$branch" >&2
    exit 1
  fi
  if [[ -n "$(git status --porcelain)" ]]; then
    printf '%s\n' '工作区存在未提交改动，请先清理后再发布。' >&2
    exit 1
  fi
  git fetch origin main --quiet
  if [[ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]]; then
    printf '%s\n' '本地 main 与 origin/main 不一致，请先同步后再发布。' >&2
    exit 1
  fi
  if git rev-parse -q --verify "refs/tags/v$version" >/dev/null || [[ -n "$(git ls-remote --tags origin "refs/tags/v$version")" ]]; then
    printf '标签 v%s 已存在，请勿重复发布。\n' "$version" >&2
    exit 1
  fi
  if ! command -v gh >/dev/null || ! gh auth status >/dev/null 2>&1; then
    printf '%s\n' 'gh 未安装或未登录，请先运行 gh auth login。' >&2
    exit 1
  fi
  if [[ -z "$notes_file" ]]; then
    printf '%s\n' '正式发布必须提供 --notes-file <发布说明文件>。' >&2
    exit 1
  fi
fi

find_sign_update() {
  local -a matches=()
  local item
  while IFS= read -r item; do
    [[ -n "$item" ]] && matches+=("$item")
  done < <(find .build/artifacts -type f -path '*/bin/sign_update' ! -path '*/old_dsa_scripts/*' -perm +111 2>/dev/null)
  if [[ "${#matches[@]}" -eq 1 ]]; then
    printf '%s\n' "${matches[0]}"
  elif [[ "${#matches[@]}" -gt 1 ]]; then
    printf '%s\n' '找到多个 Sparkle sign_update 工具，无法唯一确定：' >&2
    printf '  %s\n' "${matches[@]}" >&2
    return 2
  fi
}

sign_tool="$(find_sign_update)" || exit $?
if [[ -z "$sign_tool" ]]; then
  printf '%s\n' '未在本地缓存找到 Sparkle 的 sign_update，正在解析依赖…'
  swift package resolve
  sign_tool="$(find_sign_update)" || exit $?
fi
if [[ -z "$sign_tool" ]]; then
  printf '%s\n' '未找到 Sparkle 的 sign_update 工具，请检查 Package.swift 依赖。' >&2
  exit 1
fi

if [[ "$dry_run" -eq 1 ]]; then
  output="${QINGSHU_OUTPUT_DIR:-$PWD/out/dry-run-$version}"
else
  output="${QINGSHU_OUTPUT_DIR:-$PWD/out/release-$version}"
fi

now_sec() {
  python3 -c 'import time; print(f"{time.time():.3f}")'
}

elapsed_sec() {
  python3 - "$1" "$2" <<'PY'
import sys
print(f"{max(0.0, float(sys.argv[2]) - float(sys.argv[1])):.2f}")
PY
}

t_start="$(now_sec)"

printf '[1/3] 构建发布包（v%s, build %s）…\n' "$version" "$next_build"
t_build_0="$(now_sec)"
QINGSHU_RELEASE=1 \
QINGSHU_OUTPUT_DIR="$output" \
QINGSHU_VERSION="$version" \
QINGSHU_BUILD_NUMBER="$next_build" \
bash Scripts/build-app.sh
t_build_1="$(now_sec)"
dur_build="$(elapsed_sec "$t_build_0" "$t_build_1")"

zip="$output/QingShu-$version.zip"
if [[ ! -f "$zip" ]]; then
  printf '未找到构建产物：%s\n' "$zip" >&2
  exit 1
fi

printf '[2/3] 正在用 Sparkle sign_update 对 zip 签名…\n'
printf '%s\n' '提示：sign_update 需要读取钥匙串中的 Sparkle 私钥，请在弹出的钥匙串窗口点「允许」或「始终允许」。'
t_sign_0="$(now_sec)"
ed_sig="$("$sign_tool" -p "$zip" | tr -d '[:space:]')"
if [[ -z "$ed_sig" ]]; then
  printf '%s\n' 'sign_update 未返回有效 EdDSA 签名。' >&2
  exit 1
fi
"$sign_tool" --verify "$zip" "$ed_sig" >/dev/null
t_sign_1="$(now_sec)"
dur_sign="$(elapsed_sec "$t_sign_0" "$t_sign_1")"

printf '[3/3] 生成并校验 appcast.xml…\n'
t_cast_0="$(now_sec)"
length="$(stat -f%z "$zip")"
pub_date="$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")"
release_url="$repo_url/releases/tag/v$version"
download_url="$repo_url/releases/download/v$version/QingShu-$version.zip"
appcast="$output/appcast.xml"

if [[ -n "$notes_file" ]]; then
  notes_md="$(cat "$notes_file")"
else
  notes_md="$(cat <<EOF
## 轻枢 v$version

- 本地构建演练占位更新说明（正式发布请传入 \`--notes-file\`）。
EOF
)"
fi

QINGSHU_NOTES_MD="$notes_md" python3 - \
  "$appcast" "$version" "$next_build" "$pub_date" "$repo_url" "$release_url" "$download_url" "$length" "$ed_sig" <<'PY'
import html
import os
import re
import sys

(
    appcast_path,
    version,
    build_number,
    pub_date,
    repo_url,
    release_url,
    download_url,
    length,
    ed_sig,
) = sys.argv[1:10]
md_text = os.environ.get("QINGSHU_NOTES_MD", "")


def format_non_code(text: str) -> str:
    escaped = html.escape(text, quote=True)
    return re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", escaped)


def format_plain_inline(text: str) -> str:
    parts = []
    pos = 0
    for m in re.finditer(r"`([^`]+)`", text):
        if m.start() > pos:
            parts.append(format_non_code(text[pos:m.start()]))
        parts.append(f"<code>{html.escape(m.group(1), quote=True)}</code>")
        pos = m.end()
    if pos < len(text):
        parts.append(format_non_code(text[pos:]))
    return "".join(parts)


def format_inline(text: str) -> str:
    parts = []
    pos = 0
    token_re = re.compile(r"`([^`]+)`|\[([^\]]+)\]\(([^)\s]+)\)")
    for m in token_re.finditer(text):
        if m.start() > pos:
            parts.append(format_non_code(text[pos:m.start()]))
        if m.group(1) is not None:
            parts.append(f"<code>{html.escape(m.group(1), quote=True)}</code>")
        else:
            label, url = m.group(2), m.group(3)
            if url.lower().startswith(("http://", "https://")):
                href = html.escape(url, quote=True)
                parts.append(f'<a href="{href}">{format_plain_inline(label)}</a>')
            else:
                parts.append(format_non_code(m.group(0)))
        pos = m.end()
    if pos < len(text):
        parts.append(format_non_code(text[pos:]))
    return "".join(parts)


blocks = []
para_lines = []
in_list = False


def flush_para():
    global para_lines
    if para_lines:
        blocks.append("<p>" + "<br>\n".join(format_inline(line) for line in para_lines) + "</p>")
        para_lines = []


def close_list():
    global in_list
    if in_list:
        blocks.append("</ul>")
        in_list = False


for raw_line in md_text.splitlines():
    line = raw_line.rstrip()
    stripped = line.strip()
    if not stripped:
        flush_para()
        close_list()
        continue
    heading = re.match(r"^(#{1,3})\s+(.*)$", stripped)
    if heading:
        flush_para()
        close_list()
        level = len(heading.group(1))
        blocks.append(f"<h{level}>{format_inline(heading.group(2).strip())}</h{level}>")
        continue
    bullet = re.match(r"^[-*]\s+(.*)$", stripped)
    if bullet:
        flush_para()
        if not in_list:
            blocks.append("<ul>")
            in_list = True
        blocks.append(f"<li>{format_inline(bullet.group(1))}</li>")
        continue
    close_list()
    para_lines.append(stripped)

flush_para()
close_list()

body_html = "\n".join(blocks) if blocks else f"<p>轻枢 v{html.escape(version)}</p>"
styled_html = f"""<meta charset="utf-8">
<style>
:root {{
  color-scheme: light dark;
}}
body {{
  margin: 0;
  padding: 12px 14px;
  font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", "Helvetica Neue", sans-serif;
  font-size: 13px;
  line-height: 1.6;
  color: #1d1d1f;
  background: transparent;
}}
h1, h2, h3 {{
  margin: 0 0 8px 0;
  font-weight: 600;
  line-height: 1.35;
}}
h1 {{ font-size: 16px; }}
h2 {{ font-size: 14px; margin-top: 12px; }}
h3 {{ font-size: 13px; margin-top: 10px; }}
p {{ margin: 0 0 8px 0; }}
ul {{ margin: 0 0 8px 0; padding-left: 18px; }}
li {{ margin: 3px 0; }}
code {{
  font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
  font-size: 12px;
  padding: 1px 5px;
  border-radius: 4px;
  background: rgba(127, 127, 127, 0.16);
}}
a {{
  color: #0969da;
  text-decoration: none;
}}
a:hover {{
  text-decoration: underline;
}}
@media (prefers-color-scheme: dark) {{
  body {{ color: #f5f5f7; }}
  code {{ background: rgba(255, 255, 255, 0.14); }}
  a {{ color: #58a6ff; }}
}}
</style>
{body_html}"""

safe_cdata_html = styled_html.replace("]]>", "]]]]><![CDATA[>")

appcast_xml = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
    <channel>
        <title>轻枢 QingShu 更新清单</title>
        <link>{html.escape(repo_url + "/releases", quote=True)}</link>
        <description>轻枢 QingShu 正式版更新清单</description>
        <language>zh-cn</language>
        <item>
            <title>轻枢 {html.escape(version)}</title>
            <pubDate>{html.escape(pub_date)}</pubDate>
            <link>{html.escape(release_url, quote=True)}</link>
            <description><![CDATA[{safe_cdata_html}]]></description>
            <sparkle:version>{html.escape(build_number)}</sparkle:version>
            <sparkle:shortVersionString>{html.escape(version)}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
            <sparkle:fullReleaseNotesLink>{html.escape(release_url, quote=True)}</sparkle:fullReleaseNotesLink>
            <enclosure url="{html.escape(download_url, quote=True)}" length="{html.escape(length, quote=True)}" type="application/octet-stream" sparkle:edSignature="{html.escape(ed_sig, quote=True)}" />
        </item>
    </channel>
</rss>
"""

with open(appcast_path, "w", encoding="utf-8") as f:
    f.write(appcast_xml)
PY

xmllint --noout "$appcast"
t_cast_1="$(now_sec)"
dur_cast="$(elapsed_sec "$t_cast_0" "$t_cast_1")"
dur_total="$(elapsed_sec "$t_start" "$t_cast_1")"

sig_prefix="${ed_sig:0:16}…"
printf '耗时统计：构建 %ss · 签名验签 %ss · 生成appcast %ss · 总计 %ss\n' \
  "$dur_build" "$dur_sign" "$dur_cast" "$dur_total"

if [[ "$dry_run" -eq 1 ]]; then
  printf 'Dry-run 完成（未修改仓库，未创建 Release）：\n'
  printf '  Zip：%s（%s 字节）\n' "$zip" "$length"
  printf '  签名：%s\n' "$sig_prefix"
  printf '  Appcast：%s\n' "$appcast"
  exit 0
fi

printf '\n以上产物已构建并验签通过：\n'
printf '  版本：v%s (build %s -> %s)\n' "$version" "$current_build" "$next_build"
printf '  Zip：%s（%s 字节）\n' "$zip" "$length"
printf '  签名：%s\n' "$sig_prefix"
printf '  Appcast：%s\n' "$appcast"
printf '  发布说明：%s\n' "$notes_file"
read -r -p "确认更新 Packaging/Info.plist、提交推送到 origin/main 并创建 GitHub Release v${version}？[y/N] " confirm
if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
  printf '%s\n' '已取消发布（未改动 Git 仓库，也未创建 Release）。'
  exit 1
fi

plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string "$next_build" "$plist"
git add "$plist"
git commit -m "发布 v$version (build $next_build)"
git push origin main

gh release create "v$version" "$zip" "$appcast" \
  --title "轻枢 v$version" \
  --notes-file "$notes_file"

printf '发布完成：%s\n' "$release_url"
