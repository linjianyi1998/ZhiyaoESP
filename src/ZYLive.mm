//
//  ZYLive.mm
//  知遥·王者透视 —— 实时扫描模式 v1.3.0
//  Author: 知遥 (@linjianyi1998)
//
//  结构来源（2026-12-16 真机差分抓取 + 离线分析）：
//    VP 矩阵  : 16 个 float，列主序；x 行模长 = m00(≈1.72)、y 行模长 = m11(≈3.73)、
//               z 行 ≈ m22 * w 行、w 行模长 = 1；四行两两正交。
//    节点数组 : 24 字节元素 { uint64 ptr; int32 type; int32 flag(-1/0); double state(0.0/2.0) }，
//               ptr 指向变换子结构，坐标在 ptr + 0x38（float x,y,z,w=1.0）。
//    相机世界坐标可由 VP 反解（w=0 平面），英雄位于屏幕中心附近。
//

#import "ZYLive.h"
#import "ZYConfig.h"
#import "ZYMemory.h"
#import "ZYSettings.h"
#import "ZYLog.h"

#import <mach/mach.h>
#import <mach/vm_region.h>
#include <vector>
#include <algorithm>
#include <math.h>
#include <string.h>

namespace {

const size_t kChunk = 4 * 1024 * 1024;
const size_t kMaxRegion = 0x40000000ull;
const int kMaxNodes = 2048;
const int kMaxReadsPerTick = 640;

struct LiveRegion {
    uintptr_t addr;
    size_t size;
    uint32_t tag;
};

inline bool IsMallocTag(uint32_t tag) {
    switch (tag) {
        case VM_MEMORY_MALLOC:
        case VM_MEMORY_MALLOC_SMALL:
        case VM_MEMORY_MALLOC_LARGE:
        case VM_MEMORY_MALLOC_HUGE:
        case VM_MEMORY_SBRK:
        case VM_MEMORY_REALLOC:
        case VM_MEMORY_MALLOC_TINY:
        case VM_MEMORY_MALLOC_MEDIUM:
            return true;
        default:
            return false;
    }
}

std::vector<LiveRegion> CollectRegions(bool mallocOnly) {
    std::vector<LiveRegion> out;
    vm_address_t addr = 0;
    natural_t depth = 0;
    for (int guard = 0; guard < 400000; guard++) {
        vm_size_t size = 0;
        vm_region_submap_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
        kern_return_t kr = vm_region_recurse_64(mach_task_self(), &addr, &size, &depth,
                                                (vm_region_recurse_info_t)&info, &count);
        if (kr != KERN_SUCCESS) break;
        if (info.is_submap) { depth++; continue; }
        if (size == 0) { addr += 0x1000; depth = 0; continue; }
        bool r = (info.protection & VM_PROT_READ) != 0;
        bool w = (info.protection & VM_PROT_WRITE) != 0;
        bool x = (info.protection & VM_PROT_EXECUTE) != 0;
        uint32_t tag = (uint32_t)info.user_tag;
        if (r && w && !x && size <= kMaxRegion) {
            if (!mallocOnly || IsMallocTag(tag)) {
                LiveRegion rg;
                rg.addr = (uintptr_t)addr;
                rg.size = (size_t)size;
                rg.tag = tag;
                out.push_back(rg);
            }
        }
        addr += size;
        depth = 0;
    }
    return out;
}

inline float Dot3(const float *a, const float *b) {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

inline float Norm3(const float *a) {
    return sqrtf(Dot3(a, a));
}

// VP 矩阵结构校验（列主序 16 float）
bool LooksLikeVP(const float *m) {
    for (int i = 0; i < 16; i++) {
        if (!isfinite(m[i]) || fabsf(m[i]) > 1.0e6f) return false;
    }
    const float *xr = m + 0;   // (m0, m4, m8)
    const float *yr = m + 1;
    const float *zr = m + 2;
    const float *wr = m + 3;
    float x[3] = {m[0], m[4], m[8]};
    float y[3] = {m[1], m[5], m[9]};
    float z[3] = {m[2], m[6], m[10]};
    float w[3] = {m[3], m[7], m[11]};
    (void)xr; (void)yr; (void)zr; (void)wr;

    float nw = Norm3(w);
    float nz = Norm3(z);
    float nx = Norm3(x);
    float ny = Norm3(y);
    if (fabsf(nw - 1.0f) > 0.02f) return false;
    if (fabsf(nz - 1.0f) > 0.08f) return false;
    if (nx < 0.8f || nx > 4.0f) return false;
    if (ny < 1.5f || ny > 8.0f) return false;
    if (fabsf(Dot3(x, w)) > 0.02f) return false;
    if (fabsf(Dot3(y, w)) > 0.02f) return false;
    if (fabsf(Dot3(x, y)) > 0.02f * nx * ny) return false;
    // z 行 ≈ k * w 行（k ≈ m22）
    float k = nz / nw;
    for (int i = 0; i < 3; i++) {
        if (fabsf(z[i] - k * w[i]) > 0.02f) return false;
    }
    return true;
}

// 节点数组元素校验
inline bool NodeElementOk(const uint8_t *e) {
    uint64_t ptr;
    int32_t flag;
    double state;
    memcpy(&ptr, e, 8);
    memcpy(&flag, e + 12, 4);
    memcpy(&state, e + 16, 8);
    if (ptr < 0x100000000ull || ptr > 0x300000000ull) return false;
    if (flag != -1 && flag != 0) return false;
    if (!(state == 0.0 || fabs(state - 2.0) < 1e-6)) return false;
    return true;
}

// 校验候选节点数组：统计连续元素与可读坐标
bool LooksLikeNodeArray(uintptr_t base, int *outCount) {
    uint8_t e[24];
    int count = 0;
    int withPos = 0;
    for (int i = 0; i < kMaxNodes; i++) {
        if (!ZYMem::readBytes(base + (uintptr_t)i * 24, e, sizeof(e))) break;
        if (!NodeElementOk(e)) break;
        count++;
        uint64_t ptr;
        memcpy(&ptr, e, 8);
        float p[4];
        if (ZYMem::readBytes((uintptr_t)ptr + 0x38, p, sizeof(p))) {
            if (isfinite(p[0]) && isfinite(p[1]) && isfinite(p[2]) && p[3] == 1.0f) withPos++;
        }
        if (i >= 63 && withPos >= 8) break;   // 足够确认
    }
    if (outCount) *outCount = count;
    return count >= 24 && withPos >= 8;
}

} // namespace

@implementation ZYLive {
    dispatch_queue_t _q;
    CFAbsoluteTime _lastScan;
    BOOL _scanning;
}

+ (instancetype)shared {
    static ZYLive *ins;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ins = [[ZYLive alloc] init];
    });
    return ins;
}

- (instancetype)init {
    if ((self = [super init])) {
        _vpAddr = 0;
        _nodeAddr = 0;
        _nodeCount = 0;
        _scanAttempts = 0;
        _lastScanMs = 0;
        _lastNodeValid = 0;
        _lastScan = 0;
        _scanning = NO;
        _q = dispatch_queue_create("com.zhiyao.esp.live", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (BOOL)resolveIfNeeded {
    if (_vpAddr && _nodeAddr) return YES;
    if (_scanning) return NO;

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - _lastScan < 8.0) return NO;   // 8 秒节流
    _lastScan = now;

    // 扫描放到后台队列，避免卡住采样线程
    if (_scanning) return NO;
    _scanning = YES;
    dispatch_async(_q, ^{
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        [self doScan];
        self->_lastScanMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0;
        self->_scanAttempts++;
        self->_scanning = NO;
        ZYBootMark("live: scan done attempts=%d vp=0x%llx node=0x%llx count=%d cost=%.0fms",
                   self->_scanAttempts,
                   (unsigned long long)self->_vpAddr,
                   (unsigned long long)self->_nodeAddr,
                   self->_nodeCount, self->_lastScanMs);
    });
    return NO;
}

- (void)doScan {
    uintptr_t vp = 0;
    uintptr_t node = 0;
    int nodeCount = 0;

    for (int pass = 0; pass < 2 && (!vp || !node); pass++) {
        bool mallocOnly = (pass == 0);
        std::vector<LiveRegion> regions = CollectRegions(mallocOnly);
        std::vector<uint8_t> buf(kChunk + 128);

        for (size_t r = 0; r < regions.size(); r++) {
            const LiveRegion &rg = regions[r];
            size_t done = 0;
            int guard = 0;
            while (done < rg.size && guard++ < 100000) {
                size_t want = std::min(kChunk, rg.size - done);
                if (!ZYMem::readBytes(rg.addr + done, buf.data(), want)) {
                    done += 0x10000;   // 该段不可读，跳过 64KB 继续
                    if (done >= rg.size) break;
                    continue;
                }

                // VP：按 4 字节步长找 w 行模长≈1 的块
                if (!vp) {
                    for (size_t off = 0; off + 64 <= want; off += 4) {
                        const float *p = (const float *)(buf.data() + off);
                        float s = p[3] * p[3] + p[7] * p[7] + p[11] * p[11];
                        if (s < 0.9f || s > 1.1f) continue;
                        if (LooksLikeVP(p)) {
                            vp = rg.addr + done + off;
                            break;
                        }
                    }
                }

                // 节点数组：元素首 8 字节是堆指针
                if (!node) {
                    for (size_t off = 0; off + 24 <= want; off += 4) {
                        const uint8_t *e = buf.data() + off;
                        if (e[5] != 0 || e[6] != 0 || e[7] != 0) continue;
                        if (e[4] < 1 || e[4] > 3) continue;
                        if (!NodeElementOk(e)) continue;
                        uintptr_t cand = rg.addr + done + off;
                        int cnt = 0;
                        if (LooksLikeNodeArray(cand, &cnt)) {
                            node = cand;
                            nodeCount = cnt;
                            break;
                        }
                    }
                }

                if (vp && node) break;
                done += want;
            }
            if (vp && node) break;
        }
    }

    if (vp) _vpAddr = vp;
    if (node) {
        _nodeAddr = node;
        _nodeCount = nodeCount;
    }
}

- (void)sample:(ZYSnapshot *)snap screen:(CGSize)screen {
    if (!_vpAddr || !_nodeAddr) {
        [self resolveIfNeeded];
        snap->ok = NO;
        snap->live = YES;
        return;
    }

    float m[16];
    if (!ZYMem::readBytes(_vpAddr, m, sizeof(m)) || !LooksLikeVP(m)) {
        _vpAddr = 0;   // 矩阵失效，下一轮重扫
        snap->ok = NO;
        snap->live = YES;
        return;
    }

    int count = _nodeCount;
    if (count <= 0 || count > kMaxNodes) count = kMaxNodes;
    std::vector<uint8_t> arr((size_t)count * 24);
    if (!ZYMem::readBytes(_nodeAddr, arr.data(), arr.size())) {
        _nodeAddr = 0;
        snap->ok = NO;
        snap->live = YES;
        return;
    }

    bool rowMajor = gZYOff.matrixRowMajor != 0;
    bool flipY = gZYOff.flipY != 0;
    float eh = gZYOff.entityHeight > 0.2f ? gZYOff.entityHeight : 1.75f;
    float sw = (float)screen.width;
    float sh = (float)screen.height;
    bool nodeAll = (gZYOff.espNodeAll != 0);

    int reads = 0;
    int valid = 0;
    std::vector<ZYEntity> ents;
    ents.reserve(128);

    for (int i = 0; i < count && reads < kMaxReadsPerTick; i++) {
        const uint8_t *e = arr.data() + (size_t)i * 24;
        uint64_t ptr;
        double state;
        memcpy(&ptr, e, 8);
        memcpy(&state, e + 16, 8);
        if (ptr < 0x100000000ull || ptr > 0x300000000ull) continue;
        if (!nodeAll && fabs(state - 2.0) > 1e-6) continue;   // 默认只取 state==2.0 的活动节点

        float p[4];
        if (!ZYMem::readBytes((uintptr_t)ptr + 0x38, p, sizeof(p))) continue;
        reads++;
        if (!isfinite(p[0]) || !isfinite(p[1]) || !isfinite(p[2])) continue;
        if (p[3] != 1.0f) continue;
        if (fabsf(p[0]) < 1e-4f && fabsf(p[1]) < 1e-4f && fabsf(p[2]) < 1e-4f) continue;
        if (fabsf(p[0]) > 600.0f || fabsf(p[2]) > 600.0f || fabsf(p[1]) > 200.0f) continue;
        valid++;

        ZYVec3 wp = {p[0], p[1], p[2]};
        float cx, cy, cw;
        if (!rowMajor) {
            cx = m[0] * wp.x + m[4] * wp.y + m[8] * wp.z + m[12];
            cy = m[1] * wp.x + m[5] * wp.y + m[9] * wp.z + m[13];
            cw = m[3] * wp.x + m[7] * wp.y + m[11] * wp.z + m[15];
        } else {
            cx = m[0] * wp.x + m[1] * wp.y + m[2] * wp.z + m[3];
            cy = m[4] * wp.x + m[5] * wp.y + m[6] * wp.z + m[7];
            cw = m[12] * wp.x + m[13] * wp.y + m[14] * wp.z + m[15];
        }
        if (!isfinite(cx) || !isfinite(cy) || !isfinite(cw) || cw <= 0.01f) continue;

        float nx = cx / cw;
        float ny = cy / cw;
        if (fabsf(nx) > 1.35f || fabsf(ny) > 1.35f) continue;

        // 头顶：世界坐标 + 身高
        ZYVec3 top = {wp.x, wp.y + eh, wp.z};
        float hx, hy, hw;
        if (!rowMajor) {
            hx = m[0] * top.x + m[4] * top.y + m[8] * top.z + m[12];
            hy = m[1] * top.x + m[5] * top.y + m[9] * top.z + m[13];
            hw = m[3] * top.x + m[7] * top.y + m[11] * top.z + m[15];
        } else {
            hx = m[0] * top.x + m[1] * top.y + m[2] * top.z + m[3];
            hy = m[4] * top.x + m[5] * top.y + m[6] * top.z + m[7];
            hw = m[12] * top.x + m[13] * top.y + m[14] * top.z + m[15];
        }
        if (!isfinite(hy) || !isfinite(hw) || hw <= 0.01f) continue;
        float nyHead = hy / hw;

        if (flipY) { ny = -ny; nyHead = -nyHead; }

        float sx = (nx * 0.5f + 0.5f) * sw;
        float feetY = (1.0f - (ny * 0.5f + 0.5f)) * sh;
        float headY = (1.0f - (nyHead * 0.5f + 0.5f)) * sh;
        float h = feetY - headY;
        if (h < 2.0f || h > sh * 1.6f) continue;
        float w = h * 0.55f;

        ZYEntity en;
        en.pos = wp;
        en.hp = 0;
        en.hpMax = 0;
        en.team = -1;
        en.heroId = 0;
        en.dist = cw;
        en.feet = CGPointMake(sx, feetY);
        en.head = CGPointMake(sx, headY);
        en.rect = CGRectMake(sx - w * 0.5f, headY, w, h);
        en.onScreen = YES;
        en.isLocal = NO;
        ents.push_back(en);
    }

    // 去重：同一单位常有多个变换节点，屏幕位置相近的只保留一个
    std::vector<ZYEntity> uniq;
    uniq.reserve(ents.size());
    for (size_t i = 0; i < ents.size(); i++) {
        bool dup = false;
        for (size_t j = 0; j < uniq.size(); j++) {
            if (fabsf(ents[i].feet.x - uniq[j].feet.x) < 3.0f &&
                fabsf(ents[i].feet.y - uniq[j].feet.y) < 3.0f) {
                dup = true;
                break;
            }
        }
        if (!dup) uniq.push_back(ents[i]);
    }

    // 离屏幕中心最近的视为本地英雄
    float bestD = 1e9f;
    int bestI = -1;
    for (size_t i = 0; i < uniq.size(); i++) {
        float dx = uniq[i].feet.x - sw * 0.5f;
        float dy = uniq[i].feet.y - sh * 0.5f;
        float d = dx * dx + dy * dy;
        if (d < bestD) { bestD = d; bestI = (int)i; }
    }
    if (bestI >= 0 && bestD < (sw * 0.25f) * (sw * 0.25f)) {
        uniq[bestI].isLocal = YES;
    }

    snap->entities = uniq;
    snap->localTeam = -1;
    snap->ok = YES;
    snap->live = YES;
    _lastNodeValid = valid;
}

@end
