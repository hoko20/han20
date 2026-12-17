#!/bin/sh
# ============================================================================
# iSign 一键安装脚本（由 build.sh 生成，请勿直接编辑本文件）
#   品牌：iSign   命令：isign   安装目录：Documents/.isign
# 机制：多镜像回退 + SHA256 校验 + 大小校验 + 安全解包（拒绝路径穿越）
# ============================================================================

VERSION="1.0.0"
SHA256="32043d07e825a8b3a4ace033f3e71ac3d431737452ee774703a417751ea84375"
SIZE=670282
NAME="iSign"
BIN="isign"
DEST="$HOME/Documents/.isign"

# 下载源：按顺序尝试，前一个失败就换下一个
MIRRORS="
    "https://gcore.jsdelivr.net/gh/hoko20/han20@main"
    "https://cdn.jsdelivr.net/gh/hoko20/han20@main"
    "https://raw.githubusercontent.com/hoko20/han20/main"
"

say() { printf '%s\n' "$*"; }
die() { printf '错误: %s\n' "$*" >&2; exit 1; }

say "=================================================="
say " $NAME 安装器 v$VERSION"
say "=================================================="

# ---- 工作目录 -----------------------------------------------------------
WORK="$DEST/.install"
mkdir -p "$DEST" "$WORK" || die "无法创建目录 $DEST"
cd "$WORK" || die "无法进入 $WORK"

# ---- 下载（多镜像回退 + 校验）------------------------------------------
PAYLOAD="$WORK/payload-enc.tar.gz"
GOT=""

for base in $MIRRORS; do
    [ -z "$base" ] && continue
    url="$base/payload-enc.tar.gz"
    say ""
    say "下载: $url"
    rm -f "$PAYLOAD"

    # a-Shell / Minis 里优先用 wget，其次 curl
    if command -v wget >/dev/null 2>&1; then
        wget -q -O "$PAYLOAD" "$url" 2>/dev/null || true
    elif command -v curl >/dev/null 2>&1; then
        curl -fsSL --max-time 180 -o "$PAYLOAD" "$url" 2>/dev/null || true
    else
        die "找不到 wget 或 curl，无法下载。"
    fi

    [ -f "$PAYLOAD" ] || continue

    # 大小校验
    actual_size=$(wc -c < "$PAYLOAD" | tr -d ' ')
    if [ "$actual_size" != "$SIZE" ]; then
        say "  大小不符: $actual_size != $SIZE，换下一个镜像"
        continue
    fi

    # SHA256 校验（sha256sum -> shasum -> python3 三级回退）
    if command -v sha256sum >/dev/null 2>&1; then
        actual_sha=$(sha256sum "$PAYLOAD" | awk '{print $1}')
    elif command -v shasum >/dev/null 2>&1; then
        actual_sha=$(shasum -a 256 "$PAYLOAD" | awk '{print $1}')
    elif command -v python3 >/dev/null 2>&1; then
        actual_sha=$(python3 -c "import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())" "$PAYLOAD")
    else
        die "找不到 sha256sum / shasum / python3，无法校验。"
    fi
    if [ "$actual_sha" != "$SHA256" ]; then
        say "  校验不符: $actual_sha，换下一个镜像"
        continue
    fi

    say "  校验通过 ✓"
    GOT="yes"
    break
done

[ -n "$GOT" ] || die "所有镜像均下载失败或校验不通过，安装中止。"

# ---- 安全解包（拒绝绝对路径 / .. / 符号链接逃逸）----------------------
say ""
say "解包中..."
rm -rf "$DEST/isign.py" "$DEST/lib"
python3 - "$PAYLOAD" "$DEST" <<'PY'
import sys, os, tarfile
payload, dest = sys.argv[1], sys.argv[2]
dest = os.path.realpath(dest)

def safe(path):
    p = os.path.realpath(os.path.join(dest, path))
    return p == dest or p.startswith(dest + os.sep)

with tarfile.open(payload, "r:gz") as tf:
    for m in tf.getmembers():
        if m.issym() or m.islnk():
            raise SystemExit("拒绝符号链接: " + m.name)
        if not safe(m.name):
            raise SystemExit("拒绝不安全路径: " + m.name)
        tf.extract(m, dest)
print("解包完成")
PY
[ $? -eq 0 ] || die "解包失败。"

# ---- 创建命令软链 -------------------------------------------------------
mkdir -p "$HOME/Documents/bin"
TARGET="$DEST/isign.py"
LINK="$HOME/Documents/bin/$BIN"
rm -f "$LINK"
ln -s "$TARGET" "$LINK" 2>/dev/null || die "创建命令软链失败。"
chmod +x "$TARGET" 2>/dev/null || true

# ---- 完成 ---------------------------------------------------------------
say ""
say "=================================================="
say " $NAME 安装完成 ✓"
say "=================================================="
say ""
say "打开 a-Shell / Minis，运行："
say "    python3 $LINK doctor      # 自检"
say "    python3 $LINK login       # 登录 Apple ID"
say "    python3 $LINK pair        # 配对"
say "    python3 $LINK install App.ipa   # 签名并安装"
say ""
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
