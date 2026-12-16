#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
check_ipa_encrypt.py —— 检查 IPA 里主程序/框架的 FairPlay 加密状态（cryptid）

背景:
    App Store 导出的原版 IPA 是加密的（LC_ENCRYPTION_INFO_64.cryptid = 1）。
    用巨魔/TrollStore、轻松签、注入器注入 dylib 之前，必须先把 IPA 解密（破壳，cryptid = 0），
    否则重签名后系统无法解密代码页，会在启动画面/Logo 之后直接闪退。

用法:
    python3 scripts/check_ipa_encrypt.py 王者荣耀.ipa

输出示例:
    [exe ] Payload/sgame.app/sgame                       arm64  cryptid=1  ENCRYPTED  <-- 不能直接注入
    结论: 存在未解密二进制，请先使用解密(破壳)后的 IPA 再注入 dylib
"""

import argparse
import os
import plistlib
import struct
import sys
import zipfile

LC_ENCRYPTION_INFO = 0x21
LC_ENCRYPTION_INFO_64 = 0x2C
FAT_MAGIC = 0xCAFEBABE
FAT_CIGAM = 0xBEBAFECA
FAT_MAGIC_64 = 0xCAFEBABF
FAT_CIGAM_64 = 0xBFBAFECA
MH_MAGIC_64 = 0xFEEDFACF


def parse_slices(data):
    """返回 [(arch_name, cputype, cryptid, cryptoff, cryptsize)]"""
    out = []
    if len(data) < 32:
        return out
    be_magic = struct.unpack_from(">I", data, 0)[0]
    slices = []
    if be_magic in (FAT_MAGIC, FAT_CIGAM):
        n = struct.unpack_from(">I", data, 4)[0]
        for i in range(min(n, 16)):
            cputype, cpusub, off, size, align = struct.unpack_from(">IIIII", data, 8 + i * 20)
            slices.append((off, size, cputype))
    else:
        le_magic = struct.unpack_from("<I", data, 0)[0]
        if le_magic == MH_MAGIC_64:
            slices.append((0, len(data), struct.unpack_from("<I", data, 4)[0]))
        else:
            return out

    for off, size, cputype in slices:
        if off + 32 > len(data):
            continue
        magic = struct.unpack_from("<I", data, off)[0]
        if magic != MH_MAGIC_64:
            continue
        cputype, cpusub, filetype, ncmds, sizeofcmds, flags, res = struct.unpack_from("<IIIIIII", data, off + 4)
        p = off + 32
        end = min(len(data), off + 32 + sizeofcmds)
        cryptid = 0
        coff = 0
        csize = 0
        for _ in range(ncmds):
            if p + 8 > end:
                break
            cmd, cmdsz = struct.unpack_from("<II", data, p)
            if cmdsz < 8 or p + cmdsz > len(data):
                break
            if cmd == LC_ENCRYPTION_INFO_64 and p + 20 <= len(data):
                coff, csize, cryptid = struct.unpack_from("<III", data, p + 8)
            elif cmd == LC_ENCRYPTION_INFO and p + 20 <= len(data) and not cryptid:
                coff, csize, cryptid = struct.unpack_from("<III", data, p + 8)
            p += cmdsz
        if cputype == 0x0100000C:
            arch = "arm64e" if (cpusub & 0x00FFFFFF) == 2 else "arm64"
        elif cputype == 0x01000007:
            arch = "x86_64"
        elif cputype == 0x0200000C:
            arch = "arm64_32"
        else:
            arch = hex(cputype)
        out.append((arch, cputype, cryptid, coff, csize))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ipa")
    args = ap.parse_args()
    if not os.path.isfile(args.ipa):
        raise SystemExit("找不到文件: " + args.ipa)

    with zipfile.ZipFile(args.ipa) as z:
        names = z.namelist()
        apps = [n for n in names if n.startswith("Payload/") and ".app/" in n and n.count("/") == 2]
        app_dirs = sorted({n.split("/")[1] for n in names if n.startswith("Payload/") and n.split("/")[1].endswith(".app")})
        if not app_dirs:
            raise SystemExit("IPA 内没有 Payload/*.app")
        app_dir = app_dirs[0]
        info_name = "Payload/%s/Info.plist" % app_dir
        exe_name = None
        if info_name in names:
            try:
                info = plistlib.loads(z.read(info_name))
                exe_name = info.get("CFBundleExecutable")
            except Exception:
                pass
        targets = []
        if exe_name:
            targets.append(("exe", "Payload/%s/%s" % (app_dir, exe_name)))
        for n in names:
            if not n.startswith("Payload/%s/" % app_dir):
                continue
            rest = n[len("Payload/%s/" % app_dir):]
            if rest.startswith("Frameworks/") and rest.count("/") == 2:
                targets.append(("fw ", n))
            elif rest.startswith("PlugIns/") and rest.count("/") == 2 and not rest.endswith("/"):
                targets.append(("ext", n))
            elif rest.count("/") == 0 and rest.endswith(".dylib"):
                targets.append(("lib", n))
        # 去重
        seen = set()
        uniq = []
        for tag, n in targets:
            if n in seen or n not in names:
                continue
            seen.add(n)
            uniq.append((tag, n))

        if not uniq:
            raise SystemExit("未在 IPA 内找到可执行文件")

        encrypted_any = False
        for tag, n in uniq:
            data = z.read(n)
            slices = parse_slices(data)
            if not slices:
                print("[%s] %s  (不是 64 位 Mach-O，跳过)" % (tag, n))
                continue
            cryptids = [s[2] for s in slices]
            if any(c != 0 for c in cryptids):
                encrypted_any = True
            desc = "  ".join("%s cryptid=%d%s" % (s[0], s[2], ("  cryptoff=0x%x size=0x%x" % (s[3], s[4])) if s[2] else "")
                             for s in slices)
            flag = "  <-- 已加密" if any(c != 0 for c in cryptids) else ""
            print("[%s] %-52s %s%s" % (tag, n, desc, flag))

    print("-" * 72)
    if encrypted_any:
        print("结论: 存在 cryptid=1 的加密二进制 → 直接注入/重签后会在启动画面后退闪退。")
        print("      请换用已解密(破壳, cryptid=0)的同一版本 IPA，再注入 ZhiyaoESP.dylib。")
        sys.exit(1)
    else:
        print("结论: 全部可执行文件均已解密 (cryptid=0)，可以安全注入 dylib。")


if __name__ == "__main__":
    main()
