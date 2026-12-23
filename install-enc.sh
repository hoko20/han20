#!/bin/sh
# ============================================================================
# iSign 一键安装脚本（加密版，由 build.sh 生成，请勿直接编辑本文件）
#   品牌：iSign   命令：isign   安装目录：Documents/.isign
# 机制：多镜像回退 + 大小 / SHA256 校验 + 解包 + 安装时生成本机随机密钥
#       （device.key, 0600）将内核重封为设备专属密文 + 装完输入 isign 打开控制台
# 说明：a-Shell / Minis 精简环境通常没有 sha256sum / shasum，SHA256 只在
#       有相应工具（含 python3）时校验；下载用 wget/curl/python3 兜底，
#       解包优先用系统 tar，无 tar 时回退 python3。
# ============================================================================

VERSION="1.0.38"
SIZE=726459
SHA256="e8f2f87606f2f95677731b7cbbc328a5d7396b60631a633d26861478ffd67156"
NAME="iSign"
BIN="isign"
DEST="$HOME/Documents/.isign"
TOTAL=5

# 下载源：按顺序尝试，前一个失败就换下一个（每行一个地址，勿加引号）
MIRRORS='

https://gh-proxy.com/https://raw.githubusercontent.com/hoko20/han20/main
https://ghproxy.net/https://raw.githubusercontent.com/hoko20/han20/main
https://cdn.jsdelivr.net/gh/hoko20/han20@main
https://gcore.jsdelivr.net/gh/hoko20/han20@main
https://raw.githubusercontent.com/hoko20/han20/main
'

# ---- 颜色（只在终端里启用）--------------------------------------------------
if [ -t 1 ]; then
    C0=$(printf '\033[0m')
    CB=$(printf '\033[1m')
    CD=$(printf '\033[2m')
    CG=$(printf '\033[32m')
    CR=$(printf '\033[31m')
else
    C0=""; CB=""; CD=""; CG=""; CR=""
fi

hr() { printf '%s\n' "=============================================="; }
step() { printf '\n  %s[%s/%s]%s %s\n' "$CB" "$1" "$TOTAL" "$C0" "$2"; }
detail() { printf '        %s%s%s\n' "$CD" "$*" "$C0"; }
good() { printf '        %s✔%s %s\n' "$CG" "$C0" "$*"; }
bad() { printf '        %s✘%s %s\n' "$CR" "$C0" "$*"; }
die() { printf '\n  %s✘%s %s\n\n' "$CR" "$C0" "$*" >&2; exit 1; }

# 把家目录缩成 ~，别让 iOS 那串容器路径刷屏
short() {
    case "$1" in
        "$HOME"/*) printf '~%s' "${1#"$HOME"}" ;;
        *) printf '%s' "$1" ;;
    esac
}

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
python3 -c "from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305" >/dev/null 2>&1 ||
    die "缺少 cryptography 的 AEAD 支持，请先运行：pip install cryptography"

# ---- 2 安装目录 -------------------------------------------------------------
step 2 "准备安装目录"
mkdir -p "$DEST" 2>/dev/null || die "无法创建目录 $DEST"
mkdir -p "$HOME/Documents/bin" 2>/dev/null || true
good "$(short "$DEST")"

# ---- 3 下载 -----------------------------------------------------------------
step 3 "下载安装包"
detail "约 $((SIZE / 1024)) KB，自动挑选可用镜像"
PAYLOAD="$DEST/.payload-enc.tar.gz.tmp"
cleanup() {
    [ -f "$PAYLOAD" ] && rm -f "$PAYLOAD"
}
trap cleanup EXIT HUP INT TERM

GOT=""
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
        break
    fi
    bad "连不上，换下一个"
done

if [ -z "$GOT" ]; then
    die "所有下载源都失败了。
       如果刚发布新版本，镜像可能还在缓存旧文件，等 1 分钟后重跑一次即可。"
fi
good "已下载并通过校验（$((SIZE / 1024)) KB）"

# ---- 4 解包（先解到临时目录，校验通过才替换；中途失败自动回滚）------------
step 4 "解包与本机封存"
NEW="$DEST/.new"
OLD="$DEST/.old"
rm -rf "$NEW" "$OLD"
mkdir -p "$NEW" 2>/dev/null || die "无法创建临时目录 $NEW"
cleanup() {
    [ -f "$PAYLOAD" ] && rm -f "$PAYLOAD"
    [ -d "$NEW" ] && rm -rf "$NEW"
}
trap cleanup EXIT HUP INT TERM

if command -v tar >/dev/null 2>&1; then
    if tar -tzf "$PAYLOAD" 2>/dev/null | grep -E '(^/|(^|/)\.\.(/|$))' >/dev/null; then
        die "安装包里有不安全路径，已拒绝解包。"
    fi
    tar -xzf "$PAYLOAD" -C "$NEW" || die "解包失败（原版本未改动）。"
else
    # 没有 tar 时用 python3 解包。整条写成一行：a-Shell 的 ios_system 会把
    # 多行引号里的参数重新切分，跨行写的 python -c 到那边会碎掉。
    python3 -c "import sys,os,tarfile;d=os.path.realpath(sys.argv[2]);t=tarfile.open(sys.argv[1],'r:gz');bad=[m.name for m in t.getmembers() if m.issym() or m.islnk() or not (os.path.realpath(os.path.join(d,m.name))==d or os.path.realpath(os.path.join(d,m.name)).startswith(d+os.sep))];sys.exit('unsafe path: '+','.join(bad[:3])) if bad else t.extractall(d)" "$PAYLOAD" "$NEW" || die "解包失败（原版本未改动）。"
fi

# 校验：关键文件齐全 + 加密内核 + 语法能过
[ -f "$NEW/isign.py" ] || die "安装包不完整（缺 isign.py），原版本未改动。"
[ -f "$NEW/lib/isign/__init__.py" ] || die "安装包不完整（缺底层库），原版本未改动。"
[ -f "$NEW/web/index.html" ] || die "安装包不完整（缺页面），原版本未改动。"
[ -f "$NEW/lib/isign/_core.bin" ] || die "安装包不完整（缺加密内核），原版本未改动。"
[ -f "$NEW/lib/isign/_seal.py" ] || die "安装包不完整（缺安装封存器），原版本未改动。"
python3 -c "import ast,sys;[ast.parse(open(f,encoding='utf-8').read()) for f in sys.argv[1:]]" \
    "$NEW/isign.py" "$NEW/isignweb.py" "$NEW/lib/isign/__init__.py" "$NEW/lib/isign/_seal.py" >/dev/null 2>&1 ||
    die "安装包里的脚本有语法错误，已放弃（原版本未改动）。"
good "已校验（发布加密内核）"

# ---- 本机随机密钥与设备专属封存 ---------------------------------------------
detail "生成本机密钥并封存内核（每台设备独立，不随安装包分发）"
KEYTMP="$DEST/.device.key.tmp"
cleanup() {
    [ -f "$PAYLOAD" ] && rm -f "$PAYLOAD"
    [ -f "$KEYTMP" ] && rm -f "$KEYTMP"
    [ -d "$NEW" ] && rm -rf "$NEW"
}
trap cleanup EXIT HUP INT TERM
rm -f "$KEYTMP"
python3 -c "import os,sys;k=os.urandom(32);fd=os.open(sys.argv[1],os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600);f=os.fdopen(fd,'wb');f.write(k);f.flush();os.fsync(f.fileno());f.close()" "$KEYTMP" ||
    die "无法生成本机密钥，请检查 $DEST 是否可写（原版本未改动）。"
python3 "$NEW/lib/isign/_seal.py" "$NEW/lib/isign" "$KEYTMP" ||
    die "设备内核封存失败（原版本未改动）。"
rm -f "$NEW/lib/isign/_seal.py"
ISIGN_DEVICE_KEY="$KEYTMP" python3 -c "import sys;sys.path.insert(0,sys.argv[1]);import isign;assert len(isign._load_db())==isign.MODULE_COUNT" "$NEW/lib" ||
    die "设备内核解密自检失败（原版本未改动）。"
good "已生成本机密钥并完成设备专属封存"

# 替换：旧文件（含旧 device.key）先挪到 .old，再把新的挪进来；失败就搬回去
FILES="isign.py isignweb.py ipas.json lib web"
mkdir -p "$OLD" 2>/dev/null || die "无法创建备份目录 $OLD"
for f in $FILES; do
    if [ -e "$DEST/$f" ]; then mv "$DEST/$f" "$OLD/$f" 2>/dev/null; fi
done
if [ -f "$DEST/device.key" ]; then mv "$DEST/device.key" "$OLD/device.key" 2>/dev/null; fi
BROKE=""
for f in $FILES; do
    if [ -e "$NEW/$f" ]; then
        mv "$NEW/$f" "$DEST/$f" 2>/dev/null || BROKE="$f"
    fi
done
if [ -z "$BROKE" ]; then
    mv "$KEYTMP" "$DEST/device.key" 2>/dev/null || BROKE="device.key"
fi
if [ -n "$BROKE" ]; then
    for f in $FILES; do
        rm -rf "${DEST:?}/$f"
        if [ -e "$OLD/$f" ]; then mv "$OLD/$f" "$DEST/$f" 2>/dev/null; fi
    done
    rm -f "$DEST/device.key"
    if [ -e "$OLD/device.key" ]; then mv "$OLD/device.key" "$DEST/device.key" 2>/dev/null; fi
    die "替换文件失败（$BROKE），已回滚到上一版。"
fi
rm -rf "$OLD" "$NEW"
rm -f "$PAYLOAD"
good "已解包到 $(short "$DEST")"

# ---- 5 命令 -----------------------------------------------------------------
step 5 "创建命令"
TARGET="$DEST/isign.py"
LINK="$HOME/Documents/bin/$BIN"
rm -f "$LINK"
# 优先真实软链（a-Shell 会把 bin 下带 python 声明的文件交给 Python 运行）；
# 文件系统不支持软链时，写一个同样带 python 声明的小启动器，别写成 sh 包装，
# 否则 a-Shell 会把它当 shell 脚本、找不到 python 的那套环境。
if ln -s "$TARGET" "$LINK" 2>/dev/null && [ -L "$LINK" ]; then
    good "$(short "$LINK")"
else
    # 路径用 r'...' 包起来：Windows 风格的反斜杠、以及任何需要转义的字符都不会出事。
    # 不用 python 写这一行：a-Shell 会把跨行引号里的参数重新切分开。
    printf '%s\n' \
        '#!/usr/bin/env python3' \
        'import runpy, sys' \
        "sys.argv[0] = r'$TARGET'" \
        "runpy.run_path(r'$TARGET', run_name='__main__')" > "$LINK" || die "创建命令失败。"
    chmod +x "$LINK" 2>/dev/null
    good "$(short "$LINK")（不支持软链，已用启动器）"
fi

# ---- 完成 -------------------------------------------------------------------
printf '\n'
hr
printf '  %s✔ %s 安装完成%s\n' "$CG" "$NAME" "$C0"
printf '  输入 %s%s%s 打开控制台\n' "$CB" "$BIN" "$C0"
printf '  终端菜单：%s%s menu%s\n' "$CB" "$BIN" "$C0"
hr
printf '\n'
