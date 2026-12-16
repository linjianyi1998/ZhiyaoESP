# -*- coding: utf-8 -*-
"""离线分析 zy_base.bin（站立采样基线），寻找实体数组/结构体特征。

记录格式（v1.1.5）：<Qfff> = addr(u64) + x,y,z(float32)  每条 24 字节
"""
import struct
import sys
import array
import collections
import math

PATH = sys.argv[1] if len(sys.argv) > 1 else r"C:\Users\linji\Downloads\Telegram Desktop\zy_base.bin"

data = open(PATH, "rb").read()
n = len(data) // 24
print("file bytes=%d records=%d" % (len(data), n))

addrs = array.array("Q")
vals = array.array("f")
UNPACK = struct.Struct("<Qfff").unpack_from
for i in range(n):
    addr, x, y, z = UNPACK(data, i * 24)
    addrs.append(addr)
    vals.append(x)
    vals.append(y)
    vals.append(z)
del data

print("addr range: 0x%x .. 0x%x" % (addrs[0], addrs[-1]))


def mag_bucket(v):
    a = abs(v)
    if a == 0.0:
        return "0"
    if a < 1e-30:
        return "denorm"
    if a < 1e-6:
        return "<1e-6"
    if a < 1e-3:
        return "<1e-3"
    if a < 1:
        return "<1"
    if a < 10:
        return "<10"
    if a < 100:
        return "<100"
    if a < 1000:
        return "<1000"
    if a < 20000:
        return "<20000"
    if a < 200000:
        return "<2e5"
    if a < 2e6:
        return "<2e6"
    return ">=2e6"


buckets = collections.Counter()
for i in range(n):
    buckets[mag_bucket(vals[3 * i])] += 1
print("x magnitude histogram:", dict(buckets))


def plausible(x, y, z):
    for v in (x, y, z):
        a = abs(v)
        if a != 0.0 and (a < 1e-4 or a > 2e6):
            return False
    return True


idx = [i for i in range(n) if plausible(vals[3 * i], vals[3 * i + 1], vals[3 * i + 2])]
print("plausible triples:", len(idx))

# 位置型：x,z 落在地图坐标量级，y 为高度
pos = []
for i in idx:
    x, y, z = vals[3 * i], vals[3 * i + 1], vals[3 * i + 2]
    if 0.5 <= abs(x) <= 200000 and 0.5 <= abs(z) <= 200000 and abs(y) <= 5000:
        if abs(x - z) > 1e-3:
            pos.append(i)
print("position-like triples:", len(pos))

# 值分布抽样
sample = pos[:200000: max(1, len(pos) // 20)]
print("sample positions:")
for i in sample[:20]:
    print("   0x%x  (%.3f, %.3f, %.3f)" % (addrs[i], vals[3 * i], vals[3 * i + 1], vals[3 * i + 2]))

# 相邻候选地址差直方图（只看 plausible 集合）
pa = [addrs[i] for i in idx]
delta = collections.Counter()
for k in range(1, len(pa)):
    d = pa[k] - pa[k - 1]
    if 0 < d <= 0x2000:
        delta[d] += 1
print("top address deltas (plausible set):")
for d, c in delta.most_common(30):
    print("   0x%-6x  %d" % (d, c))

# 步长游程：在 plausible 集合里找等差地址串
amap = {}
for i in idx:
    amap[addrs[i]] = i

strides = [d for d, c in delta.most_common(24) if d >= 0x10]
runs = []
for S in strides:
    seen = set()
    for a in pa:
        if a in seen:
            continue
        if (a - S) in amap:
            continue  # 只从游程起点开始
        cnt = 1
        cur = a
        while (cur + S) in amap:
            cur += S
            cnt += 1
            seen.add(cur)
        if cnt >= 4:
            runs.append((cnt, S, a))
runs.sort(reverse=True)
print("stride runs (count>=4):", len(runs))
for cnt, S, base in runs[:25]:
    print("  stride=0x%x count=%d base=0x%x" % (S, cnt, base))
    for k in range(min(cnt, 6)):
        i = amap[base + k * S]
        print("      +0x%03x 0x%x  (%.3f, %.3f, %.3f)" % (k * S, addrs[i], vals[3 * i], vals[3 * i + 1], vals[3 * i + 2]))
