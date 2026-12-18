#!/bin/sh
# ============================================================================
# iSign 一键安装脚本（加密版，由 build.sh 生成，请勿直接编辑本文件）
#   品牌：iSign   命令：isign   安装目录：Documents/.isign
# 机制：多镜像回退 + 大小 / SHA256 校验 + 解包 + 装完直接进入功能菜单
# 说明：a-Shell / Minis 精简环境通常没有 sha256sum / shasum，SHA256 只在
#       有相应工具（含 python3）时校验；下载用 wget/curl/python3 兜底，
#       解包优先用系统 tar，无 tar 时回退 python3。
# ============================================================================

VERSION="1.0.22"
SIZE=679192
SHA256="141a03e50031635d3f40251b60a5cb6a58fb7508b5b1504331243aa8ff4b11c9"
NAME="iSign"
BIN="isign"
SELF="install-enc.sh"
DEST="$HOME/Documents/.isign"
TOTAL=5

# 下载源：按顺序尝试，前一个失败就换下一个（每行一个地址，勿加引号）
MIRRORS='
https://raw.githubusercontent.com/hoko20/han20/main
https://gh-proxy.com/https://raw.githubusercontent.com/hoko20/han20/main
https://ghproxy.net/https://raw.githubusercontent.com/hoko20/han20/main
https://cdn.jsdelivr.net/gh/hoko20/han20@main
https://gcore.jsdelivr.net/gh/hoko20/han20@main
'

# 第一个可用镜像，用来提示「下次这样装」的完整地址
BASE=""
for _m in $MIRRORS; do
    if [ -n "$_m" ]; then
        BASE="$_m"
        break
    fi
done

# ---- 颜色（只在终端里启用）--------------------------------------------------
if [ -t 1 ]; then
    C0=$(printf '\033[0m')
    CB=$(printf '\033[1m')
    CD=$(printf '\033[2m')
    CG=$(printf '\033[32m')
    CR=$(printf '\033[31m')
    CY=$(printf '\033[33m')
else
    C0=""; CB=""; CD=""; CG=""; CR=""; CY=""
fi

hr() { printf '%s\n' "=============================================="; }
step() { printf '\n  %s[%s/%s]%s %s\n' "$CB" "$1" "$TOTAL" "$C0" "$2"; }
detail() { printf '        %s%s%s\n' "$CD" "$*" "$C0"; }
good() { printf '        %s✔%s %s\n' "$CG" "$C0" "$*"; }
bad() { printf '        %s✘%s %s\n' "$CR" "$C0" "$*"; }
die() { printf '\n  %s✘%s %s\n\n' "$CR" "$C0" "$*" >&2; exit 1; }

# 下载一个地址到文件；成功返回 0
fetch() {
    _url=$1
    _out=$2
    if command -v wget >/dev/null 2>&1; then
        # -T 60 -t 1：镜像被墙时最多等 60 秒就放弃，不要卡死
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

# 计算文件的 SHA256；有工具就返回摘要，否则返回空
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

printf '\n'
hr
printf '  %siSign 安装程序%s  %sv%s%s\n' "$CB" "$C0" "$CD" "$VERSION" "$C0"
printf '  %siPhone 本机侧载工具%s\n' "$CD" "$C0"
hr

# ---- 1 检查环境 -------------------------------------------------------------
step 1 "检查运行环境"
if ! command -v python3 >/dev/null 2>&1; then
    bad "没有找到 python3"
    die "请先在 a-Shell / Minis 里安装 Python 3，然后重新运行本命令。"
fi
PYV=$(python3 -c "import sys;print('%d.%d.%d' % sys.version_info[:3])" 2>/dev/null)
good "Python ${PYV:-3.x}"

# ---- 2 安装目录 -------------------------------------------------------------
step 2 "准备安装目录"
mkdir -p "$DEST" 2>/dev/null || die "无法创建目录 $DEST"
mkdir -p "$HOME/Documents/bin" 2>/dev/null || true
good "$DEST"

# ---- 3 下载 -----------------------------------------------------------------
step 3 "下载安装包"
detail "约 $((SIZE / 1024)) KB，自动挑选可用镜像"
PAYLOAD="$DEST/.payload-enc.tar.gz.tmp"
cleanup() {
    [ -f "$PAYLOAD" ] && rm -f "$PAYLOAD"
}
trap cleanup EXIT HUP INT TERM

GOT=""
GOOD_BASE=""
for base in $MIRRORS; do
    [ -z "$base" ] && continue
    host=$(printf '%s' "$base" | sed -e 's#^[a-z]*://##' -e 's#/.*##')
    printf '        %s· %s%s\n' "$CD" "${host:-镜像}" "$C0"
    rm -f "$PAYLOAD"
    if fetch "$base/payload-enc.tar.gz" "$PAYLOAD" && [ -s "$PAYLOAD" ]; then
        actual=$(wc -c < "$PAYLOAD" | tr -d ' ')
        if [ "$actual" != "$SIZE" ]; then
            bad "大小不符（$actual ≠ $SIZE），换下一个"
            continue
        fi
        if [ -n "$SHA256" ]; then
            got=$(sha256_of "$PAYLOAD")
            if [ -n "$got" ] && [ "$got" != "$SHA256" ]; then
                bad "SHA256 不符，换下一个"
                continue
            fi
        fi
        GOT="yes"
        GOOD_BASE="$base"
        break
    fi
    bad "连不上，换下一个"
done

if [ -z "$GOT" ]; then
    die "所有下载源都失败了。
       如果刚发布新版本，镜像可能还在缓存旧文件，等 1 分钟后重跑一次即可。"
fi
good "已下载并通过校验（$((SIZE / 1024)) KB）"

# ---- 4 解包 -----------------------------------------------------------------
step 4 "解包"
rm -rf "$DEST/isign.py" "$DEST/isignweb.py" "$DEST/lib" "$DEST/web"
if command -v tar >/dev/null 2>&1; then
    if tar -tzf "$PAYLOAD" 2>/dev/null | grep -E '(^/|(^|/)\.\.(/|$))' >/dev/null; then
        die "安装包里有不安全路径，已拒绝解包。"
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
rm -f "$PAYLOAD"
good "已解包到 $DEST"

# ---- 5 命令 -----------------------------------------------------------------
step 5 "创建命令"
TARGET="$DEST/isign.py"
LINK="$HOME/Documents/bin/$BIN"
rm -f "$LINK"
if ln -s "$TARGET" "$LINK" 2>/dev/null; then
    good "$LINK"
else
    printf '#!/bin/sh\nexec python3 "%s" "$@"\n' "$TARGET" > "$LINK" || die "创建命令失败。"
    chmod +x "$LINK" 2>/dev/null
    good "$LINK（系统不支持软链，已用包装脚本）"
fi

# ---- 完成，直接进入菜单 -----------------------------------------------------
printf '\n'
hr
printf '  %s✔ %s 安装完成%s\n' "$CG" "$NAME" "$C0"
printf '  %s以后随时可以输入 %s 进入菜单%s\n' "$CD" "$BIN" "$C0"
hr
printf '\n'

# 情况一：交互式运行（stdin 还是终端）——直接进菜单
if [ -t 0 ]; then
    python3 "$TARGET"
    exit $?
fi

# 情况二：curl | sh。stdin 被脚本本身占住了，但 a-Shell 的终端（pty）
# 是双向的——只要 1-9 号描述符里还有连着终端的，就能借来当键盘。
_fd=1
while [ "$_fd" -le 9 ]; do
    if eval "[ -t $_fd ]" 2>/dev/null; then
        printf '  正在启动功能菜单…\n\n'
        eval "python3 \"\$TARGET\" <&$_fd"
        exit $?
    fi
    _fd=$((_fd + 1))
done

# 情况三：再试 /dev/tty、/dev/console（iOS 沙箱常拒绝，失败要安静）
for _tty in /dev/tty /dev/console; do
    if [ -r "$_tty" ] 2>/dev/null; then
        ( python3 "$TARGET" < "$_tty" ) 2>/dev/null
        if [ $? -eq 0 ]; then
            exit 0
        fi
    fi
done

printf '  %s⚠ 菜单没能自动打开：终端的输入被安装命令占用了。%s\n' "$CY" "$C0"
printf '  执行下面这行进入菜单：\n\n'
printf '      python3 %s\n\n' "$LINK"
printf '  下次想装完直接进菜单，先把脚本存成文件再执行（不要用管道）：\n\n'
printf '      cd ~/Documents && python3 -c "%s" && sh i.sh\n\n' \
    "import urllib.request;open('i.sh','wb').write(urllib.request.urlopen('${GOOD_BASE:-$BASE}/$SELF').read())"