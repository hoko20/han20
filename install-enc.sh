#!/bin/sh
# ============================================================================
# iSign 一键安装脚本（加密版，由 build.sh 生成，请勿直接编辑本文件）
#   品牌：iSign   命令：isign   安装目录：Documents/.isign
# 机制：多镜像回退 + 大小校验（可选 SHA256）+ 快速解包
# 说明：a-Shell / Minis 精简环境通常没有 sha256sum / shasum，故 SHA256 只在
#       系统自带相应工具时校验，否则退回只校验大小；下载用 wget/curl/python3
#       兜底，解包优先用系统 tar（快），无 tar 时回退 python3。
# ============================================================================

VERSION="1.0.20"
SIZE=677909
# payload-enc.tar.gz 的 SHA256，由 build.sh 填入；留空则只做大小校验。
SHA256="6eb9a05b1f0949497e17eb64eabe3a020f89383394b9da75ac1b21f6fbc9a368"
NAME="iSign"
BIN="isign"
DEST="$HOME/Documents/.isign"

# 下载源：按顺序尝试，前一个失败就换下一个（每行一个地址，勿加引号）
MIRRORS='
https://raw.githubusercontent.com/hoko20/han20/main
https://gh-proxy.com/https://raw.githubusercontent.com/hoko20/han20/main
https://ghproxy.net/https://raw.githubusercontent.com/hoko20/han20/main
https://cdn.jsdelivr.net/gh/hoko20/han20@main
https://gcore.jsdelivr.net/gh/hoko20/han20@main
'

say() { printf '%s\n' "$*"; }
die() { printf '错误: %s\n' "$*" >&2; exit 1; }

# 下载一个地址到文件；成功返回 0。
fetch() {
    _url=$1
    _out=$2
    if command -v wget >/dev/null 2>&1; then
        # -T 60 -t 1：镜像被墙时最多等 60 秒就放弃，不要卡死在这里
        wget -q -O "$_out" -T 60 -t 1 "$_url" 2>/dev/null
    elif command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 15 --max-time 300 -o "$_out" "$_url" 2>/dev/null
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c "
import sys, urllib.request
req = urllib.request.Request(sys.argv[1], headers={'User-Agent': 'iSign/1.0'})
with urllib.request.urlopen(req, timeout=300) as r, open(sys.argv[2], 'wb') as f:
    while True:
        b = r.read(1 << 16)
        if not b:
            break
        f.write(b)
" "$_url" "$_out" 2>/dev/null
    else
        return 127
    fi
}

# 计算文件的 SHA256；有任何工具可用就返回十六进制摘要，否则返回空。
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" 2>/dev/null | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "$1" 2>/dev/null | sed 's/.*= *//'
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c "import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())" "$1" 2>/dev/null
    fi
}

say "=================================================="
say " $NAME 安装器 v$VERSION"
say "=================================================="

# 后面所有步骤（解包、启动网页控制台）都依赖 python3，先检查，避免装到一半才失败。
command -v python3 >/dev/null 2>&1 || die "找不到 python3。请先在 a-Shell / Minis 里安装 Python 3 后重试。"

mkdir -p "$DEST" || die "无法创建目录 $DEST"

# 中途失败时清掉半成品压缩包，避免占空间
PAYLOAD="$DEST/.payload-enc.tar.gz.tmp"
cleanup() {
    if [ -f "$PAYLOAD" ]; then
        rm -f "$PAYLOAD"
    fi
}
trap cleanup EXIT HUP INT TERM

# ---- 下载（多镜像回退 + 大小校验 + 可选 SHA256）-------------------------
GOT=""

for base in $MIRRORS; do
    [ -z "$base" ] && continue
    url="$base/payload-enc.tar.gz"
    say ""
    say "下载: $url"
    rm -f "$PAYLOAD"

    fetch "$url" "$PAYLOAD"
    if [ ! -f "$PAYLOAD" ] || [ ! -s "$PAYLOAD" ]; then
        say "  下载失败，换下一个镜像"
        continue
    fi

    # 大小校验：镜像返回 404 页面/错误页时这里就能挡住
    actual_size=$(wc -c < "$PAYLOAD" | tr -d ' ')
    if [ "$actual_size" != "$SIZE" ]; then
        say "  大小不符: $actual_size != $SIZE，换下一个镜像"
        continue
    fi

    # SHA256 校验（有工具且 build.sh 填了摘要时才做）
    if [ -n "$SHA256" ]; then
        got_sha=$(sha256_of "$PAYLOAD")
        if [ -z "$got_sha" ]; then
            say "  本机没有 SHA256 工具，跳过摘要校验（大小已通过）"
        elif [ "$got_sha" != "$SHA256" ]; then
            say "  SHA256 不符: $got_sha != $SHA256，换下一个镜像"
            continue
        fi
    fi

    say "  校验通过"
    GOT="yes"
    break
done

[ -n "$GOT" ] || die "所有镜像均下载失败或校验不通过，安装中止。
如果刚更新过版本，可能是镜像还在缓存旧文件，等 1 分钟后重跑一次即可。"

# ---- 解包（拒绝绝对路径 / .. 逃逸；优先系统 tar，快）--------------------
say ""
say "解包中..."
# 先删掉上一版的可执行文件与库目录，避免升级后残留旧模块（用户数据如 account.plist 不动）
rm -rf "$DEST/isign.py" "$DEST/isignweb.py" "$DEST/lib" "$DEST/web"

# 快速安全检查：扫一遍成员名，出现绝对路径或 .. 直接拒绝
if command -v tar >/dev/null 2>&1; then
    if tar -tzf "$PAYLOAD" 2>/dev/null | grep -E '(^/|(^|/)\.\.(/|$))' >/dev/null; then
        die "检测到不安全路径，拒绝解包。"
    fi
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

# ---- 创建命令软链（不支持软链时退回包装脚本）---------------------------
mkdir -p "$HOME/Documents/bin"
TARGET="$DEST/isign.py"
LINK="$HOME/Documents/bin/$BIN"
rm -f "$LINK"
if ! ln -s "$TARGET" "$LINK" 2>/dev/null; then
    printf '#!/bin/sh\nexec python3 "%s" "$@"\n' "$TARGET" > "$LINK" || die "创建命令失败。"
    chmod +x "$LINK" 2>/dev/null
    say "（当前文件系统不支持软链，已改用包装脚本）"
fi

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
if [ -t 0 ]; then
    printf '直接启动请回车，输入 n 跳过: '
    read -r _ans 2>/dev/null || _ans=""
else
    # 非交互（例如 curl ... | sh）：不阻塞、不擅自起服务
    _ans="n"
    say "（非交互环境，已跳过自动启动）"
fi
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