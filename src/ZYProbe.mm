//
//  ZYProbe.mm
//  知遥·王者透视 —— 内存抓取工具 v1.1.5
//  Author: 知遥 (@linjianyi1998)
//
//  v1.1.5 改动要点（针对真机第一次抓取的实测反馈）：
//    * 基线样本改为写入 Documents/zy_base.bin，不再占用进程内存，去掉 80 万上限的早期截断
//    * 默认只扫 libmalloc 区域（VM_MEMORY_MALLOC*），跳过 Metal/IOAccelerator 等大量等值浮点缓冲
//    * 候选过滤：剔除「全等」与「等差数列」浮点串（着色器/顶点缓冲的典型形态）
//    * 评分改为偏向真实血量区间（hpMax 300~50000、已掉血、整数上限）
//    * 报告补充覆盖范围（first/last 地址）与区域 user_tag 统计
//

#import "ZYProbe.h"
#import "ZYConfig.h"
#import "ZYMemory.h"
#import "ZYLog.h"

#import <mach/mach.h>
#import <mach/vm_region.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <sys/utsname.h>
#include <vector>
#include <string>
#include <utility>
#include <map>
#include <algorithm>
#include <math.h>
#include <stdio.h>
#include <string.h>

@interface ZYProbe ()
@property (nonatomic, copy, readwrite) NSString *lastReport;
@property (nonatomic, assign, readwrite) BOOL busy;
@end

namespace {

const size_t kChunk = 4 * 1024 * 1024;
const size_t kMaxRegion = 0x40000000ull;      // 跳过 > 1GB 的超大映射
const size_t kSnapshotCap = 10000000;         // 基线样本上限（落盘，约 240MB）
const size_t kMovedCap = 400000;              // ② 移动候选上限

const int kWindowBack = 0x60;                 // 展示/转储窗口: -0x60 .. +0x1E0
const int kWindowLen = 0x240;
const int kScoreBack = 0x100;                 // 评分窗口: -0x100 .. +0x300
const int kScoreLen = 0x400;

const int kMaxDump = 12;
const int kMaxSummary = 60;
const int kTraceTop = 8;
const size_t kMaxHitsPerTarget = 8;
const size_t kTraceTotalCap = 128;

struct ZYPosCand {
    uint64_t addr;
    float x, y, z;
};

struct ZYMoved {
    uint64_t addr;
    float dx, dy, dz;
    int score;
    float hp, hpMax;
    int hpRel;
    int hasHp, hasTeam, hasId, teamNear;
    int teamVal, teamRel;
    int idVal, idRel;
};

struct ZYPtrHit {
    uint64_t slot;
    uint64_t val;
};

struct ZYRegion {
    uintptr_t addr;
    size_t size;
    uint32_t tag;
};

struct ZYScoreResult {
    int score;
    int hasHp;
    float hp, hpMax;
    int hpRel;
    int hasTeam, teamNear, teamVal, teamRel;
    int hasId, idVal, idRel;
};

inline double MB(size_t bytes) {
    return (double)bytes / (1024.0 * 1024.0);
}

// 浮点三元组是否像"坐标"
inline bool ValidPos(float x, float y, float z, bool loose) {
    if (!isfinite(x) || !isfinite(y) || !isfinite(z)) return false;
    float limXZ = loose ? 100000.0f : 20000.0f;
    float limY = loose ? 20000.0f : 5000.0f;
    if (fabsf(x) > limXZ || fabsf(z) > limXZ || fabsf(y) > limY) return false;
    float m = fabsf(x) + fabsf(y) + fabsf(z);
    if (m < 1.0f) return false;
    if (!loose && m > 40000.0f) return false;
    return true;
}

// 剔除等值块 / 等差数列（顶点缓冲、着色器常量、插值表等）
inline bool RejectPattern(const uint8_t *b, size_t off, size_t want, float x, float y, float z) {
    if (x == y && y == z) return true;
    if (off >= 4 && off + 16 <= want) {
        float a0, a3;
        memcpy(&a0, b + off - 4, 4);
        memcpy(&a3, b + off + 12, 4);
        float d0 = x - a0;
        float d1 = y - x;
        float d2 = z - y;
        float d3 = a3 - z;
        float eps = 1e-4f * (1.0f + fabsf(x) + fabsf(y) + fabsf(z) + fabsf(a0) + fabsf(a3));
        if (fabsf(d1 - d2) <= eps && fabsf(d2 - d3) <= eps) return true;
        if (fabsf(d0 - d1) <= eps && fabsf(d1 - d2) <= eps) return true;
    }
    return false;
}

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

// 枚举可读可写、不可执行的区域（堆 / __DATA / 栈），附带 user_tag
std::vector<ZYRegion> CollectWritableRegions(std::map<uint32_t, std::pair<int, double> > *hist) {
    std::vector<ZYRegion> out;
    vm_address_t addr = 0;
    natural_t depth = 0;
    for (int guard = 0; guard < 400000; guard++) {
        vm_size_t size = 0;
        vm_region_submap_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
        kern_return_t kr = vm_region_recurse_64(mach_task_self(), &addr, &size, &depth,
                                                (vm_region_recurse_info_t)&info, &count);
        if (kr != KERN_SUCCESS) break;
        if (info.is_submap) {
            depth++;
            continue;
        }
        if (size == 0) {
            addr += 0x1000;
            depth = 0;
            continue;
        }
        bool r = (info.protection & VM_PROT_READ) != 0;
        bool w = (info.protection & VM_PROT_WRITE) != 0;
        bool x = (info.protection & VM_PROT_EXECUTE) != 0;
        if (r && w && !x && size <= kMaxRegion) {
            ZYRegion rg;
            rg.addr = (uintptr_t)addr;
            rg.size = (size_t)size;
            rg.tag = (uint32_t)info.user_tag;
            out.push_back(rg);
            if (hist) {
                std::pair<int, double> &slot = (*hist)[rg.tag];
                slot.first += 1;
                slot.second += MB(rg.size);
            }
        }
        addr += size;
        depth = 0;
    }
    return out;
}

std::string HexDump(uintptr_t addr, const uint8_t *data, size_t len) {
    std::string out;
    char line[160];
    for (size_t i = 0; i < len; i += 16) {
        snprintf(line, sizeof(line), "%012llx  ", (unsigned long long)(addr + i));
        out += line;
        for (size_t j = 0; j < 16; j++) {
            if (i + j < len) {
                snprintf(line, sizeof(line), "%02x ", data[i + j]);
                out += line;
            } else {
                out += "   ";
            }
        }
        out += " |";
        for (size_t j = 0; j < 16 && i + j < len; j++) {
            uint8_t c = data[i + j];
            out += (c >= 32 && c < 127) ? (char)c : '.';
        }
        out += "|\n";
    }
    return out;
}

size_t ImageSpan(const mach_header_64 *hdr) {
    if (!hdr || hdr->magic != MH_MAGIC_64) return 0;
    const uint8_t *p = (const uint8_t *)(hdr + 1);
    const uint8_t *endc = p + hdr->sizeofcmds;
    uintptr_t textVm = 0;
    bool hasText = false;
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        if (p + 8 > endc) break;
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmdsize < 8 || p + lc->cmdsize > endc) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)p;
            if (strncmp(seg->segname, "__TEXT", 16) == 0) {
                textVm = (uintptr_t)seg->vmaddr;
                hasText = true;
            }
        }
        p += lc->cmdsize;
    }
    if (!hasText) return 0;
    uintptr_t slide = (uintptr_t)hdr - textVm;
    uintptr_t maxEnd = (uintptr_t)hdr;
    p = (const uint8_t *)(hdr + 1);
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        if (p + 8 > endc) break;
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmdsize < 8 || p + lc->cmdsize > endc) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)p;
            if (seg->vmsize) {
                uintptr_t e = slide + (uintptr_t)seg->vmaddr + (uintptr_t)seg->vmsize;
                if (e > maxEnd) maxEnd = e;
            }
        }
        p += lc->cmdsize;
    }
    return (size_t)(maxEnd - (uintptr_t)hdr);
}

// 在候选坐标周围寻找 血量/血量上限、阵营（0~2 小整数）、英雄编号（3~2000 小整数）
ZYScoreResult ScoreWindow(const uint8_t *win, int len, int back) {
    ZYScoreResult r;
    memset(&r, 0, sizeof(r));

    int bestHp = 0;
    for (int i = 0; i + 8 <= len; i += 4) {
        float f1, f2;
        memcpy(&f1, win + i, 4);
        memcpy(&f2, win + i + 4, 4);
        if (!isfinite(f1) || !isfinite(f2)) continue;
        if (f1 < 0.0f || f2 < 10.0f || f2 > 200000.0f) continue;
        if (f1 > f2 * 1.005f) continue;

        int sc = 4;
        if (fabsf(f2 - roundf(f2)) < 0.02f) sc += 1;            // 上限是整数
        if (f2 >= 300.0f && f2 <= 50000.0f) sc += 2;           // 英雄/小兵血量区间
        else if (f2 >= 50.0f) sc += 1;
        if (f1 < f2 * 0.98f) sc += 1;                          // 已掉血
        if (sc > bestHp) {
            bestHp = sc;
            r.hasHp = 1;
            r.hpRel = i - back;
            r.hp = f1;
            r.hpMax = f2;
        }
    }

    for (int i = 0; i + 4 <= len; i += 4) {
        int32_t iv;
        memcpy(&iv, win + i, 4);
        int rel = i - back;
        if (iv >= 0 && iv <= 2) {
            if (r.hasHp && abs(rel - r.hpRel) <= 0x60) {
                if (!r.hasTeam || !r.teamNear) {
                    r.hasTeam = 1;
                    r.teamNear = 1;
                    r.teamVal = iv;
                    r.teamRel = rel;
                }
            } else if (!r.hasTeam) {
                r.hasTeam = 1;
                r.teamNear = 0;
                r.teamVal = iv;
                r.teamRel = rel;
            }
        } else if (iv >= 3 && iv <= 2000) {
            if (r.hasHp && abs(rel - r.hpRel) <= 0x80 && !r.hasId) {
                r.hasId = 1;
                r.idVal = iv;
                r.idRel = rel;
            }
        }
    }

    int score = bestHp;
    if (bestHp) {
        if (r.teamNear) score += 2;
        else if (r.hasTeam) score += 1;
        if (r.hasId) score += 1;
    }
    r.score = score;
    return r;
}

} // namespace

@implementation ZYProbe {
    std::string _basePath;
    size_t _baseCount;
    uint64_t _baseFirst;
    uint64_t _baseLast;
    bool _loose;
    std::vector<ZYMoved> _moved;
    std::vector<uintptr_t> _topAddrs;
    dispatch_queue_t _q;
}

+ (instancetype)shared {
    static ZYProbe *ins;
    // 必须 static：未初始化的 dispatch_once_t 是 UB，clang 会把整个方法折叠成一条 brk #1 陷阱
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ins = [[ZYProbe alloc] init];
    });
    return ins;
}

- (instancetype)init {
    if ((self = [super init])) {
        _loose = false;
        _baseCount = 0;
        _baseFirst = 0;
        _baseLast = 0;
        _lastReport = @"";
        _q = dispatch_queue_create("com.zhiyao.esp.probe", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)appendReport:(NSString *)text {
    if (text.length == 0) return;
    if (self.lastReport.length == 0) self.lastReport = text;
    else self.lastReport = [self.lastReport stringByAppendingFormat:@"\n%@", text];
}

- (void)clearReport {
    if (self.busy) return;
    self.lastReport = @"";
    if (!_basePath.empty()) {
        remove(_basePath.c_str());
    }
    _basePath.clear();
    _baseCount = 0;
    _baseFirst = 0;
    _baseLast = 0;
    _loose = false;
    _moved.clear();
    _topAddrs.clear();
}

#pragma mark - 环境报告

- (void)environmentReportWithCompletion:(void (^)(NSString *))completion {
    if (self.busy) {
        if (completion) completion(@"正在处理中，请稍候…");
        return;
    }
    self.busy = YES;
    __weak ZYProbe *ws = self;
    dispatch_async(_q, ^{
        @autoreleasepool {
            std::string rep = "\n==== [0] 环境报告 ====\n";
            char line[512];

            struct utsname u;
            memset(&u, 0, sizeof(u));
            uname(&u);
            NSString *os = [[NSProcessInfo processInfo] operatingSystemVersionString];
            NSDictionary *info = [NSBundle mainBundle].infoDictionary;
            NSString *bid = info[@"CFBundleIdentifier"] ?: @"?";
            NSString *bver = info[@"CFBundleShortVersionString"] ?: @"?";
            NSString *bexe = info[@"CFBundleExecutable"] ?: @"?";

            snprintf(line, sizeof(line), "machine=%s kernel=%s os=%s\n", u.machine, u.release, os.UTF8String);
            rep += line;
            snprintf(line, sizeof(line), "bundle=%s ver=%s exe=%s\n", bid.UTF8String, bver.UTF8String, bexe.UTF8String);
            rep += line;
            NSString *zedName = ZY_NAME;
            NSString *zedVer = ZY_VERSION;
            NSString *zedBuild = ZY_BUILD;
            snprintf(line, sizeof(line), "dylib=%s v%s build=%s\n", zedName.UTF8String, zedVer.UTF8String, zedBuild.UTF8String);
            rep += line;
            snprintf(line, sizeof(line), "probe: mallocOnly=%d allRegions=%u\n",
                     gZYOff.probeAllRegions ? 0 : 1, gZYOff.probeAllRegions);
            rep += line;

            int appImages = 0;
            int otherImages = 0;
            uint32_t n = _dyld_image_count();
            for (uint32_t i = 0; i < n; i++) {
                const char *path = _dyld_get_image_name(i);
                const mach_header_64 *hdr = (const mach_header_64 *)_dyld_get_image_header(i);
                if (!path || !hdr) continue;
                NSString *p = [NSString stringWithUTF8String:path];
                BOOL inApp = ([p rangeOfString:@".app/"].location != NSNotFound) ||
                             ([p hasPrefix:@"/private/var/"] || [p hasPrefix:@"/var/"]);
                if (!inApp) {
                    otherImages++;
                    continue;
                }
                appImages++;
                size_t span = ImageSpan(hdr);
                intptr_t slide = _dyld_get_image_vmaddr_slide(i);
                snprintf(line, sizeof(line), "[img %02d] base=0x%llx slide=0x%llx size=0x%zx %s\n",
                         appImages - 1,
                         (unsigned long long)(uintptr_t)hdr,
                         (unsigned long long)(uintptr_t)slide,
                         span,
                         path);
                rep += line;
            }
            snprintf(line, sizeof(line), "images: app=%d other=%d total=%u\n", appImages, otherImages, n);
            rep += line;

            std::map<uint32_t, std::pair<int, double> > hist;
            auto regions = CollectWritableRegions(&hist);
            double total = 0, mallocMB = 0;
            for (const auto &rg : regions) {
                total += MB(rg.size);
                if (IsMallocTag(rg.tag)) mallocMB += MB(rg.size);
            }
            snprintf(line, sizeof(line), "writable_regions=%zu total=%.1fMB malloc_tags=%.1fMB\n",
                     regions.size(), total, mallocMB);
            rep += line;

            std::vector<std::pair<uint32_t, std::pair<int, double> > > items(hist.begin(), hist.end());
            std::sort(items.begin(), items.end(), [](const std::pair<uint32_t, std::pair<int, double> > &a,
                                                     const std::pair<uint32_t, std::pair<int, double> > &b) {
                return a.second.second > b.second.second;
            });
            rep += "writable tag histogram (tag:count/MB):\n";
            for (size_t i = 0; i < items.size() && i < 12; i++) {
                snprintf(line, sizeof(line), "  tag=%-3u regions=%-4d %.1fMB%s\n",
                         items[i].first, items[i].second.first, items[i].second.second,
                         IsMallocTag(items[i].first) ? "  [malloc]" : "");
                rep += line;
            }

            bool hasUF = ZYMem::imageBase("UnityFramework") != 0;
            uintptr_t mainBase = (uintptr_t)_dyld_get_image_header(0);
            snprintf(line, sizeof(line), "module UnityFramework=%d image0=0x%llx\n", hasUF ? 1 : 0,
                     (unsigned long long)mainBase);
            rep += line;

            NSString *repText = [NSString stringWithUTF8String:rep.c_str()];
            NSString *summary = [NSString stringWithFormat:@"环境报告完成：应用内镜像 %d 个，可写区域 %zu 个 / %.0f MB（malloc %.0f MB）",
                                 appImages, regions.size(), total, mallocMB];
            __weak ZYProbe *weakSelf = ws;
            dispatch_async(dispatch_get_main_queue(), ^{
                ZYProbe *ss = weakSelf;
                if (!ss) return;
                [ss appendReport:repText];
                ss.busy = NO;
                if (completion) completion(summary);
            });
        }
    });
}

#pragma mark - ① 站立采样

- (void)takeSnapshotWithCompletion:(void (^)(NSString *))completion {
    if (self.busy) {
        if (completion) completion(@"正在处理中，请稍候…");
        return;
    }
    self.busy = YES;
    __weak ZYProbe *ws = self;
    dispatch_async(_q, ^{
        @autoreleasepool {
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
            bool mallocOnly = (gZYOff.probeAllRegions == 0);
            NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
            NSString *path = [docs stringByAppendingPathComponent:@"zy_base.bin"];
            const char *cpath = path.fileSystemRepresentation;
            if (!cpath) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    ZYProbe *ss = ws;
                    if (!ss) return;
                    ss.busy = NO;
                    if (completion) completion(@"① 无法确定沙盒路径");
                });
                return;
            }

            size_t total = 0;
            uint64_t first = 0, last = 0;
            int regionCount = 0;
            double scanned = 0, skipped = 0;
            bool capped = false, looseMode = false;

            for (int pass = 0; pass < 2; pass++) {
                bool useLoose = (pass == 1);
                FILE *fp = fopen(cpath, "wb");
                if (!fp) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        ZYProbe *ss = ws;
                        if (!ss) return;
                        ss.busy = NO;
                        if (completion) completion(@"① 无法写入 Documents/zy_base.bin");
                    });
                    return;
                }
                setvbuf(fp, NULL, _IOFBF, 1 << 20);

                total = 0;
                first = 0;
                last = 0;
                regionCount = 0;
                scanned = 0;
                skipped = 0;
                capped = false;

                std::vector<uint8_t> buf(kChunk + 32);
                std::map<uint32_t, std::pair<int, double> > hist;
                auto regions = CollectWritableRegions(&hist);

                for (const auto &rg : regions) {
                    if (mallocOnly && !IsMallocTag(rg.tag)) {
                        skipped += MB(rg.size);
                        continue;
                    }
                    regionCount++;
                    scanned += MB(rg.size);
                    uintptr_t p = rg.addr;
                    uintptr_t end = rg.addr + rg.size;
                    while (p + 12 <= end) {
                        size_t want = (size_t)(end - p);
                        if (want > kChunk) want = kChunk;
                        if (!ZYMem::readBytes(p, buf.data(), want)) {
                            p += 0x1000;
                            continue;
                        }
                        const uint8_t *b = buf.data();
                        size_t lim = (want >= 12) ? (want - 12) : 0;
                        for (size_t off = 0; off <= lim; off += 4) {
                            float x, y, z;
                            memcpy(&x, b + off, 4);
                            memcpy(&y, b + off + 4, 4);
                            memcpy(&z, b + off + 8, 4);
                            if (!ValidPos(x, y, z, useLoose)) continue;
                            if (RejectPattern(b, off, want, x, y, z)) continue;
                            ZYPosCand c;
                            c.addr = (uint64_t)(p + off);
                            c.x = x;
                            c.y = y;
                            c.z = z;
                            fwrite(&c, sizeof(c), 1, fp);
                            if (total == 0) first = c.addr;
                            last = c.addr;
                            total++;
                            if (total >= kSnapshotCap) {
                                capped = true;
                                break;
                            }
                        }
                        if (capped) break;
                        p += want;
                    }
                    if (capped) break;
                }
                fclose(fp);
                looseMode = useLoose;
                if (total >= 120 || pass == 1) break;
            }

            double secs = CFAbsoluteTimeGetCurrent() - t0;
            self->_basePath = cpath;
            self->_baseCount = total;
            self->_baseFirst = first;
            self->_baseLast = last;
            self->_loose = looseMode;
            self->_moved.clear();
            self->_topAddrs.clear();

            char line[320];
            std::string rep = "\n==== [1] 站立采样 ====\n";
            snprintf(line, sizeof(line),
                     "regions=%d scanned=%.1fMB skipped=%.1fMB candidates=%zu capped=%d bounds=%s cost=%.2fs\n",
                     regionCount, scanned, skipped, total, capped ? 1 : 0, looseMode ? "loose" : "strict", secs);
            rep += line;
            snprintf(line, sizeof(line), "coverage first=0x%llx last=0x%llx\n",
                     (unsigned long long)first, (unsigned long long)last);
            rep += line;

            NSString *boundsName = looseMode ? @"宽松范围" : @"标准范围";
            NSString *summary = [NSString stringWithFormat:@"① 采样完成：候选 %zu 个（%@，%d 区域 / %.0f MB，%.2fs）%@",
                                 total, boundsName, regionCount, scanned, secs,
                                 capped ? @"（达上限）" : @""];
            NSString *repText = [NSString stringWithUTF8String:rep.c_str()];
            __weak ZYProbe *weakSelf = ws;
            dispatch_async(dispatch_get_main_queue(), ^{
                ZYProbe *ss = weakSelf;
                if (!ss) return;
                [ss appendReport:repText];
                ss.busy = NO;
                if (completion) completion(summary);
            });
        }
    });
}

#pragma mark - ② 移动抓取

- (void)captureMovedWithCompletion:(void (^)(NSString *))completion {
    if (self.busy) {
        if (completion) completion(@"正在处理中，请稍候…");
        return;
    }
    if (_baseCount == 0 || _basePath.empty()) {
        if (completion) completion(@"还没有基线数据，请先点击「① 站立采样」");
        return;
    }
    self.busy = YES;
    __weak ZYProbe *ws = self;
    dispatch_async(_q, ^{
        @autoreleasepool {
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
            bool loose = self->_loose;
            const float deltaCap = loose ? 30000.0f : 5000.0f;

            FILE *fp = fopen(self->_basePath.c_str(), "rb");
            if (!fp) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    ZYProbe *ss = ws;
                    if (!ss) return;
                    ss.busy = NO;
                    if (completion) completion(@"② 读取基线文件失败，请重新做「① 站立采样」");
                });
                return;
            }
            setvbuf(fp, NULL, _IOFBF, 1 << 20);

            std::vector<ZYMoved> moved;
            moved.reserve(4096);
            std::vector<uint8_t> scoreBuf(kScoreLen);
            size_t baseline = self->_baseCount;
            bool movedCapped = false;

            ZYPosCand c;
            while (fread(&c, sizeof(c), 1, fp) == 1) {
                float cur[3];
                if (!ZYMem::readBytes((uintptr_t)c.addr, cur, 12)) continue;
                if (!ValidPos(cur[0], cur[1], cur[2], loose)) continue;
                float dx = cur[0] - c.x;
                float dy = cur[1] - c.y;
                float dz = cur[2] - c.z;
                if (fabsf(dx) + fabsf(dz) < 0.08f) continue;   // 水平面无变化
                if (fabsf(dx) > deltaCap || fabsf(dy) > deltaCap || fabsf(dz) > deltaCap) continue;
                if (moved.size() >= kMovedCap) {
                    movedCapped = true;
                    break;
                }

                ZYMoved m;
                memset(&m, 0, sizeof(m));
                m.addr = c.addr;
                m.dx = dx;
                m.dy = dy;
                m.dz = dz;

                uintptr_t sb = (uintptr_t)c.addr - (uintptr_t)kScoreBack;
                if (ZYMem::readBytes(sb, scoreBuf.data(), kScoreLen)) {
                    // 当前位置同样剔除等值/等差串
                    const uint8_t *w = scoreBuf.data();
                    float a0, a3;
                    memcpy(&a0, w + kScoreBack - 4, 4);
                    memcpy(&a3, w + kScoreBack + 12, 4);
                    float d0 = cur[0] - a0;
                    float d1 = cur[1] - cur[0];
                    float d2 = cur[2] - cur[1];
                    float d3 = a3 - cur[2];
                    float eps = 1e-4f * (1.0f + fabsf(cur[0]) + fabsf(cur[1]) + fabsf(cur[2]) + fabsf(a0) + fabsf(a3));
                    bool runLike = (cur[0] == cur[1] && cur[1] == cur[2]) ||
                                   (fabsf(d1 - d2) <= eps && fabsf(d2 - d3) <= eps) ||
                                   (fabsf(d0 - d1) <= eps && fabsf(d1 - d2) <= eps);
                    if (runLike) continue;

                    ZYScoreResult sr = ScoreWindow(scoreBuf.data(), kScoreLen, kScoreBack);
                    m.score = sr.score;
                    m.hasHp = sr.hasHp;
                    m.hp = sr.hp;
                    m.hpMax = sr.hpMax;
                    m.hpRel = sr.hpRel;
                    m.hasTeam = sr.hasTeam;
                    m.teamNear = sr.teamNear;
                    m.teamVal = sr.teamVal;
                    m.teamRel = sr.teamRel;
                    m.hasId = sr.hasId;
                    m.idVal = sr.idVal;
                    m.idRel = sr.idRel;
                }
                moved.push_back(m);
            }
            fclose(fp);

            std::stable_sort(moved.begin(), moved.end(), [](const ZYMoved &a, const ZYMoved &b) {
                return a.score > b.score;
            });

            double secs = CFAbsoluteTimeGetCurrent() - t0;
            size_t totalMoved = moved.size();
            self->_moved.swap(moved);
            self->_topAddrs.clear();
            for (size_t i = 0; i < self->_moved.size() && i < (size_t)kTraceTop; i++) {
                self->_topAddrs.push_back((uintptr_t)self->_moved[i].addr);
            }

            std::string rep = "\n==== [2] 移动抓取 ====\n";
            char line[384];
            snprintf(line, sizeof(line), "baseline=%zu moved=%zu movedCapped=%d cost=%.2fs deltaCap=%.0f\n",
                     baseline, totalMoved, movedCapped ? 1 : 0, secs, deltaCap);
            rep += line;
            rep += "# addr=坐标地址; d=相对基线的位移; hp@/team@/id@ 为相对 addr 的字节偏移; dump 起点=addr-0x60\n";

            size_t nSummary = std::min(self->_moved.size(), (size_t)kMaxSummary);
            for (size_t i = 0; i < nSummary; i++) {
                const ZYMoved &m = self->_moved[i];
                int n = snprintf(line, sizeof(line), "%2zu. addr=0x%llx d=(%+.3f,%+.3f,%+.3f) score=%d",
                                 i + 1, (unsigned long long)m.addr, m.dx, m.dy, m.dz, m.score);
                if (m.hasHp) {
                    n += snprintf(line + n, sizeof(line) - (size_t)n, " hp@%+d=%.2f/%.2f",
                                  m.hpRel, m.hp, m.hpMax);
                }
                if (m.hasTeam) {
                    n += snprintf(line + n, sizeof(line) - (size_t)n, " team@%+d=%d%s",
                                  m.teamRel, m.teamVal, m.teamNear ? "(near)" : "");
                }
                if (m.hasId) {
                    snprintf(line + n, sizeof(line) - (size_t)n, " id@%+d=%d", m.idRel, m.idVal);
                }
                rep += line;
                rep += "\n";
            }

            size_t nDump = std::min(self->_moved.size(), (size_t)kMaxDump);
            std::vector<uint8_t> win(kWindowLen);
            for (size_t i = 0; i < nDump; i++) {
                const ZYMoved &m = self->_moved[i];
                uintptr_t wb = (uintptr_t)m.addr - (uintptr_t)kWindowBack;
                snprintf(line, sizeof(line), "--- dump #%zu posAddr=0x%llx win=[0x%llx,+0x%x) ---\n",
                         i + 1, (unsigned long long)m.addr, (unsigned long long)wb, kWindowLen);
                rep += line;
                if (ZYMem::readBytes(wb, win.data(), kWindowLen)) {
                    rep += HexDump(wb, win.data(), kWindowLen);
                } else {
                    rep += "(read failed)\n";
                }
            }

            NSString *summary = [NSString stringWithFormat:@"② 抓取完成：移动命中 %zu / 基线 %zu，报告约 %ld 字符，已附 top%zu 十六进制转储",
                                 totalMoved, baseline, (long)rep.size(), std::min(totalMoved, (size_t)kMaxDump)];
            NSString *repText = [NSString stringWithUTF8String:rep.c_str()];
            __weak ZYProbe *weakSelf = ws;
            dispatch_async(dispatch_get_main_queue(), ^{
                ZYProbe *ss = weakSelf;
                if (!ss) return;
                [ss appendReport:repText];
                ss.busy = NO;
                if (completion) completion(summary);
            });
        }
    });
}

#pragma mark - ③ 指针回溯

- (void)pointerTraceWithCompletion:(void (^)(NSString *))completion {
    if (self.busy) {
        if (completion) completion(@"正在处理中，请稍候…");
        return;
    }
    if (_topAddrs.empty()) {
        if (completion) completion(@"还没有候选结构，请先完成「① 站立采样」和「② 移动抓取」");
        return;
    }
    self.busy = YES;
    __weak ZYProbe *ws = self;
    dispatch_async(_q, ^{
        @autoreleasepool {
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
            std::vector<std::pair<uint64_t, uint64_t> > ranges;
            for (uintptr_t a : self->_topAddrs) {
                uint64_t lo = (uint64_t)a - 0x400ull;
                uint64_t hi = (uint64_t)a + 0x40ull;
                ranges.push_back({lo, hi});
            }
            std::vector<std::vector<ZYPtrHit> > hits(self->_topAddrs.size());
            size_t total = 0;
            double scanned = 0.0;

            std::vector<uint8_t> buf(kChunk);
            std::map<uint32_t, std::pair<int, double> > hist;
            auto regions = CollectWritableRegions(&hist);
            for (const auto &rg : regions) {
                if (total >= kTraceTotalCap) break;
                scanned += MB(rg.size);
                uintptr_t p = (rg.addr + 7) & ~(uintptr_t)7;
                uintptr_t end = rg.addr + rg.size;
                while (p + 8 <= end && total < kTraceTotalCap) {
                    size_t want = (size_t)(end - p);
                    if (want > kChunk) want = kChunk;
                    want &= ~(size_t)7;
                    if (want < 8) break;
                    if (!ZYMem::readBytes(p, buf.data(), want)) {
                        p += 0x1000;
                        continue;
                    }
                    size_t cnt = want / 8;
                    for (size_t i = 0; i < cnt; i++) {
                        uint64_t v;
                        memcpy(&v, buf.data() + i * 8, 8);
                        if (v < 0x100000000ull) continue;
                        for (size_t t = 0; t < ranges.size(); t++) {
                            if (v >= ranges[t].first && v < ranges[t].second) {
                                if (hits[t].size() < kMaxHitsPerTarget) {
                                    ZYPtrHit h;
                                    h.slot = (uint64_t)(p + i * 8);
                                    h.val = v;
                                    hits[t].push_back(h);
                                    total++;
                                }
                            }
                        }
                        if (total >= kTraceTotalCap) break;
                    }
                    p += want;
                }
            }

            double secs = CFAbsoluteTimeGetCurrent() - t0;
            std::string rep = "\n==== [3] 指针回溯 ====\n";
            char line[256];
            snprintf(line, sizeof(line), "targets=%zu hits=%zu scanned=%.1fMB cost=%.2fs\n",
                     self->_topAddrs.size(), total, scanned, secs);
            rep += line;

            std::vector<uint8_t> nearBuf(0x60);
            for (size_t t = 0; t < self->_topAddrs.size(); t++) {
                uintptr_t a = self->_topAddrs[t];
                snprintf(line, sizeof(line), "target#%zu posAddr=0x%llx range=[0x%llx,0x%llx) hits=%zu\n",
                         t, (unsigned long long)a,
                         (unsigned long long)ranges[t].first, (unsigned long long)ranges[t].second,
                         hits[t].size());
                rep += line;
                for (size_t k = 0; k < hits[t].size(); k++) {
                    const ZYPtrHit &h = hits[t][k];
                    snprintf(line, sizeof(line), "  slot=0x%llx -> 0x%llx (delta=%+lld)\n",
                             (unsigned long long)h.slot, (unsigned long long)h.val,
                             (long long)((int64_t)h.val - (int64_t)a));
                    rep += line;
                }
                size_t nDump = std::min(hits[t].size(), (size_t)3);
                for (size_t k = 0; k < nDump; k++) {
                    uintptr_t sb = (uintptr_t)hits[t][k].slot - 0x20;
                    snprintf(line, sizeof(line), "  near slot=0x%llx (-0x20..+0x40):\n",
                             (unsigned long long)hits[t][k].slot);
                    rep += line;
                    if (ZYMem::readBytes(sb, nearBuf.data(), nearBuf.size())) {
                        rep += HexDump(sb, nearBuf.data(), nearBuf.size());
                    } else {
                        rep += "  (read failed)\n";
                    }
                }
            }

            NSString *summary = [NSString stringWithFormat:@"③ 回溯完成：%zu 个目标共命中 %zu 处指针引用",
                                 self->_topAddrs.size(), total];
            NSString *repText = [NSString stringWithUTF8String:rep.c_str()];
            __weak ZYProbe *weakSelf = ws;
            dispatch_async(dispatch_get_main_queue(), ^{
                ZYProbe *ss = weakSelf;
                if (!ss) return;
                [ss appendReport:repText];
                ss.busy = NO;
                if (completion) completion(summary);
            });
        }
    });
}

@end
