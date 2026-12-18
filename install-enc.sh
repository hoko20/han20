#!/bin/sh
# ============================================================================
# iSign 一键安装脚本（由 build.sh 生成，请勿直接编辑本文件）
#   品牌：iSign   命令：isign   安装目录：Documents/.isign
# 机制：多镜像回退 + 大小校验 + 快速解包
# 说明：a-Shell / Minis 精简环境通常没有 sha256sum / shasum，故不做
#       SHA256 校验，只校验大小；下载用 wget/curl/python3 兜底，
#       解包优先用系统 tar（快），无 tar 时回退 python3。
# ============================================================================

VERSION="1.0.0"
SIZE=671059
NAME="iSign"
BIN="isign"
DEST="$HOME/Documents/.isign"

# 下载源：按顺序尝试，前一个失败就换下一个
MIRRORS="
    "https://raw.githubusercontent.com/hoko20/han20/main"
    "https://gcore.jsdelivr.net/gh/hoko20/han20@main"
    "https://cdn.jsdelivr.net/gh/hoko20/han20@main"
"

say() { printf '%s\n' "$*"; }
die() { printf '错误: %s\n' "$*" >&2; exit 1; }

say "=================================================="
say " $NAME 安装器 v$VERSION"
say "=================================================="

mkdir -p "$DEST" || die "无法创建目录 $DEST"

# ---- 下载（多镜像回退 + 大小校验）---------------------------------------
PAYLOAD="$DEST/.payload-enc.tar.gz.tmp"
GOT=""

for base in $MIRRORS; do
    [ -z "$base" ] && continue
    url="$base/payload-enc.tar.gz"
    say ""
    say "下载: $url"
    rm -f "$PAYLOAD"

    # a-Shell / Minis：优先 wget，其次 curl，最后 python3 兜底
    if command -v wget >/dev/null 2>&1; then
        wget -q -O "$PAYLOAD" "$url" 2>/dev/null || true
    elif command -v curl >/dev/null 2>&1; then
        curl -fsSL --max-time 180 -o "$PAYLOAD" "$url" 2>/dev/null || true
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c "
import sys, urllib.request
req = urllib.request.Request(sys.argv[1], headers={'User-Agent': 'iSign/1.0'})
with urllib.request.urlopen(req, timeout=180) as r, open(sys.argv[2], 'wb') as f:
    f.write(r.read())
" "$url" "$PAYLOAD" 2>/dev/null || true
    else
        die "找不到 wget / curl / python3，无法下载。"
    fi

    [ -f "$PAYLOAD" ] || continue

    # 大小校验
    actual_size=$(wc -c < "$PAYLOAD" | tr -d ' ')
    if [ "$actual_size" != "$SIZE" ]; then
        say "  大小不符: $actual_size != $SIZE，换下一个镜像"
        continue
    fi

    say "  校验通过"
    GOT="yes"
    break
done

[ -n "$GOT" ] || die "所有镜像均下载失败或大小校验不通过，安装中止。"

# ---- 解包（拒绝绝对路径 / .. 逃逸；优先系统 tar，快）--------------------
say ""
say "解包中..."
rm -rf "$DEST/isign.py" "$DEST/lib"

# 快速安全检查：扫一遍成员名，出现绝对路径或 .. 直接拒绝
if command -v tar >/dev/null 2>&1; then
    tar -tzf "$PAYLOAD" 2>/dev/null | grep -E '(^/|(^|/)\.\.(/|$))' && die "检测到不安全路径，拒绝解包。"
    tar -xzf "$PAYLOAD" -C "$DEST" || die "解包失败。"
elif command -v python3 >/dev/null 2>&1; then
    python3 -c "
import sys, os, tarfile
payload, dest = sys.argv[1], os.path.realpath(sys.argv[2])
with tarfile.open(payload, 'r:gz') as tf:
    for m in tf.getmembers():
        p = os.path.realpath(os.path.join(dest, m.name))
        if m.issym() or m.islnk() or not (p == dest or p.startswith(dest + os.sep)):
            raise SystemExit('检测到不安全路径，拒绝解包。')
        tf.extract(m, dest)
" "$PAYLOAD" "$DEST" || die "解包失败。"
else
    die "找不到 tar / python3，无法解包。"
fi
say "解包完成"

rm -f "$PAYLOAD"

# ---- 创建命令软链 -------------------------------------------------------
mkdir -p "$HOME/Documents/bin"
TARGET="$DEST/isign.py"
LINK="$HOME/Documents/bin/$BIN"
rm -f "$LINK"
ln -s "$TARGET" "$LINK" 2>/dev/null || die "创建命令软链失败。"

# ---- 完成 ---------------------------------------------------------------
say ""
say "=================================================="
say " $NAME 安装完成"
say "=================================================="
say ""
say "运行 python3 $LINK 即可进入功能菜单。"
say "提示：安装 IPA 前需开启 WireGuard 隧道 / LocalDevVPN / Clash Mi 之一。"

# ---- 装完自动拉起网页控制台（进入登录页面）----------------------------
say ""
say "=================================================="
say " 立即打开网页控制台（进入登录页面）？"
say "=================================================="
printf '直接启动请回车，输入 n 跳过: '
read -r _ans 2>/dev/null || _ans=""
case "$_ans" in
    n|N|no)
        say "已跳过，稍后可运行：python3 $LINK web"
        ;;
    *)
        say "正在启动网页控制台…"
        say "（浏览器会自动打开登录页面；如没打开，按下方地址访问）"
        exec python3 "$TARGET" web
        ;;
esac
