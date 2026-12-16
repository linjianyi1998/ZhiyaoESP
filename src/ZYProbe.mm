//
//  ZYProbe.mm
//  知遥·王者透视 —— 内存抓取工具 v1.2.0（字节级差分）
//  Author: 知遥 (@linjianyi1998)
//
//  v1.2.0 设计（针对 v1.1.4/v1.1.5 真机报告「只抓到顶点缓冲/渲染描述符」的反馈）：
//    * ① 不再依赖「坐标一定是 float 三元组」的假设：把可写内存整段镜像到
//      Documents/zy_raw.bin（附 zy_raw.idx 索引），任何编码（float / 定点 int / 压缩）都能覆盖。
//    * ② 与镜像逐字节比对，按 4 字节对齐收集「变化 dword」，再按 0x40 间隙聚成簇；
//      聚簇后隔 250ms 二次读取，仍在变的簇判为「抖动噪声」（动画/粒子/计时器）并降权。
//    * 每个簇同时给出 float 与 int32 两种解释的「前 → 后」值与位移幅度，
//      真实坐标簇的特征是：2~4 个 dword、跨度小、位移落在行走量级、且非抖动。
//    * 变化簇的基线/当前窗口写入 Documents/zy_diff.txt（用文件发给作者，不走剪贴板）。
//    * ③ 指针回溯 / ④ 地址转储 支持 Documents/zy_targets.txt 里手工指定地址。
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
#include <unistd.h>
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
const size_t kMaxRegion = 0x40000000ull;              // 单区域上限 1GB
const uint64_t kMaxMirror = 1500ull * 1024 * 1024;   // 镜像总量上限 1.5GB
const size_t kMaxChangedPerRegion = 200000;           // 单区域变化 dword 上限（超过判为噪声区域）
const size_t kMaxClusters = 20000;
const int kClusterGap = 0x40;
const int kMaxDumpClusters = 120;
const int kMaxSummary = 40;
const int kTraceTop = 16;
const size_t kMaxHitsPerTarget = 8;
const size_t kTraceTotalCap = 128;
const int kWinBack = 0x40;
const int kWinMax = 0x100;
const int kDumpLen = 0x200;

struct ZYRegion {
    uintptr_t addr;
    size_t size;
    uint32_t tag;
};

struct ZYMirrorEntry {
    uintptr_t addr;
    size_t size;
    uint32_t tag;
    uint64_t fileOff;
};

struct ZYChange {
    uint32_t off;
    uint32_t base;
    uint32_t cur;
};

struct ZYCluster {
    uintptr_t regionAddr;
    size_t regionSize;
    uint64_t fileOff;
    std::vector<ZYChange> ch;
    size_t firstOff;
    size_t span;
    bool isVolatile;
    int score;
    int nInterp;
    double df;
    double di;
    float fb[3];
    float fa[3];
    int32_t ib[3];
    int32_t ia[3];
};

struct ZYPtrHit {
    uint64_t slot;
    uint64_t val;
};

inline double MB(size_t bytes) {
    return (double)bytes / (1024.0 * 1024.0);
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

// 浮点三元组是否像坐标（严格 / 宽松）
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

inline bool PosTriple(const float v[3], int n) {
    if (n <= 0) return false;
    float x = v[0];
    float y = (n > 1) ? v[1] : 0.0f;
    float z = (n > 2) ? v[2] : 0.0f;
    return ValidPos(x, y, z, false);
}

size_t CountPosTriples(const uint8_t *b, size_t len) {
    size_t n = 0;
    for (size_t i = 0; i + 12 <= len; i += 4) {
        float x, y, z;
        memcpy(&x, b + i, 4);
        memcpy(&y, b + i + 4, 4);
        memcpy(&z, b + i + 8, 4);
        if (ValidPos(x, y, z, false)) n++;
    }
    return n;
}

// 枚举可读可写、不可执行的区域（堆 / __DATA / 栈），附带 user_tag
std::vector<ZYRegion> CollectWritableRegions(bool mallocOnly,
                                             std::map<uint32_t, std::pair<int, double> > *hist) {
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
        uint32_t tag = (uint32_t)info.user_tag;
        if (r && w && !x && size <= kMaxRegion) {
            if (hist) {
                std::pair<int, double> &slot = (*hist)[tag];
                slot.first += 1;
                slot.second += MB((size_t)size);
            }
            if (!mallocOnly || IsMallocTag(tag)) {
                ZYRegion rg;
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

bool LoadMirrorIndex(const char *path, std::vector<ZYMirrorEntry> &out) {
    FILE *fp = fopen(path, "r");
    if (!fp) return false;
    char line[256];
    while (fgets(line, sizeof(line), fp)) {
        unsigned long long a = 0, sz = 0, fo = 0;
        unsigned int tag = 0;
        if (sscanf(line, "%llx %llu %u %llu", &a, &sz, &tag, &fo) == 4) {
            ZYMirrorEntry e;
            e.addr = (uintptr_t)a;
            e.size = (size_t)sz;
            e.tag = tag;
            e.fileOff = (uint64_t)fo;
            out.push_back(e);
        }
    }
    fclose(fp);
    return !out.empty();
}

const ZYMirrorEntry *FindEntry(const std::vector<ZYMirrorEntry> &v, uintptr_t addr) {
    size_t lo = 0, hi = v.size();
    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        if (v[mid].addr + v[mid].size <= addr) lo = mid + 1;
        else hi = mid;
    }
    if (lo < v.size() && v[lo].addr <= addr && addr < v[lo].addr + v[lo].size) return &v[lo];
    return NULL;
}

std::vector<uintptr_t> LoadTargets(const char *path) {
    std::vector<uintptr_t> out;
    FILE *fp = fopen(path, "r");
    if (!fp) return out;
    char line[256];
    while (fgets(line, sizeof(line), fp)) {
        char *p = line;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '#' || *p == '/' || *p == '\n' || *p == '\r' || *p == '\0') continue;
        unsigned long long v = 0;
        if (sscanf(p, "%llx", &v) == 1 && v > 0x1000) {
            out.push_back((uintptr_t)v);
        }
    }
    fclose(fp);
    return out;
}

} // namespace

@implementation ZYProbe {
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
    _topAddrs.clear();
    NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
    NSArray<NSString *> *names = @[@"zy_raw.bin", @"zy_raw.idx", @"zy_base.bin",
                                   @"zy_diff.txt", @"zy_dump.txt"];
    for (NSString *n in names) {
        const char *c = [docs stringByAppendingPathComponent:n].fileSystemRepresentation;
        if (c) remove(c);
    }
}

- (void)finish:(NSString *)summary completion:(void (^)(NSString *))completion {
    __weak ZYProbe *ws = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ZYProbe *ss = ws;
        if (!ss) return;
        ss.busy = NO;
        if (completion) completion(summary ?: @"");
    });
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
            ZYProbe *ss = ws;
            if (!ss) return;

            NSMutableString *rep = [NSMutableString string];
            [rep appendString:@"==== [0] 环境报告 ====\n"];

            struct utsname u;
            memset(&u, 0, sizeof(u));
            uname(&u);
            NSString *os = [[UIDevice currentDevice] systemVersion];
            [rep appendFormat:@"machine=%s kernel=%s os=iOS %@\n", u.machine, u.release, os];

            NSDictionary *info = [NSBundle mainBundle].infoDictionary;
            NSString *bid = info[@"CFBundleIdentifier"] ?: @"?";
            NSString *bver = info[@"CFBundleShortVersionString"] ?: @"?";
            NSString *bexe = info[@"CFBundleExecutable"] ?: @"?";
            [rep appendFormat:@"bundle=%@ ver=%@ exe=%@\n", bid, bver, bexe];
            [rep appendFormat:@"dylib=%@ v%@ build=%@\n", ZY_NAME, ZY_VERSION, ZY_BUILD];
            [rep appendFormat:@"probe: mallocOnly=%d allRegions=%u\n",
             gZYOff.probeAllRegions ? 0 : 1, gZYOff.probeAllRegions];

            uint32_t n = _dyld_image_count();
            int appImages = 0;
            int otherImages = 0;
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
                [rep appendFormat:@"[img %02d] base=0x%llx slide=0x%llx size=0x%zx %s\n",
                 appImages - 1, (unsigned long long)(uintptr_t)hdr,
                 (unsigned long long)(uintptr_t)slide, span, path];
            }
            [rep appendFormat:@"images: app=%d other=%d total=%u\n", appImages, otherImages, n];

            std::map<uint32_t, std::pair<int, double> > hist;
            std::vector<ZYRegion> regions = CollectWritableRegions(false, &hist);
            double total = 0, mallocMB = 0;
            for (size_t i = 0; i < regions.size(); i++) {
                total += MB(regions[i].size);
                if (IsMallocTag(regions[i].tag)) mallocMB += MB(regions[i].size);
            }
            [rep appendFormat:@"writable_regions=%zu total=%.1fMB malloc_tags=%.1fMB\n",
             regions.size(), total, mallocMB];

            std::vector<std::pair<uint32_t, std::pair<int, double> > > items(hist.begin(), hist.end());
            std::sort(items.begin(), items.end(),
                      [](const std::pair<uint32_t, std::pair<int, double> > &a,
                         const std::pair<uint32_t, std::pair<int, double> > &b) {
                          return a.second.second > b.second.second;
                      });
            [rep appendString:@"writable tag histogram (tag:count/MB):\n"];
            for (size_t i = 0; i < items.size() && i < 12; i++) {
                [rep appendFormat:@"  tag=%-3u regions=%-4d %.1fMB%s\n",
                 items[i].first, items[i].second.first, items[i].second.second,
                 IsMallocTag(items[i].first) ? @"  [malloc]" : @""];
            }

            bool hasUF = ZYMem::imageBase("UnityFramework") != 0;
            uintptr_t mainBase = (uintptr_t)_dyld_get_image_header(0);
            [rep appendFormat:@"module UnityFramework=%d image0=0x%llx\n",
             hasUF ? 1 : 0, (unsigned long long)mainBase];

            [ss appendReport:rep];
            [ss finish:[NSString stringWithFormat:@"环境报告完成：应用内镜像 %d 个，可写区域 %zu 个 / %.0f MB（malloc %.0f MB）",
                        appImages, regions.size(), total, mallocMB]
               completion:completion];
        }
    });
}

#pragma mark - ① 站立采样（原始内存镜像）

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
            ZYProbe *ss = ws;
            if (!ss) return;

            bool mallocOnly = (gZYOff.probeAllRegions == 0);
            NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
            NSString *rawPath = [docs stringByAppendingPathComponent:@"zy_raw.bin"];
            NSString *idxPath = [docs stringByAppendingPathComponent:@"zy_raw.idx"];
            const char *craw = rawPath.fileSystemRepresentation;
            const char *cidx = idxPath.fileSystemRepresentation;
            if (!craw || !cidx) {
                [ss finish:@"① 无法确定沙盒路径" completion:completion];
                return;
            }

            NSArray<NSString *> *stale = @[@"zy_base.bin", @"zy_diff.txt", @"zy_dump.txt"];
            for (NSString *n in stale) {
                const char *c = [docs stringByAppendingPathComponent:n].fileSystemRepresentation;
                if (c) remove(c);
            }

            FILE *fp = fopen(craw, "wb");
            FILE *fi = fopen(cidx, "w");
            if (!fp || !fi) {
                if (fp) fclose(fp);
                if (fi) fclose(fi);
                [ss finish:@"① 无法写入 Documents/zy_raw.bin（空间不足？）" completion:completion];
                return;
            }

            std::vector<ZYRegion> regions = CollectWritableRegions(mallocOnly, NULL);
            std::vector<uint8_t> buf(kChunk);
            uint64_t fileOff = 0;
            size_t mirrored = 0;
            size_t regionCount = 0;
            size_t posCount = 0;
            double skipped = 0;

            for (size_t r = 0; r < regions.size(); r++) {
                const ZYRegion &rg = regions[r];
                if ((uint64_t)mirrored + rg.size > kMaxMirror) {
                    skipped += MB(rg.size);
                    continue;
                }
                size_t done = 0;
                while (done < rg.size) {
                    size_t want = std::min(kChunk, rg.size - done);
                    if (!ZYMem::readBytes(rg.addr + done, buf.data(), want)) break;
                    fwrite(buf.data(), 1, want, fp);
                    posCount += CountPosTriples(buf.data(), want);
                    done += want;
                }
                if (done < 16) continue;
                fprintf(fi, "%llx %llu %u %llu\n",
                        (unsigned long long)rg.addr, (unsigned long long)done,
                        rg.tag, (unsigned long long)fileOff);
                fileOff += done;
                mirrored += done;
                regionCount++;
            }
            fclose(fp);
            fclose(fi);

            double cost = CFAbsoluteTimeGetCurrent() - t0;
            NSMutableString *rep = [NSMutableString string];
            [rep appendString:@"==== [1] 站立采样（原始内存镜像）====\n"];
            [rep appendFormat:@"mode=%@ regions=%zu mirrored=%.1fMB skipped=%.1fMB posTriples=%zu cost=%.2fs\n",
             mallocOnly ? @"mallocOnly" : @"allRegions", regionCount, MB(mirrored), skipped, posCount, cost];
            [rep appendFormat:@"files: Documents/zy_raw.bin=%.1fMB, Documents/zy_raw.idx\n", MB(mirrored)];
            [rep appendString:@"下一步：向前走 2~3 秒后停稳，点「② 移动抓取」\n"];
            [ss appendReport:rep];

            [ss finish:[NSString stringWithFormat:@"① 完成：镜像 %zu 个区域 / %.1fMB（%.2fs）。现在走 2~3 秒再点 ②",
                        regionCount, MB(mirrored), cost]
               completion:completion];
        }
    });
}

#pragma mark - ② 移动抓取（字节级差分）

- (void)captureMovedWithCompletion:(void (^)(NSString *))completion {
    if (self.busy) {
        if (completion) completion(@"正在处理中，请稍候…");
        return;
    }
    self.busy = YES;
    __weak ZYProbe *ws = self;
    dispatch_async(_q, ^{
        @autoreleasepool {
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
            ZYProbe *ss = ws;
            if (!ss) return;

            NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
            NSString *rawPath = [docs stringByAppendingPathComponent:@"zy_raw.bin"];
            NSString *idxPath = [docs stringByAppendingPathComponent:@"zy_raw.idx"];
            NSString *diffPath = [docs stringByAppendingPathComponent:@"zy_diff.txt"];
            const char *craw = rawPath.fileSystemRepresentation;
            const char *cidx = idxPath.fileSystemRepresentation;
            const char *cdiff = diffPath.fileSystemRepresentation;
            if (!craw || !cidx || !cdiff) {
                [ss finish:@"② 无法确定沙盒路径" completion:completion];
                return;
            }

            std::vector<ZYMirrorEntry> mirror;
            if (!LoadMirrorIndex(cidx, mirror)) {
                [ss finish:@"② 找不到基线镜像，请先点「① 站立采样」" completion:completion];
                return;
            }
            FILE *fp = fopen(craw, "rb");
            if (!fp) {
                [ss finish:@"② 无法打开 Documents/zy_raw.bin，请先点「① 站立采样」" completion:completion];
                return;
            }

            std::vector<ZYCluster> clusters;
            std::vector<uint8_t> cur(kChunk);
            std::vector<uint8_t> base(kChunk);
            std::vector<ZYChange> changes;
            size_t totalChanged = 0;
            size_t regionsCompared = 0;
            size_t regionsNoisy = 0;
            size_t regionsFailed = 0;

            for (size_t e = 0; e < mirror.size(); e++) {
                const ZYMirrorEntry &me = mirror[e];
                changes.clear();
                size_t done = 0;
                bool failed = false;
                bool noisy = false;

                while (done < me.size) {
                    size_t want = std::min(kChunk, me.size - done);
                    if (!ZYMem::readBytes(me.addr + done, cur.data(), want)) { failed = true; break; }
                    if (fseeko(fp, (off_t)(me.fileOff + done), SEEK_SET) != 0) { failed = true; break; }
                    if (fread(base.data(), 1, want, fp) != want) { failed = true; break; }
                    for (size_t i = 0; i + 4 <= want; i += 4) {
                        if (memcmp(cur.data() + i, base.data() + i, 4) != 0) {
                            ZYChange c;
                            c.off = (uint32_t)(done + i);
                            memcpy(&c.base, base.data() + i, 4);
                            memcpy(&c.cur, cur.data() + i, 4);
                            changes.push_back(c);
                            if (changes.size() > kMaxChangedPerRegion) { noisy = true; break; }
                        }
                    }
                    if (noisy) break;
                    done += want;
                }

                if (failed) { regionsFailed++; continue; }
                if (noisy) { regionsNoisy++; continue; }
                regionsCompared++;
                if (changes.empty()) continue;
                totalChanged += changes.size();

                size_t i = 0;
                while (i < changes.size() && clusters.size() < kMaxClusters) {
                    size_t j = i;
                    while (j + 1 < changes.size() &&
                           (changes[j + 1].off - changes[j].off) <= (uint32_t)kClusterGap) {
                        j++;
                    }
                    ZYCluster c;
                    c.regionAddr = me.addr;
                    c.regionSize = me.size;
                    c.fileOff = me.fileOff;
                    c.firstOff = changes[i].off;
                    c.span = (size_t)(changes[j].off + 4 - changes[i].off);
                    c.isVolatile = false;
                    c.score = 0;
                    c.nInterp = 0;
                    c.df = 0;
                    c.di = 0;
                    memset(c.fb, 0, sizeof(c.fb));
                    memset(c.fa, 0, sizeof(c.fa));
                    memset(c.ib, 0, sizeof(c.ib));
                    memset(c.ia, 0, sizeof(c.ia));
                    c.ch.assign(changes.begin() + i, changes.begin() + j + 1);
                    clusters.push_back(c);
                    i = j + 1;
                }
            }

            // 稳定性复检：250ms 后再读一次，仍在变的簇判为抖动噪声
            usleep(250000);
            {
                std::vector<uint8_t> win;
                for (size_t k = 0; k < clusters.size(); k++) {
                    ZYCluster &c = clusters[k];
                    size_t len = c.span;
                    if (c.firstOff + len > c.regionSize) len = c.regionSize - c.firstOff;
                    if (len == 0) { c.isVolatile = true; continue; }
                    win.resize(len);
                    if (!ZYMem::readBytes(c.regionAddr + c.firstOff, win.data(), len)) {
                        c.isVolatile = true;
                        continue;
                    }
                    for (size_t m = 0; m < c.ch.size(); m++) {
                        size_t rel = (size_t)(c.ch[m].off - (uint32_t)c.firstOff);
                        if (rel + 4 > len) { c.isVolatile = true; break; }
                        uint32_t now = 0;
                        memcpy(&now, win.data() + rel, 4);
                        if (now != c.ch[m].cur) { c.isVolatile = true; break; }
                    }
                }
            }

            // 解释与评分
            for (size_t k = 0; k < clusters.size(); k++) {
                ZYCluster &c = clusters[k];
                c.nInterp = (int)std::min<size_t>(3, c.ch.size());
                double sf = 0, si = 0;
                for (int m = 0; m < 3; m++) {
                    if (m < c.nInterp) {
                        memcpy(&c.fb[m], &c.ch[m].base, 4);
                        memcpy(&c.fa[m], &c.ch[m].cur, 4);
                        memcpy(&c.ib[m], &c.ch[m].base, 4);
                        memcpy(&c.ia[m], &c.ch[m].cur, 4);
                        double df = (double)c.fa[m] - (double)c.fb[m];
                        double di = (double)c.ia[m] - (double)c.ib[m];
                        sf += df * df;
                        si += di * di;
                    }
                }
                c.df = sqrt(sf);
                c.di = sqrt(si);

                int n = (int)c.ch.size();
                int s = 0;
                if (n >= 2 && n <= 4) s += 3;
                if (c.span <= 16) s += 2;
                if (n > 12) s -= 3;
                if (PosTriple(c.fb, c.nInterp) && PosTriple(c.fa, c.nInterp)) s += 3;
                if (c.df >= 0.5 && c.df <= 500.0) s += 3;
                if (c.di >= 100.0 && c.di <= 500000.0) s += 3;
                if (c.isVolatile) s -= 5;
                c.score = s;
            }

            std::stable_sort(clusters.begin(), clusters.end(),
                             [](const ZYCluster &a, const ZYCluster &b) { return a.score > b.score; });

            // 写 zy_diff.txt
            FILE *fd = fopen(cdiff, "w");
            size_t dumpCount = 0;
            if (fd) {
                fprintf(fd, "# ZhiyaoESP v%s 差分报告  clusters=%zu changedDwords=%zu\n",
                        ZY_VERSION.UTF8String, clusters.size(), totalChanged);
                std::vector<uint8_t> wb;
                std::vector<uint8_t> wc;
                for (size_t k = 0; k < clusters.size() && dumpCount < (size_t)kMaxDumpClusters; k++) {
                    const ZYCluster &c = clusters[k];
                    size_t start = (c.firstOff > (size_t)kWinBack) ? (c.firstOff - kWinBack) : 0;
                    size_t len = c.span + 2 * (size_t)kWinBack;
                    if (len > (size_t)kWinMax) len = (size_t)kWinMax;
                    if (start + len > c.regionSize) len = c.regionSize - start;
                    if (len < 8) continue;

                    wb.assign(len, 0);
                    wc.assign(len, 0);
                    bool okB = false;
                    if (fseeko(fp, (off_t)(c.fileOff + start), SEEK_SET) == 0) {
                        okB = (fread(wb.data(), 1, len, fp) == len);
                    }
                    bool okC = ZYMem::readBytes(c.regionAddr + start, wc.data(), len);

                    fprintf(fd, "=== cluster #%zu addr=0x%llx win=[0x%llx,+0x%zx) dwords=%zu span=%zu score=%d volatile=%d ===\n",
                            k, (unsigned long long)(c.regionAddr + c.firstOff),
                            (unsigned long long)(c.regionAddr + start), len,
                            c.ch.size(), c.span, c.score, c.isVolatile ? 1 : 0);
                    for (size_t m = 0; m < c.ch.size() && m < 32; m++) {
                        const ZYChange &ch = c.ch[m];
                        float fb, fa;
                        int32_t ib, ia;
                        memcpy(&fb, &ch.base, 4);
                        memcpy(&fa, &ch.cur, 4);
                        memcpy(&ib, &ch.base, 4);
                        memcpy(&ia, &ch.cur, 4);
                        fprintf(fd, "  +0x%04x base=%08x cur=%08x  f:%.4f->%.4f  i:%d->%d\n",
                                (unsigned)(ch.off - (uint32_t)start), ch.base, ch.cur, fb, fa, ib, ia);
                    }
                    if (okB) {
                        fprintf(fd, "-- baseline --\n");
                        fputs(HexDump(c.regionAddr + start, wb.data(), len).c_str(), fd);
                    } else {
                        fprintf(fd, "-- baseline unavailable --\n");
                    }
                    if (okC) {
                        fprintf(fd, "-- current --\n");
                        fputs(HexDump(c.regionAddr + start, wc.data(), len).c_str(), fd);
                    } else {
                        fprintf(fd, "-- current unavailable --\n");
                    }
                    dumpCount++;
                }
                fclose(fd);
            }
            fclose(fp);

            // 报告摘要
            NSMutableString *rep = [NSMutableString string];
            [rep appendString:@"==== [2] 移动抓取（字节级差分）====\n"];
            [rep appendFormat:@"mirrorEntries=%zu compared=%zu noisy=%zu failed=%zu changedDwords=%zu clusters=%zu cost=%.2fs\n",
             mirror.size(), regionsCompared, regionsNoisy, regionsFailed,
             totalChanged, clusters.size(), CFAbsoluteTimeGetCurrent() - t0];
            [rep appendFormat:@"diff file: Documents/zy_diff.txt（%zu 个簇，含基线+当前窗口）\n", dumpCount];

            ss->_topAddrs.clear();
            for (size_t k = 0; k < clusters.size() && k < (size_t)kTraceTop; k++) {
                ss->_topAddrs.push_back(clusters[k].regionAddr + clusters[k].firstOff);
            }
            for (size_t k = 0; k < clusters.size() && k < (size_t)kMaxSummary; k++) {
                const ZYCluster &c = clusters[k];
                [rep appendFormat:@"%2zu. addr=0x%llx dwords=%zu span=%zu score=%d vol=%d\n",
                 k + 1, (unsigned long long)(c.regionAddr + c.firstOff),
                 c.ch.size(), c.span, c.score, c.isVolatile ? 1 : 0];
                [rep appendFormat:@"    f: (%.3f,%.3f,%.3f) -> (%.3f,%.3f,%.3f)  df=%.3f\n",
                 c.fb[0], c.fb[1], c.fb[2], c.fa[0], c.fa[1], c.fa[2], c.df];
                [rep appendFormat:@"    i: (%d,%d,%d) -> (%d,%d,%d)  di=%.0f\n",
                 c.ib[0], c.ib[1], c.ib[2], c.ia[0], c.ia[1], c.ia[2], c.di];
            }
            [rep appendString:@"请把 Documents/zy_diff.txt 作为文件发给作者（剪贴板只放摘要）\n"];
            [ss appendReport:rep];

            [ss finish:[NSString stringWithFormat:@"② 完成：变化 dword %zu 个 / %zu 簇，已写 zy_diff.txt（%.2fs）",
                        totalChanged, clusters.size(), CFAbsoluteTimeGetCurrent() - t0]
               completion:completion];
        }
    });
}

#pragma mark - ③ 指针回溯

- (void)pointerTraceWithCompletion:(void (^)(NSString *))completion {
    if (self.busy) {
        if (completion) completion(@"正在处理中，请稍候…");
        return;
    }
    self.busy = YES;
    __weak ZYProbe *ws = self;
    dispatch_async(_q, ^{
        @autoreleasepool {
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
            ZYProbe *ss = ws;
            if (!ss) return;

            NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
            NSString *targetsPath = [docs stringByAppendingPathComponent:@"zy_targets.txt"];
            const char *ct = targetsPath.fileSystemRepresentation;

            std::vector<uintptr_t> targets;
            bool fromFile = false;
            if (ct) {
                targets = LoadTargets(ct);
                fromFile = !targets.empty();
            }
            if (targets.empty()) targets = ss->_topAddrs;
            if (targets.empty()) {
                [ss finish:@"③ 没有可回溯的地址：请先点 ②，或在 Documents/zy_targets.txt 里写地址" completion:completion];
                return;
            }
            if (targets.size() > (size_t)kTraceTop) targets.resize((size_t)kTraceTop);

            struct Range { uintptr_t lo, hi; };
            std::vector<Range> ranges;
            for (size_t i = 0; i < targets.size(); i++) {
                Range r;
                r.lo = (targets[i] > 0x400) ? (targets[i] - 0x400) : 0;
                r.hi = targets[i] + 0x40;
                ranges.push_back(r);
            }

            std::vector<ZYRegion> regions = CollectWritableRegions(false, NULL);
            std::vector<std::vector<ZYPtrHit> > hits(targets.size());
            std::vector<uint8_t> buf(kChunk + 16);
            size_t totalHits = 0;
            double scanned = 0;

            for (size_t r = 0; r < regions.size() && totalHits < kTraceTotalCap; r++) {
                const ZYRegion &rg = regions[r];
                size_t done = 0;
                while (done < rg.size && totalHits < kTraceTotalCap) {
                    size_t want = std::min(kChunk, rg.size - done);
                    size_t readLen = want + 8;
                    if (done + readLen > rg.size) readLen = rg.size - done;
                    if (readLen < 8) break;
                    if (!ZYMem::readBytes(rg.addr + done, buf.data(), readLen)) break;
                    scanned += MB(readLen);
                    for (size_t i = 0; i + 8 <= readLen; i += 8) {
                        uint64_t v = 0;
                        memcpy(&v, buf.data() + i, 8);
                        if (v < 0x100000000ull) continue;
                        for (size_t t = 0; t < ranges.size(); t++) {
                            if (v >= ranges[t].lo && v < ranges[t].hi) {
                                if (hits[t].size() < kMaxHitsPerTarget) {
                                    ZYPtrHit h;
                                    h.slot = (uint64_t)(rg.addr + done + i);
                                    h.val = v;
                                    hits[t].push_back(h);
                                    totalHits++;
                                }
                                break;
                            }
                        }
                    }
                    done += want;
                }
            }

            NSMutableString *rep = [NSMutableString string];
            [rep appendString:@"==== [3] 指针回溯 ====\n"];
            [rep appendFormat:@"targets=%zu (%@) hits=%zu scanned=%.1fMB cost=%.2fs\n",
             targets.size(), fromFile ? @"zy_targets.txt" : @"② Top 簇", totalHits,
             scanned, CFAbsoluteTimeGetCurrent() - t0];

            std::vector<uint8_t> win;
            for (size_t t = 0; t < targets.size(); t++) {
                [rep appendFormat:@"target#%zu addr=0x%llx hits=%zu\n",
                 t, (unsigned long long)targets[t], hits[t].size()];
                for (size_t h = 0; h < hits[t].size(); h++) {
                    [rep appendFormat:@"  slot=0x%llx -> 0x%llx (delta=%+lld)\n",
                     (unsigned long long)hits[t][h].slot,
                     (unsigned long long)hits[t][h].val,
                     (long long)hits[t][h].val - (long long)targets[t]];
                }
                if (hits[t].empty()) continue;
                uintptr_t slot = (uintptr_t)hits[t][0].slot;
                uintptr_t ws2 = (slot > 0x20) ? (slot - 0x20) : slot;
                win.assign(0x60, 0);
                if (ZYMem::readBytes(ws2, win.data(), 0x60)) {
                    [rep appendFormat:@"  near slot=0x%llx (-0x20..+0x40):\n", (unsigned long long)slot];
                    [rep appendString:[NSString stringWithUTF8String:HexDump(ws2, win.data(), 0x60).c_str()]];
                }
            }
            [ss appendReport:rep];

            [ss finish:[NSString stringWithFormat:@"③ 完成：%zu 个目标，命中 %zu 个指针（%.2fs）",
                        targets.size(), totalHits, CFAbsoluteTimeGetCurrent() - t0]
               completion:completion];
        }
    });
}

#pragma mark - ④ 地址转储

- (void)dumpTargetsWithCompletion:(void (^)(NSString *))completion {
    if (self.busy) {
        if (completion) completion(@"正在处理中，请稍候…");
        return;
    }
    self.busy = YES;
    __weak ZYProbe *ws = self;
    dispatch_async(_q, ^{
        @autoreleasepool {
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
            ZYProbe *ss = ws;
            if (!ss) return;

            NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
            NSString *targetsPath = [docs stringByAppendingPathComponent:@"zy_targets.txt"];
            NSString *dumpPath = [docs stringByAppendingPathComponent:@"zy_dump.txt"];
            NSString *rawPath = [docs stringByAppendingPathComponent:@"zy_raw.bin"];
            NSString *idxPath = [docs stringByAppendingPathComponent:@"zy_raw.idx"];
            const char *ct = targetsPath.fileSystemRepresentation;
            const char *cd = dumpPath.fileSystemRepresentation;
            const char *craw = rawPath.fileSystemRepresentation;
            const char *cidx = idxPath.fileSystemRepresentation;
            if (!ct || !cd) {
                [ss finish:@"④ 无法确定沙盒路径" completion:completion];
                return;
            }

            std::vector<uintptr_t> targets = LoadTargets(ct);
            if (targets.empty()) {
                [ss finish:@"④ Documents/zy_targets.txt 里没有地址（每行一个十六进制地址）" completion:completion];
                return;
            }
            if (targets.size() > 64) targets.resize(64);

            std::vector<ZYMirrorEntry> mirror;
            bool hasMirror = (cidx != NULL) && LoadMirrorIndex(cidx, mirror);
            FILE *fp = (hasMirror && craw) ? fopen(craw, "rb") : NULL;

            FILE *fd = fopen(cd, "w");
            if (!fd) {
                if (fp) fclose(fp);
                [ss finish:@"④ 无法写入 Documents/zy_dump.txt" completion:completion];
                return;
            }
            fprintf(fd, "# ZhiyaoESP v%s 地址转储  targets=%zu len=0x%x\n",
                    ZY_VERSION.UTF8String, targets.size(), kDumpLen);

            std::vector<uint8_t> cur;
            std::vector<uint8_t> base;
            size_t withBase = 0;
            for (size_t i = 0; i < targets.size(); i++) {
                uintptr_t a = targets[i];
                uintptr_t start = (a > (uintptr_t)(kDumpLen / 2)) ? (a - kDumpLen / 2) : a;
                cur.assign(kDumpLen, 0);
                bool okC = ZYMem::readBytes(start, cur.data(), kDumpLen);
                fprintf(fd, "=== target #%zu addr=0x%llx win=[0x%llx,+0x%x) ===\n",
                        i, (unsigned long long)a, (unsigned long long)start, kDumpLen);
                if (okC) {
                    fprintf(fd, "-- current --\n");
                    fputs(HexDump(start, cur.data(), kDumpLen).c_str(), fd);
                } else {
                    fprintf(fd, "-- current unavailable --\n");
                }

                const ZYMirrorEntry *me = hasMirror ? FindEntry(mirror, a) : NULL;
                if (me && fp) {
                    uintptr_t off = start - me->addr;
                    size_t len = (size_t)kDumpLen;
                    if (off + len > me->size) len = me->size - (size_t)off;
                    base.assign(len, 0);
                    if (fseeko(fp, (off_t)(me->fileOff + off), SEEK_SET) == 0 &&
                        fread(base.data(), 1, len, fp) == len) {
                        fprintf(fd, "-- baseline --\n");
                        fputs(HexDump(start, base.data(), len).c_str(), fd);
                        withBase++;
                    }
                }
            }
            fclose(fd);
            if (fp) fclose(fp);

            NSMutableString *rep = [NSMutableString string];
            [rep appendString:@"==== [4] 地址转储 ====\n"];
            [rep appendFormat:@"targets=%zu withBaseline=%zu len=0x%x cost=%.2fs\n",
             targets.size(), withBase, kDumpLen, CFAbsoluteTimeGetCurrent() - t0];
            [rep appendString:@"文件：Documents/zy_dump.txt（含基线+当前窗口）\n"];
            [ss appendReport:rep];

            [ss finish:[NSString stringWithFormat:@"④ 完成：%zu 个地址（%zu 个带基线），已写 zy_dump.txt",
                        targets.size(), withBase]
               completion:completion];
        }
    });
}

@end
