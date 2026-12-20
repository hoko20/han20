#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把明文 payload 打包成加密版 payload-enc。

背景：加密版的模块放在 `lib/isign/_core.bin` 里，由 `lib/isign/__init__.py`
（内存加载器）在 import 时解密执行。原来的 build_crypto.py 已经丢失，
所以这里按加载器里写明的同一套格式自己打包：

    _core.bin = zlib( JSON{模块名: {"p": 是否包, "s": base64(zlib(源码))}} )
                XOR SHA256 计数器密钥流

密钥直接从加载器里读，两边永远一致。

用法（在仓库根目录）：
    python tools/build_enc.py            # 重新生成 _core.bin + 资源 + 前端
    python tools/build_enc.py --check    # 只检查加密版是否落后于明文

做完之后按发布流程重建两个 tar.gz 并同步 install.sh / install-enc.sh 的 SIZE、SHA256。
"""

import argparse
import base64
import hashlib
import json
import os
import re
import shutil
import sys
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "payload")
OUT = os.path.join(ROOT, "payload-enc")
LOADER = os.path.join(OUT, "lib", "isign", "__init__.py")
BLOB = os.path.join(OUT, "lib", "isign", "_core.bin")


def stream(key, n):
    """与加载器一致的密钥流（SHA256 分块计数器模式）。"""
    out = bytearray()
    counter = 0
    while len(out) < n:
        out.extend(hashlib.sha256(key + counter.to_bytes(4, "big")).digest())
        counter += 1
    return bytes(out[:n])


def loader_key(text):
    found = re.search(r'_KEY\s*=\s*bytes\.fromhex\("([0-9A-Fa-f]+)"\)', text)
    if not found:
        raise SystemExit("加载器里找不到 _KEY，格式可能变了。")
    return bytes.fromhex(found.group(1))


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


def pack(found, key):
    db = {name: {"p": int(is_pkg), "s": base64.b64encode(zlib.compress(src, 9)).decode()}
          for name, (is_pkg, src) in sorted(found.items())}
    plain = zlib.compress(json.dumps(db, ensure_ascii=False).encode("utf-8"), 9)
    raw = bytes(a ^ b for a, b in zip(plain, stream(key, len(plain))))
    with open(BLOB, "wb") as f:
        f.write(raw)
    return db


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
    """删掉加密版里多余的 .py（加载器和顶层 __init__ 除外），免得明文盖住加密模块。"""
    removed = []
    base = os.path.join(OUT, "lib", "isign")
    for folder, dirs, files in os.walk(base):
        dirs[:] = [d for d in dirs if d != "__pycache__"]
        for name in files:
            if not name.endswith(".py"):
                continue
            path = os.path.join(folder, name)
            if os.path.abspath(path) == os.path.abspath(LOADER):
                continue
            os.remove(path)
            removed.append(os.path.relpath(path, OUT))
    return removed


def set_count(count):
    text = open(LOADER, encoding="utf-8").read()
    new, n = re.subn(r"^MODULE_COUNT = \d+$", "MODULE_COUNT = %d" % count, text, flags=re.M)
    if not n:
        raise SystemExit("加载器里找不到 MODULE_COUNT。")
    if new != text:
        open(LOADER, "w", encoding="utf-8", newline="\n").write(new)


def main():
    parser = argparse.ArgumentParser(description="生成加密版 payload-enc/lib/isign/_core.bin")
    parser.add_argument("--check", action="store_true", help="只比对，不写文件")
    args = parser.parse_args()

    if not os.path.isfile(LOADER):
        raise SystemExit("找不到加密版加载器：%s" % LOADER)
    key = loader_key(open(LOADER, encoding="utf-8").read())
    found = modules(os.path.join(SRC, "lib"))

    # 明文里有没有、加密 blob 里没有的模块
    if os.path.isfile(BLOB):
        raw = open(BLOB, "rb").read()
        old = json.loads(zlib.decompress(bytes(a ^ b for a, b in
                                              zip(raw, stream(key, len(raw))))).decode("utf-8"))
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

    db = pack(found, key)
    copied = sync_resources()
    removed = drop_plaintext()
    set_count(len(db))
    size = os.path.getsize(BLOB)
    print("已写 %s（%d 个模块，%d 字节）" % (os.path.relpath(BLOB, ROOT), len(db), size))
    print("同步资源 %d 个文件；清掉明文模块 %d 个" % (copied, len(removed)))
    return 0


if __name__ == "__main__":
    sys.exit(main())