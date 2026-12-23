#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把明文 payload 打包成加密版 payload-enc（v2：ChaCha20-Poly1305 AEAD）。

格式说明：
  发布包内 lib/isign/_core.bin：
    MAGIC(8) + NONCE(12) + ChaCha20Poly1305(outer_pub, NONCE,
        zlib(JSON{模块名: {"p", "n", "s"}}), AAD_outer)
  其中每个模块的 s = ChaCha20Poly1305(module_pub, n, zlib(源码), AAD_module)

  每台设备安装时：
    1) install-enc.sh 生成 32 字节随机 device.key（0600，不随包分发）
    2) 一次性 _seal.py 用发布密钥解开 _core.bin，逐模块用设备密钥重新
       封存为 _core.local.bin，然后删除 _core.bin 与 _seal.py
    3) loader 只从 device.key 派生密钥解密 _core.local.bin

发布密钥 PUB_KEY 与 loader 中不包含共用密钥；即便拿到单台设备的
_core.local.bin，没有该机 device.key 也无法解密。

用法（在仓库根目录）：
    python tools/build_enc.py            # 重新生成 _core.bin + _seal.py + 资源
    python tools/build_enc.py --check    # 只比对明文与包内模块清单

做完之后按发布流程重建两个 tar.gz 并同步 install.sh / install-enc.sh 的 SIZE、SHA256。
"""

import argparse
import base64
import hashlib
import hmac
import json
import os
import re
import shutil
import sys
import zlib

from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "payload")
OUT = os.path.join(ROOT, "payload-enc")
LOADER = os.path.join(OUT, "lib", "isign", "__init__.py")
BLOB = os.path.join(OUT, "lib", "isign", "_core.bin")
SEAL = os.path.join(OUT, "lib", "isign", "_seal.py")

FORMAT = b"ISGN2\x00\x01\x00"
KEY_LEN = 32
NONCE_LEN = 12
# 发布期一次性封存密钥：只用于打包 _core.bin 和安装时 _seal.py 解封重封，
# 安装完成后 _seal.py 与 _core.bin 都会被删除，不会留在设备上。
PUB_KEY = bytes.fromhex("9B4F2D7A5C18E63B04A9F1C8D27E5306B1A4C9F083E726D5B3A18C4F0E297D62")


def b64(data):
    return base64.b64encode(data).decode("ascii")


def unb64(text):
    return base64.b64decode(text)


def hkdf(ikm, info, length=KEY_LEN):
    """与加载器一致的 HKDF-SHA256。"""
    prk = hmac.new(FORMAT, ikm, hashlib.sha256).digest()
    okm, block, counter = b"", b"", 1
    while len(okm) < length:
        block = hmac.new(prk, block + info + bytes((counter,)), hashlib.sha256).digest()
        okm += block
        counter += 1
    return okm[:length]


def keys(key):
    return hkdf(key, b"iSign/core/v2/outer"), hkdf(key, b"iSign/core/v2/module")


def aad(tag, version, count, name=""):
    v = FORMAT + version.encode("utf-8") + b"|" + str(count).encode("ascii") + b"|" + tag.encode("ascii")
    return v + b"|" + name.encode("utf-8") if name else v


def open_aead(key, nonce, sealed, tag):
    try:
        return ChaCha20Poly1305(key).decrypt(nonce, sealed, tag)
    except Exception as exc:
        raise ValueError("AEAD 认证失败：%s" % exc) from exc


def loader_const(name, pattern=r'"([^"]+)"'):
    text = open(LOADER, encoding="utf-8").read()
    found = re.search(r"^%s\s*=\s*%s" % (name, pattern), text, flags=re.M)
    return found.group(1) if found else None


def install_version():
    text = open(os.path.join(ROOT, "install.sh"), encoding="utf-8").read()
    found = re.search(r'^VERSION="([^"]+)"', text, flags=re.M)
    if not found:
        raise SystemExit("install.sh 里找不到 VERSION。")
    return found.group(1)


def modules(base):
    """{模块名: (是否包, 源码字节)}，跳过顶层 __init__.py（那就是加载器本身）。"""
    found = {}
    for folder, dirs, files in os.walk(base):
        dirs[:] = [d for d in dirs if d != "__pycache__"]
        for name in files:
            if not name.endswith(".py"):
                continue
            path = os.path.join(folder, name)
            rel = os.path.relpath(path, os.path.join(SRC, "lib"))
            if rel == os.path.join("isign", "__init__.py"):
                continue
            parts = rel[:-3].split(os.sep)
            is_pkg = parts[-1] == "__init__"
            if is_pkg:
                parts = parts[:-1]
            found[".".join(parts)] = (is_pkg, open(path, "rb").read())
    return found


def pack(found, version, count):
    """用发布密钥封存所有模块，写出 _core.bin。"""
    outer_key, module_key = keys(PUB_KEY)
    db = {}
    for name, (is_pkg, src) in sorted(found.items()):
        nonce = os.urandom(NONCE_LEN)
        sealed = ChaCha20Poly1305(module_key).encrypt(
            nonce, zlib.compress(src, 9), aad("module", version, count, name))
        db[name] = {"p": int(is_pkg), "n": b64(nonce), "s": b64(sealed)}
    plain = zlib.compress(json.dumps(db, ensure_ascii=False).encode("utf-8"), 9)
    nonce = os.urandom(NONCE_LEN)
    sealed = ChaCha20Poly1305(outer_key).encrypt(
        nonce, plain, aad("outer", version, count))
    with open(BLOB, "wb") as f:
        f.write(FORMAT + nonce + sealed)
    return db


def read_db(raw, version, count):
    """用发布密钥解开 _core.bin，返回模块清单（用于 --check）。"""
    head = len(FORMAT) + NONCE_LEN
    if len(raw) <= head + 16 or raw[:len(FORMAT)] != FORMAT:
        raise SystemExit("_core.bin 格式不对，请重新运行 build_enc.py。")
    outer_key, _ = keys(PUB_KEY)
    plain = zlib.decompress(open_aead(
        outer_key, raw[len(FORMAT):head], raw[head:], aad("outer", version, count)))
    return json.loads(plain.decode("utf-8"))


def write_seal(version, count):
    """生成安装期一次性封存器 _seal.py（安装后由 install-enc.sh 删除）。"""
    content = '''#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""安装期一次性内核封存器：用本机 device.key 把 _core.bin 重封为 _core.local.bin。

由 tools/build_enc.py 生成；安装完成后由 install-enc.sh 删除。
用法：python3 _seal.py <lib/isign 目录> <device.key 路径>
"""
import sys
import os
import json
import zlib
import base64
import hashlib
import hmac

try:
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
except ImportError:
    sys.exit("缺少 cryptography，请先运行：pip install cryptography")

FORMAT = __FMT__
VERSION = __VERSION__
MODULE_COUNT = __COUNT__
PUB_KEY = bytes.fromhex("__PUB__")


def hkdf(ikm, info, length=32):
    prk = hmac.new(FORMAT, ikm, hashlib.sha256).digest()
    okm, block, counter = b"", b"", 1
    while len(okm) < length:
        block = hmac.new(prk, block + info + bytes((counter,)), hashlib.sha256).digest()
        okm += block
        counter += 1
    return okm[:length]


def keys(key):
    return hkdf(key, b"iSign/core/v2/outer"), hkdf(key, b"iSign/core/v2/module")


def aad(tag, name=""):
    v = FORMAT + VERSION.encode("utf-8") + b"|" + str(MODULE_COUNT).encode("ascii") + b"|" + tag.encode("ascii")
    return v + b"|" + name.encode("utf-8") if name else v


def open_aead(key, nonce, sealed, tag):
    try:
        return ChaCha20Poly1305(key).decrypt(nonce, sealed, tag)
    except Exception as exc:
        sys.exit("发布内核校验失败：%s" % exc)


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: _seal.py <lib_dir> <device.key>")
    lib_dir, key_path = sys.argv[1], sys.argv[2]
    src_blob = os.path.join(lib_dir, "_core.bin")
    dst_blob = os.path.join(lib_dir, "_core.local.bin")
    raw = open(src_blob, "rb").read()
    head = len(FORMAT) + 12
    if len(raw) <= head + 16 or raw[:len(FORMAT)] != FORMAT:
        sys.exit("发布内核格式不对，请重新运行安装脚本。")
    dev = open(key_path, "rb").read()
    if len(dev) != 32:
        sys.exit("本机密钥无效，请重新运行安装脚本。")
    pub_out, pub_mod = keys(PUB_KEY)
    dev_out, dev_mod = keys(dev)
    db = json.loads(zlib.decompress(
        open_aead(pub_out, raw[len(FORMAT):head], raw[head:], aad("outer"))).decode("utf-8"))

    sealed_db = {}
    for name, entry in sorted(db.items()):
        # 模块密文解开后仍是 zlib(源码)，直接用设备密钥重新封存，
        # 与加载器里的 zlib.decompress(_open(...)) 保持一致。
        compressed = open_aead(
            pub_mod, base64.b64decode(entry["n"]),
            base64.b64decode(entry["s"]), aad("module", name))
        nonce = os.urandom(12)
        sealed_db[name] = {
            "p": entry["p"],
            "n": base64.b64encode(nonce).decode("ascii"),
            "s": base64.b64encode(ChaCha20Poly1305(dev_mod).encrypt(
                nonce, compressed, aad("module", name))).decode("ascii"),
        }
    plain = zlib.compress(json.dumps(sealed_db, ensure_ascii=False).encode("utf-8"), 9)
    nonce = os.urandom(12)
    sealed = ChaCha20Poly1305(dev_out).encrypt(nonce, plain, aad("outer"))

    tmp = dst_blob + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(FORMAT + nonce + sealed)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, dst_blob)
    os.remove(src_blob)
    print("sealed %d modules" % len(sealed_db))


if __name__ == "__main__":
    main()
'''
    content = (content.replace("__FMT__", repr(FORMAT))
               .replace("__VERSION__", repr(version))
               .replace("__COUNT__", str(count))
               .replace("__PUB__", PUB_KEY.hex().upper()))
    with open(SEAL, "w", encoding="utf-8", newline="\n") as f:
        f.write(content)


def sync_resources():
    """资源和前端保持明文：照着明文 payload 覆盖到加密版。"""
    copied = 0
    for folder, dirs, files in os.walk(os.path.join(SRC, "lib", "isign")):
        dirs[:] = [d for d in dirs if d != "__pycache__"]
        for name in files:
            if name.endswith(".py"):
                continue
            src = os.path.join(folder, name)
            rel = os.path.relpath(src, os.path.join(SRC, "lib", "isign"))
            dst = os.path.join(OUT, "lib", "isign", rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            if not os.path.exists(dst) or open(src, "rb").read() != open(dst, "rb").read():
                shutil.copy2(src, dst)
                copied += 1
    for name in ("isign.py", "isignweb.py", "ipas.json"):
        shutil.copy2(os.path.join(SRC, name), os.path.join(OUT, name))
    web_src, web_dst = os.path.join(SRC, "web"), os.path.join(OUT, "web")
    for folder, dirs, files in os.walk(web_src):
        dirs[:] = [d for d in dirs if d != "__pycache__"]
        for name in files:
            src = os.path.join(folder, name)
            dst = os.path.join(web_dst, os.path.relpath(src, web_src))
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            if not os.path.exists(dst) or open(src, "rb").read() != open(dst, "rb").read():
                shutil.copy2(src, dst)
                copied += 1
    return copied


def drop_plaintext():
    """删掉加密版里多余的 .py（加载器与安装期封存器除外）。"""
    removed = []
    keep = {os.path.abspath(LOADER), os.path.abspath(SEAL)}
    base = os.path.join(OUT, "lib", "isign")
    for folder, dirs, files in os.walk(base):
        dirs[:] = [d for d in dirs if d != "__pycache__"]
        for name in files:
            if not name.endswith(".py"):
                continue
            path = os.path.join(folder, name)
            if os.path.abspath(path) in keep:
                continue
            os.remove(path)
            removed.append(os.path.relpath(path, OUT))
    return removed


def set_constants(count, version, build):
    text = open(LOADER, encoding="utf-8").read()
    new, n1 = re.subn(r"^MODULE_COUNT = \d+$", "MODULE_COUNT = %d" % count, text, flags=re.M)
    if not n1:
        raise SystemExit("加载器里找不到 MODULE_COUNT。")
    new, n2 = re.subn(r'^VERSION = "[^"]+"$', 'VERSION = "%s"' % version, new, flags=re.M)
    if not n2:
        raise SystemExit("加载器里找不到 VERSION。")
    new, n3 = re.subn(r"^BUILD = \d+$", "BUILD = %d" % build, new, flags=re.M)
    if not n3:
        raise SystemExit("加载器里找不到 BUILD。")
    if new != text:
        open(LOADER, "w", encoding="utf-8", newline="\n").write(new)


def main():
    parser = argparse.ArgumentParser(description="生成加密版 payload-enc（v2 AEAD）")
    parser.add_argument("--check", action="store_true", help="只比对，不写文件")
    args = parser.parse_args()

    if not os.path.isfile(LOADER):
        raise SystemExit("找不到加密版加载器：%s" % LOADER)
    version = install_version()
    found = modules(os.path.join(SRC, "lib"))

    # 明文里有没有、加密 blob 里没有的模块
    if os.path.isfile(BLOB):
        try:
            old_version = loader_const("VERSION")
            old_count = int(loader_const("MODULE_COUNT", r"(\d+)"))
            old = read_db(open(BLOB, "rb").read(), old_version, old_count)
        except (ValueError, SystemExit):
            # 从 v1（XOR 格式）首次升级：旧 blob 解不开，直接重建
            old = {}
    else:
        old = {}
    missing = sorted(set(found) - set(old))
    extra = sorted(set(old) - set(found))
    print("明文模块 %d 个，加密版 %d 个" % (len(found), len(old)))
    if missing:
        print("加密版缺：%s" % ", ".join(missing))
    if extra:
        print("加密版多：%s" % ", ".join(extra))
    if args.check:
        return 1 if missing else 0

    build = int(version.split(".")[-1])
    set_constants(len(found), version, build)
    db = pack(found, version, len(found))
    write_seal(version, len(found))
    copied = sync_resources()
    removed = drop_plaintext()
    size = os.path.getsize(BLOB)
    print("已写 %s（%d 个模块，%d 字节，%s）" % (
        os.path.relpath(BLOB, ROOT), len(db), size, "AEAD-v2"))
    print("同步资源 %d 个文件；清掉明文模块 %d 个；生成安装封存器 %s" % (
        copied, len(removed), os.path.relpath(SEAL, ROOT)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
