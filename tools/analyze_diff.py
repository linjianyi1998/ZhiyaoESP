# -*- coding: utf-8 -*-
"""解析 zy_diff.txt + zy_raw.bin / zy_raw.idx，定位实体结构。"""
import re, struct, sys, collections, math

DIFF = r"C:/Users/linji/Downloads/zy_diff.txt"
RAW = r"C:/Users/linji/Downloads/zy_raw.bin"
IDX = r"C:/Users/linji/Downloads/zy_raw.idx"

# ---- 读镜像索引 ----
regions = []
for line in open(IDX, "r"):
    p = line.split()
    if len(p) != 4:
        continue
    addr = int(p[0], 16); size = int(p[1]); tag = int(p[2]); foff = int(p[3])
    regions.append((addr, size, tag, foff))
regions.sort()
print("regions:", len(regions), "total bytes:", sum(r[1] for r in regions))

rawf = open(RAW, "rb")

def read_base(addr, n):
    lo, hi = 0, len(regions)
    while lo < hi:
        mid = (lo + hi) // 2
        if regions[mid][0] + regions[mid][1] <= addr:
            lo = mid + 1
        else:
            hi = mid
    if lo >= len(regions):
        return None
    a, s, tag, fo = regions[lo]
    if not (a <= addr < a + s):
        return None
    off = addr - a
    if off + n > s:
        n = s - off
    rawf.seek(fo + off)
    return rawf.read(n)

# ---- 解析 diff ----
clusters = []
cur = None
for line in open(DIFF, "r", encoding="utf-8", errors="ignore"):
    line = line.rstrip("\n")
    m = re.match(r"=== cluster #(\d+) addr=0x([0-9a-f]+) win=\[0x([0-9a-f]+),\+0x([0-9a-f]+)\) dwords=(\d+) span=(\d+) score=(-?\d+) volatile=(\d) ===", line)
    if m:
        cur = dict(idx=int(m.group(1)), addr=int(m.group(2), 16), win=int(m.group(3), 16),
                   winlen=int(m.group(4), 16), dwords=int(m.group(5)), span=int(m.group(6)),
                   score=int(m.group(7)), vol=int(m.group(8)), ch=[])
        clusters.append(cur)
        continue
    m = re.match(r"\s+\+0x([0-9a-f]+) base=([0-9a-f]+) cur=([0-9a-f]+)\s+f:([-\d.]+)->([-\d.]+)\s+i:(-?\d+)->(-?\d+)", line)
    if m and cur is not None:
        cur["ch"].append(dict(off=int(m.group(1), 16), base=int(m.group(2), 16), curv=int(m.group(3), 16),
                              fb=float(m.group(4)), fa=float(m.group(5)), ib=int(m.group(6)), ia=int(m.group(7))))

print("clusters parsed:", len(clusters))
print("by dwords:", collections.Counter(c["dwords"] for c in clusters).most_common(8))
print("volatile:", sum(1 for c in clusters if c["vol"]), "/", len(clusters))
print("score hist:", collections.Counter(c["score"] for c in clusters).most_common(12))

def triple(c):
    if len(c["ch"]) < 3:
        return None
    a, b, d = c["ch"][0], c["ch"][1], c["ch"][2]
    if a["off"] + 4 != b["off"] or b["off"] + 4 != d["off"]:
        return None
    return a, b, d

pos = []
for c in clusters:
    t = triple(c)
    if not t:
        continue
    fb = (t[0]["fb"], t[1]["fb"], t[2]["fb"])
    fa = (t[0]["fa"], t[1]["fa"], t[2]["fa"])
    if not all(math.isfinite(v) for v in fb + fa):
        continue
    if max(abs(v) for v in fb + fa) > 200000:
        continue
    d = math.sqrt(sum((fa[i] - fb[i]) ** 2 for i in range(3)))
    if 1.0 <= d <= 200.0:
        pos.append((c["idx"], c["addr"], c["dwords"], c["span"], c["score"], c["vol"], fb, fa, d))

print("\n=== 连续 3 dword 且位移 1~200 的簇 ===", len(pos))
for p in pos[:60]:
    idx, addr, dw, span, score, vol, fb, fa, d = p
    print("  #%-3d 0x%x dw=%d span=%d score=%d vol=%d d=%.3f  (%.3f,%.3f,%.3f)->(%.3f,%.3f,%.3f)" %
          (idx, addr, dw, span, score, vol, d, fb[0], fb[1], fb[2], fa[0], fa[1], fa[2]))

# 地址相近的簇（可能是同一实体/数组）
addrs = sorted(c["addr"] for c in clusters)
print("\n=== 簇地址差直方图（<=0x400）===")
delta = collections.Counter()
for i in range(1, len(addrs)):
    d = addrs[i] - addrs[i - 1]
    if 0 < d <= 0x400:
        delta[d] += 1
for d, n in delta.most_common(20):
    print("   0x%-5x %d" % (d, n))
