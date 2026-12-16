# -*- coding: utf-8 -*-
"""在基线镜像里搜索某个坐标三元组的所有副本，并 dump 周围结构。"""
import struct, sys, collections, math

RAW = r"C:/Users/linji/Downloads/zy_raw.bin"
IDX = r"C:/Users/linji/Downloads/zy_raw.idx"

regions = []
for line in open(IDX):
    p = line.split()
    if len(p) == 4:
        regions.append((int(p[0], 16), int(p[1]), int(p[2]), int(p[3])))
regions.sort()
foff2addr = []
for a, s, t, fo in regions:
    foff2addr.append((fo, fo + s, a))
foff2addr.sort()

def f2a(off):
    lo, hi = 0, len(foff2addr)
    while lo < hi:
        mid = (lo + hi) // 2
        if foff2addr[mid][1] <= off:
            lo = mid + 1
        else:
            hi = mid
    if lo < len(foff2addr) and foff2addr[lo][0] <= off < foff2addr[lo][1]:
        return foff2addr[lo][2] + (off - foff2addr[lo][0])
    return None

data = open(RAW, "rb").read()
print("raw size", len(data))

def f2b(v):
    return struct.pack("<f", v)

targets = [(15.4620, 8.9057, -32.9853), (7.6880, 4.8401, -28.4699)]
for tv in targets:
    pat = f2b(tv[0]) + f2b(tv[1]) + f2b(tv[2])
    hits = []
    start = 0
    while True:
        i = data.find(pat, start)
        if i < 0:
            break
        hits.append(i)
        start = i + 1
    print("pattern (%.4f,%.4f,%.4f) hits=%d" % (tv[0], tv[1], tv[2], len(hits)))
    for i in hits[:20]:
        a = f2a(i)
        print("   fileoff=0x%x addr=%s" % (i, ("0x%x" % a) if a else "?"))

def dump(addr, before=0x80, after=0x100):
    lo, hi = 0, len(regions)
    while lo < hi:
        mid = (lo + hi) // 2
        if regions[mid][0] + regions[mid][1] <= addr:
            lo = mid + 1
        else:
            hi = mid
    if lo >= len(regions) or not (regions[lo][0] <= addr < regions[lo][0] + regions[lo][1]):
        print("addr 0x%x not in mirror" % addr)
        return
    a, s, t, fo = regions[lo]
    start = max(a, addr - before)
    end = min(a + s, addr + after)
    rawf = open(RAW, "rb")
    rawf.seek(fo + (start - a))
    buf = rawf.read(end - start)
    rawf.close()
    print("--- dump 0x%x .. 0x%x (region tag=%d) ---" % (start, end, t))
    for i in range(0, len(buf), 16):
        line = "%012x  " % (start + i)
        chunk = buf[i:i + 16]
        for j in range(16):
            line += ("%02x " % chunk[j]) if j < len(chunk) else "   "
        line += " |"
        for c in chunk:
            line += chr(c) if 32 <= c < 127 else "."
        line += "|"
        # float/int 注释
        notes = []
        for j in range(0, len(chunk) - 3, 4):
            f = struct.unpack_from("<f", chunk, j)[0]
            iv = struct.unpack_from("<i", chunk, j)[0]
            if math.isfinite(f) and (abs(f) >= 0.001 and abs(f) <= 1e6):
                notes.append("+%02x:f=%.3f" % (j, f))
            elif iv != 0 and abs(iv) < 100000:
                notes.append("+%02x:i=%d" % (j, iv))
        if notes:
            line += "  " + " ".join(notes[:4])
        print(line)

if len(sys.argv) > 1:
    for a in sys.argv[1:]:
        dump(int(a, 16))
