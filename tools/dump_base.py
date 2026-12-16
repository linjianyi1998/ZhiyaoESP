# -*- coding: utf-8 -*-
"""从基线镜像 dump 指定地址窗口（带 float/int 注释）。"""
import struct, sys, math

RAW = r"C:/Users/linji/Downloads/zy_raw.bin"
IDX = r"C:/Users/linji/Downloads/zy_raw.idx"
regions = []
for line in open(IDX):
    p = line.split()
    if len(p) == 4:
        regions.append((int(p[0],16), int(p[1]), int(p[2]), int(p[3])))
regions.sort()
rawf = open(RAW, "rb")

def find(addr):
    lo, hi = 0, len(regions)
    while lo < hi:
        mid = (lo+hi)//2
        if regions[mid][0] + regions[mid][1] <= addr: lo = mid+1
        else: hi = mid
    if lo < len(regions) and regions[lo][0] <= addr < regions[lo][0] + regions[lo][1]:
        return regions[lo]
    return None

def dump(addr, before=0x60, after=0x140, show=4):
    r = find(addr)
    if not r:
        print("0x%x not in mirror" % addr); return
    a, s, t, fo = r
    start = max(a, addr - before)
    end = min(a + s, addr + after)
    rawf.seek(fo + (start - a))
    buf = rawf.read(end - start)
    print("=== 0x%x .. 0x%x  (region 0x%x size=0x%x tag=%d) ===" % (start, end, a, s, t))
    for i in range(0, len(buf), 16):
        chunk = buf[i:i+16]
        line = "%012x  " % (start + i)
        for j in range(16):
            line += ("%02x " % chunk[j]) if j < len(chunk) else "   "
        line += " |"
        for c in chunk:
            line += chr(c) if 32 <= c < 127 else "."
        line += "| "
        notes = []
        for j in range(0, len(chunk) - 3, 4):
            f = struct.unpack_from("<f", chunk, j)[0]
            iv = struct.unpack_from("<i", chunk, j)[0]
            if math.isfinite(f) and 0.001 <= abs(f) <= 1e6:
                notes.append("+%02x f=%.3f" % (j, f))
            elif iv != 0 and abs(iv) < 1000000:
                notes.append("+%02x i=%d" % (j, iv))
        line += " | ".join(notes[:show])
        print(line)

if __name__ == "__main__":
    args = sys.argv[1:]
    for i, a in enumerate(args):
        if a.startswith("-b="):
            before = int(a[3:], 16)
        elif a.startswith("-a="):
            after = int(a[3:], 16)
    before = 0x60; after = 0x140
    for a in args:
        if a.startswith("-"):
            if a.startswith("-b="): before = int(a[3:], 16)
            elif a.startswith("-a="): after = int(a[3:], 16)
    for a in args:
        if a.startswith("-"): continue
        dump(int(a, 16), before, after)
