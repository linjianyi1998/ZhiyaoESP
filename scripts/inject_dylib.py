#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
inject_dylib.py —— 将 dylib 注入 IPA 主程序（Mach-O 追加 LC_LOAD_DYLIB），并调用 ldid 重签名。

用法:
    python3 scripts/inject_dylib.py input.ipa ZhiyaoESP.dylib output.ipa
    python3 scripts/inject_dylib.py input.ipa ZhiyaoESP.dylib output.ipa --plist ZYOffsets.plist
    python3 scripts/inject_dylib.py input.ipa ZhiyaoESP.dylib output.ipa --name @executable_path/ZhiyaoESP.dylib

说明:
    * 仅支持 64 位小端瘦身(thin) Mach-O 的 IPA（App Store 导出的 IPA 一般是瘦身）
    * 注入后必须重新签名，脚本会自动调用 ldid -S（需安装 ldid）
    * 输出文件可直接交给 TrollStore / 轻松签 / ESign 安装（建议使用已解密 IPA）
"""

import argparse
import os
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile

MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
FAT_CIGAM = 0xBEBAFECA
LC_LOAD_DYLIB = 0x0C
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_SEGMENT_64 = 0x19


def align8(n: int) -> int:
    return (n + 7) & ~7


def sign_file(path: str) -> bool:
    ldid = shutil.which("ldid")
    if not ldid:
        print("  [warn] 未找到 ldid，跳过签名（安装前请自行签名）")
        return False
    r = subprocess.run([ldid, "-S", path], capture_output=True, text=True)
    if r.returncode != 0:
        print("  [warn] ldid 签名失败:", (r.stderr or "").strip())
        return False
    return True


def inject_macho(path: str, dylib_install_name: str) -> bool:
    with open(path, "rb") as f:
        data = bytearray(f.read())

    if len(data) < 32:
        raise SystemExit("文件太小，不是有效 Mach-O")

    magic_le = struct.unpack_from("<I", data, 0)[0]
    if magic_le in (FAT_MAGIC, FAT_CIGAM):
        raise SystemExit("这是 FAT 通用二进制，请使用瘦身(thin)后的 IPA")
    if magic_le != MH_MAGIC_64:
        raise SystemExit("不支持的 Mach-O 魔数: 0x%08x（仅支持 64 位小端）" % magic_le)

    (magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved) = \
        struct.unpack_from("<IIIIIIII", data, 0)

    if filetype != 2:  # MH_EXECUTE
        raise SystemExit("目标不是可执行文件 (MH_EXECUTE)")

    header_end = 32 + sizeofcmds
    off = 32
    first_data = None
    already = False

    for _ in range(ncmds):
        if off + 8 > len(data):
            raise SystemExit("load commands 越界")
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmdsize < 8 or off + cmdsize > len(data):
            raise SystemExit("load commands 解析失败")

        if cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB):
            name_off = struct.unpack_from("<I", data, off + 8)[0]
            raw = bytes(data[off + name_off: off + cmdsize]).split(b"\x00")[0]
            name = raw.decode("utf-8", "replace")
            if name == dylib_install_name or os.path.basename(name) == os.path.basename(dylib_install_name):
                already = True
        elif cmd == LC_SEGMENT_64:
            fileoff, filesize = struct.unpack_from("<QQ", data, off + 40)
            if fileoff > 0 and filesize > 0:
                first_data = fileoff if first_data is None else min(first_data, fileoff)
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            sect = off + 72
            for _s in range(nsects):
                if sect + 80 > off + cmdsize:
                    break
                so = struct.unpack_from("<I", data, sect + 48)[0]
                if so > 0:
                    first_data = so if first_data is None else min(first_data, so)
                sect += 80
        off += cmdsize

    if already:
        print("  [=] 已存在同名 dylib 加载命令，跳过注入")
        return False

    if first_data is None:
        raise SystemExit("无法定位首个段数据偏移")

    name_bytes = dylib_install_name.encode("utf-8") + b"\x00"
    cmdsize = align8(24 + len(name_bytes))
    space = first_data - header_end

    if space < cmdsize + 16:
        raise SystemExit(
            "头部空闲空间不足：需要 %d 字节，仅有 %d 字节。可换用未加壳/更标准的 IPA。"
            % (cmdsize + 16, space)
        )

    # struct dylib_command { cmd, cmdsize, name.offset, timestamp, current_version, compatibility_version }
    cmd_bytes = struct.pack("<IIIIII", LC_LOAD_DYLIB, cmdsize, 24, 2, 0x10000, 0x10000) + name_bytes
    cmd_bytes += b"\x00" * (cmdsize - len(cmd_bytes))

    data[header_end: header_end + cmdsize] = cmd_bytes
    struct.pack_into("<II", data, 16, ncmds + 1, sizeofcmds + cmdsize)

    with open(path, "wb") as f:
        f.write(data)
    return True


def main() -> None:
    ap = argparse.ArgumentParser(description="Inject dylib into IPA and re-sign")
    ap.add_argument("ipa", help="输入 IPA")
    ap.add_argument("dylib", help="要注入的 dylib")
    ap.add_argument("output", help="输出 IPA")
    ap.add_argument("--name", default="@executable_path/ZhiyaoESP.dylib",
                    help="注入到主程序的 LC_LOAD_DYLIB 路径（默认 @executable_path/ZhiyaoESP.dylib）")
    ap.add_argument("--plist", default=None,
                    help="额外复制到 .app 根目录的配置文件（如 ZYOffsets.plist）")
    args = ap.parse_args()

    if not os.path.isfile(args.ipa):
        raise SystemExit("找不到 IPA: " + args.ipa)
    if not os.path.isfile(args.dylib):
        raise SystemExit("找不到 dylib: " + args.dylib)

    work = tempfile.mkdtemp(prefix="zy_inject_")
    try:
        print("[1/4] 解压 IPA ...")
        with zipfile.ZipFile(args.ipa) as z:
            z.extractall(work)

        payload = os.path.join(work, "Payload")
        if not os.path.isdir(payload):
            raise SystemExit("IPA 内没有 Payload 目录，不是合法 IPA")

        app_dir = None
        for n in sorted(os.listdir(payload)):
            p = os.path.join(payload, n)
            if n.endswith(".app") and os.path.isdir(p):
                app_dir = p
                break
        if not app_dir:
            raise SystemExit("未找到 .app 目录")

        info_path = os.path.join(app_dir, "Info.plist")
        with open(info_path, "rb") as f:
            info = plistlib.load(f)
        exe_name = info.get("CFBundleExecutable")
        if not exe_name:
            raise SystemExit("Info.plist 缺少 CFBundleExecutable")
        exe_path = os.path.join(app_dir, exe_name)
        if not os.path.isfile(exe_path):
            raise SystemExit("找不到主程序: " + exe_path)

        print(f"      App: {os.path.basename(app_dir)} / 可执行文件: {exe_name}")

        print("[2/4] 复制 dylib 并签名 ...")
        dylib_dst = os.path.join(app_dir, os.path.basename(args.name))
        shutil.copyfile(args.dylib, dylib_dst)
        sign_file(dylib_dst)

        if args.plist and os.path.isfile(args.plist):
            shutil.copyfile(args.plist, os.path.join(app_dir, os.path.basename(args.plist)))
            print("      已附带配置:", os.path.basename(args.plist))

        print("[3/4] 注入 LC_LOAD_DYLIB ...")
        changed = inject_macho(exe_path, args.name)
        if changed:
            sign_file(exe_path)

        print("[4/4] 重新打包 ...")
        out = os.path.abspath(args.output)
        if os.path.exists(out):
            os.remove(out)
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as zo:
            for root, dirs, files in os.walk(work):
                dirs.sort()
                files.sort()
                for fn in files:
                    full = os.path.join(root, fn)
                    arc = os.path.relpath(full, work).replace(os.sep, "/")
                    zo.write(full, arc, compress_type=zipfile.ZIP_DEFLATED)

        print("[✓] 输出:", out, "(%.1f MB)" % (os.path.getsize(out) / 1024.0 / 1024.0))
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except Exception as e:  # noqa
        print("[x] 失败:", e)
        sys.exit(1)
