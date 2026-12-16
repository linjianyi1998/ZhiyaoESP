//
//  ZYLive.mm
//  知遥·王者透视 —— 实时扫描模式 v1.3.1
//  Author: 知遥 (@linjianyi1998)
//
//  结构来源（2026-12-16 真机差分抓取 + 离线分析）：
//    VP 矩阵  : 16 个 float，列主序；x 行模长 = m00(≈1.72)、y 行模长 = m11(≈3.73)、
//               z 行 ≈ m22 * w 行、w 行模长 = 1；四行两两正交。
//    节点数组 : 24 字节元素 { uint64 ptr; int32 type; int32 flag(-1/0); double state(0.0/2.0) }，
//               ptr 指向变换子结构，坐标在 ptr + 0x38（float x,y,z,w=1.0）。
//    相机世界坐标可由 VP 反解（w=0 平面），英雄位于屏幕中心附近。
//
//  v1.3.1 改动：
//    1. 不再「先找到先采用」：收集全部 VP / 节点数组候选，交叉验证
//       （用 VP 投影节点坐标，落在屏幕内的数量作为得分），挑最佳配对；
//    2. 配对选定后延迟 25ms 复查 VP 与节点坐标仍在屏内（过滤临时缓冲/瞬时矩阵）；
//    3. 单帧校验失败不再立刻清零地址（可能在读矩阵时撞上游戏写入的中间态），
//       连续多次失败才重新扫描；
//    4. zy_boot.log 新增诊断：扫描候选数/命中数、采样失败原因、周期统计。
//

#import "ZYLive.h"
#import "ZYConfig.h"
#import "ZYMemory.h"
#import "ZYSettings.h"
#import "ZYLog.h"

#import <mach/mach.h>
#import <mach/vm_region.h>
#include <vector>
#include <array>
#include <algorithm>
#include <math.h>
#include <string.h>
#include <unistd.h>

namespace {

const size_t kChunk = 4 * 1024 * 1024;
const size_t kMaxRegion = 0x40000000ull;
const int kMaxNodes = 2048;
const int kMaxReadsPerTick = 640;
const int kMaxVpCands = 24;
const int kMaxNodeCands = 64;
const int kVerifyNodes = 96;

struct LiveRegion {
    uintptr_t addr;
    size_t size;
    uint32_t tag;
};

struct VpCand {
    uintptr_t addr;
};

struct NodeCand {
    uintptr_t addr;
    int count;
    int posValid;
};

struct NodeEval {
    uintptr_t addr;
    int count;
    int posValid;
    int state2;
    std::vector<std::array<float, 3> > pts;
};

struct PairChoice {
    int vi;
    int ni;
    int on;
    int score;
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
    float x[3] = {m[0], m[4], m[8]};
    float y[3] = {m[1], m[5], m[9]};
    float z[3] = {m[2], m[6], m[10]};
    float w[3] = {m[3], m[7], m[11]};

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

inline bool IsActiveState(double state) {
    return state > 1.999999 && state < 2.000001;
}

// 节点数组元素校验（内存字节）
inline bool NodeElementOk(const uint8_t *e) {
    uint64_t ptr;
    int32_t flag;
    double state;
    memcpy(&ptr, e, 8);
    memcpy(&flag, e + 12, 4);
    memcpy(&state, e + 16, 8);
    if (ptr < 0x100000000ull || ptr > 0x300000000ull) return false;
    if (flag != -1 && flag != 0) return false;
    if (!(state == 0.0 || IsActiveState(state))) return false;
    return true;
}

// 读取一个节点元素
bool ReadNodeElement(uintptr_t addr, uint64_t *outPtr, double *outState) {
    uint8_t e[24];
    if (!ZYMem::readBytes(addr, e, sizeof(e))) return false;
    uint64_t ptr;
    int32_t flag;
    double state;
    memcpy(&ptr, e, 8);
    memcpy(&flag, e + 12, 4);
    memcpy(&state, e + 16, 8);
    if (ptr < 0x100000000ull || ptr > 0x300000000ull) return false;
    if (flag != -1 && flag != 0) return false;
    if (!(state == 0.0 || IsActiveState(state))) return false;
    *outPtr = ptr;
    *outState = state;
    return true;
}

// 统计连续合法元素个数（上限 kMaxNodes）；outPos 为前 192 个元素里 ptr+0x38 有合法 w==1.0 坐标的个数
int CountNodeArray(uintptr_t base, int *outPos) {
    int count = 0;
    int withPos = 0;
    for (int i = 0; i < kMaxNodes; i++) {
        uint64_t ptr = 0;
        double state = 0;
        if (!ReadNodeElement(base + (uintptr_t)i * 24, &ptr, &state)) break;
        count++;
        if (i < 192) {
            float p[4];
            if (ZYMem::readBytes((uintptr_t)ptr + 0x38, p, sizeof(p)) &&
                isfinite(p[0]) && isfinite(p[1]) && isfinite(p[2]) && p[3] == 1.0f) {
                withPos++;
            }
        }
    }
    if (outPos) *outPos = withPos;
    return count;
}

// 世界坐标 → 是否落在屏幕内（NDC），outW 返回裁剪 w（≈相机深度）
int ProjectOnScreen(const float *m, float x, float y, float z, float *outW) {
    float cx = m[0] * x + m[4] * y + m[8] * z + m[12];
    float cy = m[1] * x + m[5] * y + m[9] * z + m[13];
    float cw = m[3] * x + m[7] * y + m[11] * z + m[15];
    if (!isfinite(cx) || !isfinite(cy) || !isfinite(cw)) return 0;
    if (cw <= 0.05f) return 0;
    float nx = cx / cw;
    float ny = cy / cw;
    if (!isfinite(nx) || !isfinite(ny)) return 0;
    if (fabsf(nx) > 1.15f || fabsf(ny) > 1.15f) return 0;
    if (outW) *outW = cw;
    return 1;
}

// 预读一个节点候选里活动(state==2)节点的世界坐标（缓存，供多个 VP 候选快速比对）
void PrepareNodeEval(const NodeCand &nc, NodeEval *ev) {
    ev->addr = nc.addr;
    ev->count = nc.count;
    ev->posValid = nc.posValid;
    ev->state2 = 0;
    ev->pts.clear();
    int n = nc.count < kVerifyNodes ? nc.count : kVerifyNodes;
    for (int i = 0; i < n; i++) {
        uint64_t ptr = 0;
        double state = 0;
        if (!ReadNodeElement(nc.addr + (uintptr_t)i * 24, &ptr, &state)) break;
        if (!IsActiveState(state)) continue;
        ev->state2++;
        float p[4];
        if (!ZYMem::readBytes((uintptr_t)ptr + 0x38, p, sizeof(p))) continue;
        if (!isfinite(p[0]) || !isfinite(p[1]) || !isfinite(p[2]) || p[3] != 1.0f) continue;
        if (fabsf(p[0]) > 600.0f || fabsf(p[2]) > 600.0f || fabsf(p[1]) > 200.0f) continue;
        std::array<float, 3> pt;
        pt[0] = p[0];
        pt[1] = p[1];
        pt[2] = p[2];
        ev->pts.push_back(pt);
    }
}

int CountOnScreenPts(const float *m, const std::vector<std::array<float, 3> > &pts) {
    int on = 0;
    for (size_t i = 0; i < pts.size(); i++) {
        if (ProjectOnScreen(m, pts[i][0], pts[i][1], pts[i][2], NULL)) on++;
    }
    return on;
}


static void CollectPass(bool mallocOnly, std::vector<VpCand> *vps, std::vector<NodeCand> *nodes) {
    std::vector<LiveRegion> regions = CollectRegions(mallocOnly);
    std::vector<uint8_t> buf(kChunk + 128);

    for (size_t r = 0; r < regions.size(); r++) {
        if ((int)vps->size() >= kMaxVpCands && (int)nodes->size() >= kMaxNodeCands) break;
        const LiveRegion &rg = regions[r];
        size_t done = 0;
        int guard = 0;
        while (done < rg.size && guard++ < 100000) {
            size_t want = std::min(kChunk, rg.size - done);
            if (!ZYMem::readBytes(rg.addr + done, buf.data(), want)) {
                done += 0x10000;   // 该段不可读，跳过 64KB 继续
                continue;
            }
            uintptr_t baseAddr = rg.addr + done;

            // ---- VP 矩阵候选 ----
            if ((int)vps->size() < kMaxVpCands) {
                for (size_t off = 0; off + 64 <= want; off += 4) {
                    const float *p = (const float *)(buf.data() + off);
                    float s = p[3] * p[3] + p[7] * p[7] + p[11] * p[11];
                    if (s < 0.9f || s > 1.1f) continue;
                    if (LooksLikeVP(p)) {
                        uintptr_t a = baseAddr + off;
                        bool dup = false;
                        for (size_t k = 0; k < vps->size(); k++) {
                            if ((*vps)[k].addr == a) { dup = true; break; }
                        }
                        if (!dup) {
                            VpCand vc;
                            vc.addr = a;
                            vps->push_back(vc);
                        }
                        if ((int)vps->size() >= kMaxVpCands) break;
                        off += 60;
                    }
                }
            }

            // ---- 节点数组候选 ----
            if ((int)nodes->size() < kMaxNodeCands) {
                size_t off = 0;
                while (off + 24 <= want && (int)nodes->size() < kMaxNodeCands) {
                    const uint8_t *e = buf.data() + off;
                    if (e[5] != 0 || e[6] != 0 || e[7] != 0 || e[4] < 1 || e[4] > 3) {
                        off += 4;
                        continue;
                    }
                    if (!NodeElementOk(e)) {
                        off += 4;
                        continue;
                    }
                    uintptr_t cand = baseAddr + off;
                    int posValid = 0;
                    int cnt = CountNodeArray(cand, &posValid);
                    if (cnt >= 24 && posValid >= 8) {
                        bool dup = false;
                        for (size_t k = 0; k < nodes->size(); k++) {
                            if ((*nodes)[k].addr == cand) { dup = true; break; }
                        }
                        if (!dup) {
                            NodeCand nc;
                            nc.addr = cand;
                            nc.count = cnt;
                            nc.posValid = posValid;
                            nodes->push_back(nc);
                        }
                        size_t skip = (size_t)cnt * 24;
                        off += (skip > 4 ? skip : 4);
                    } else {
                        off += 4;
                    }
                }
            }

            done += want;
        }
    }
}

// 对候选做「VP × 节点数组」配对打分：把活动节点坐标投影到屏幕，落屏数越多越可信
static std::vector<PairChoice> RankPairs(const std::vector<VpCand> *vps, const std::vector<NodeEval> *evals) {
    std::vector<PairChoice> out;
    float mats[kMaxVpCands][16];
    int nVp = (int)vps->size();
    if (nVp > kMaxVpCands) nVp = kMaxVpCands;
    bool ok[kMaxVpCands];
    for (int i = 0; i < nVp; i++) {
        ok[i] = ZYMem::readBytes((*vps)[i].addr, mats[i], sizeof(mats[i])) && LooksLikeVP(mats[i]);
    }
    for (size_t ni = 0; ni < evals->size(); ni++) {
        const NodeEval &ev = (*evals)[ni];
        if (ev.pts.empty()) continue;
        for (int vi = 0; vi < nVp; vi++) {
            if (!ok[vi]) continue;
            int on = CountOnScreenPts(mats[vi], ev.pts);
            PairChoice pc;
            pc.vi = vi;
            pc.ni = (int)ni;
            pc.on = on;
            pc.score = on * 1000 + ev.state2 * 8 + ev.count + ev.posValid;
            out.push_back(pc);
        }
    }
    std::sort(out.begin(), out.end(), [](const PairChoice &a, const PairChoice &b) {
        if (a.on != b.on) return a.on > b.on;
        return a.score > b.score;
    });
    return out;
}

// 延迟复查：25ms 后 VP 仍合法且节点坐标仍可投影（活动节点），过滤临时缓冲/瞬时矩阵
static bool ConfirmVp(uintptr_t vpAddr, const NodeEval &ev, bool requireOn) {
    usleep(25000);
    float m[16];
    if (!ZYMem::readBytes(vpAddr, m, sizeof(m)) || !LooksLikeVP(m)) return false;

    int on = 0;
    int pos = 0;
    int n = ev.count < 64 ? ev.count : 64;
    for (int i = 0; i < n && pos < 24; i++) {
        uint64_t ptr = 0;
        double state = 0;
        if (!ReadNodeElement(ev.addr + (uintptr_t)i * 24, &ptr, &state)) break;
        if (!IsActiveState(state)) continue;
        float p[4];
        if (!ZYMem::readBytes((uintptr_t)ptr + 0x38, p, sizeof(p))) continue;
        if (!isfinite(p[0]) || !isfinite(p[1]) || !isfinite(p[2]) || p[3] != 1.0f) continue;
        pos++;
        if (ProjectOnScreen(m, p[0], p[1], p[2], NULL)) on++;
    }
    if (requireOn) return on >= 1;
    return pos >= 1;
}


} // namespace

@implementation ZYLive {
    dispatch_queue_t _q;
    CFAbsoluteTime _lastScan;
    BOOL _scanning;
    int _badTicks;
    int _statTick;
    int _lastLoggedEnts;
    int _confirmOn;
    int _candVps;
    int _candNodes;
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
        _badTicks = 0;
        _statTick = 0;
        _lastLoggedEnts = 0;
        _confirmOn = 0;
        _candVps = 0;
        _candNodes = 0;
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
    _scanning = YES;
    dispatch_async(_q, ^{
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        [self doScan];
        self->_lastScanMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0;
        self->_scanAttempts++;
        self->_scanning = NO;
        ZYBootMark("live: scan done attempts=%d vp=0x%llx node=0x%llx count=%d on=%d cands=%d/%d cost=%.0fms",
                   self->_scanAttempts,
                   (unsigned long long)self->_vpAddr,
                   (unsigned long long)self->_nodeAddr,
                   self->_nodeCount, self->_confirmOn,
                   self->_candVps, self->_candNodes, self->_lastScanMs);
    });
    return NO;
}

// 收集一轮候选：VP 矩阵候选 + 节点数组候选

- (void)doScan {
    std::vector<VpCand> vps;
    std::vector<NodeCand> nodes;

    uintptr_t chosenVp = 0;
    uintptr_t chosenNode = 0;
    int chosenCount = 0;
    int chosenOn = 0;
    bool found = NO;

    for (int pass = 0; pass < 2 && !found; pass++) {
        CollectPass(pass == 0, &vps, &nodes);
        if (vps.empty() || nodes.empty()) continue;

        std::vector<NodeEval> evals;
        evals.reserve(nodes.size());
        for (size_t i = 0; i < nodes.size(); i++) {
            NodeEval ev;
            PrepareNodeEval(nodes[i], &ev);
            evals.push_back(ev);
        }
        std::vector<PairChoice> pairs = RankPairs(&vps, &evals);

        // 1) 优先：投影在屏内的配对，逐个做稳定性复查
        int tried = 0;
        for (size_t i = 0; i < pairs.size() && tried < 5; i++) {
            const PairChoice &pc = pairs[i];
            if (pc.on < 1) break;
            if (!ConfirmVp(vps[pc.vi].addr, evals[pc.ni], true)) {
                tried++;
                continue;
            }
            chosenVp = vps[pc.vi].addr;
            chosenNode = evals[pc.ni].addr;
            chosenCount = evals[pc.ni].count;
            chosenOn = pc.on;
            found = YES;
            break;
        }
        if (found) break;

        // 2) 兜底：投影不在屏内但节点数组很大（≥64 个合法元素且 ≥16 个合法坐标），
        //    只做 VP 稳定性复查（大厅/过场时可能暂时没有可见单位）
        for (size_t i = 0; i < pairs.size(); i++) {
            const PairChoice &pc = pairs[i];
            const NodeEval &ev = evals[pc.ni];
            if (ev.count < 64 || ev.posValid < 16 || ev.state2 < 8) continue;
            if (!ConfirmVp(vps[pc.vi].addr, ev, false)) continue;
            chosenVp = vps[pc.vi].addr;
            chosenNode = ev.addr;
            chosenCount = ev.count;
            chosenOn = pc.on;
            found = YES;
            break;
        }
        if (found) break;

        // 3) 最后兜底：仅 VP 合法 + 节点数组结构合法（保持旧行为，避免完全无状态）
        for (size_t i = 0; i < pairs.size(); i++) {
            const PairChoice &pc = pairs[i];
            const NodeEval &ev = evals[pc.ni];
            if (!ConfirmVp(vps[pc.vi].addr, ev, false)) continue;
            chosenVp = vps[pc.vi].addr;
            chosenNode = ev.addr;
            chosenCount = ev.count;
            chosenOn = pc.on;
            found = YES;
            break;
        }
    }

    if (found) {
        _vpAddr = chosenVp;
        _nodeAddr = chosenNode;
        _nodeCount = chosenCount;
        _confirmOn = chosenOn;
        _badTicks = 0;
    } else {
        _vpAddr = 0;
        _nodeAddr = 0;
        _nodeCount = 0;
        _confirmOn = 0;
        _badTicks = 0;
    }
    _candVps = (int)vps.size();
    _candNodes = (int)nodes.size();
}

- (void)sample:(ZYSnapshot *)snap screen:(CGSize)screen {
    snap->live = YES;
    if (!_vpAddr || !_nodeAddr) {
        [self resolveIfNeeded];
        snap->ok = NO;
        return;
    }

    float m[16];
    if (!ZYMem::readBytes(_vpAddr, m, sizeof(m)) || !LooksLikeVP(m)) {
        _badTicks++;
        if (_badTicks == 1 || (_badTicks % 60) == 0) {
            ZYBootMark("live: vp recheck fail @0x%llx ticks=%d",
                       (unsigned long long)_vpAddr, _badTicks);
        }
        if (_badTicks >= 4) {
            _vpAddr = 0;
            _nodeAddr = 0;
            _nodeCount = 0;
            _badTicks = 0;
        }
        snap->ok = NO;
        return;
    }

    int count = _nodeCount;
    if (count <= 0 || count > kMaxNodes) count = kMaxNodes;
    std::vector<uint8_t> arr((size_t)count * 24);
    if (!ZYMem::readBytes(_nodeAddr, arr.data(), arr.size())) {
        _badTicks++;
        if (_badTicks == 1 || (_badTicks % 60) == 0) {
            ZYBootMark("live: node read fail @0x%llx count=%d ticks=%d",
                       (unsigned long long)_nodeAddr, count, _badTicks);
        }
        if (_badTicks >= 4) {
            _vpAddr = 0;
            _nodeAddr = 0;
            _nodeCount = 0;
            _badTicks = 0;
        }
        snap->ok = NO;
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
    int state2 = 0;
    int onCount = 0;
    std::vector<ZYEntity> ents;
    ents.reserve(128);

    for (int i = 0; i < count && reads < kMaxReadsPerTick; i++) {
        const uint8_t *e = arr.data() + (size_t)i * 24;
        uint64_t ptr;
        double state;
        memcpy(&ptr, e, 8);
        memcpy(&state, e + 16, 8);
        if (ptr < 0x100000000ull || ptr > 0x300000000ull) continue;
        if (!nodeAll && !IsActiveState(state)) continue;
        if (IsActiveState(state)) state2++;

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
        onCount++;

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
    _lastNodeValid = valid;
    _badTicks = 0;

    // 周期性统计（约每 3 秒或目标数从 0 变正时）
    _statTick++;
    if (_statTick == 1 || (_statTick % 90) == 0 ||
        ((int)uniq.size() > 0 && _lastLoggedEnts == 0)) {
        _lastLoggedEnts = (int)uniq.size();
        ZYBootMark("live: stats count=%d state2=%d reads=%d valid=%d on=%d ents=%zu",
                   count, state2, reads, valid, onCount, uniq.size());
    }
}

@end
