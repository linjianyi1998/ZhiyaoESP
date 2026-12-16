//
//  ZYGame.mm
//  知遥·王者透视 —— 采样线程 + 投影 + 演示数据
//

#import "ZYGame.h"
#import "ZYConfig.h"
#import "ZYMemory.h"
#import "ZYSettings.h"
#import "ZYLog.h"
#import "ZYLive.h"

#import <os/lock.h>
#import <dispatch/dispatch.h>
#include <math.h>
#include <algorithm>
#include <vector>

#define ZY_PI 3.14159265358979323846

static inline bool ZYFinite(float v) {
    return isfinite(v) && fabsf(v) < 1.0e6f;
}

struct ZYProj {
    float x, y, w;
    bool valid;
};

// 世界坐标 → NDC（clip.xy / clip.w）。w 近似为相机空间深度（米）
static ZYProj ZYProject(const float *m, bool rowMajor, ZYVec3 p) {
    ZYProj r = {0, 0, 0, false};
    float cx, cy, cw;
    if (!rowMajor) {
        // 列主序（Unity / OpenGL）：clip = M * v
        cx = m[0] * p.x + m[4] * p.y + m[8] * p.z + m[12];
        cy = m[1] * p.x + m[5] * p.y + m[9] * p.z + m[13];
        cw = m[3] * p.x + m[7] * p.y + m[11] * p.z + m[15];
    } else {
        // 行主序存储的 M * v（等价于列主序转置）
        cx = m[0] * p.x + m[1] * p.y + m[2] * p.z + m[3];
        cy = m[4] * p.x + m[5] * p.y + m[6] * p.z + m[7];
        cw = m[12] * p.x + m[13] * p.y + m[14] * p.z + m[15];
    }
    if (!ZYFinite(cx) || !ZYFinite(cy) || !ZYFinite(cw)) return r;
    if (cw <= 0.001f) return r;
    r.x = cx / cw;
    r.y = cy / cw;
    r.w = cw;
    r.valid = true;
    return r;
}

@interface ZYGame () {
    os_unfair_lock _lock;
    ZYSnapshot _snap;
    dispatch_source_t _timer;
    uintptr_t _addrMatrix;
    uintptr_t _addrList;
    uintptr_t _addrLocal;
    int _tick;
    int _failCount;
}
@end

@implementation ZYGame

+ (instancetype)shared {
    static ZYGame *ins;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ins = [[ZYGame alloc] init];
    });
    return ins;
}

- (instancetype)init {
    if ((self = [super init])) {
        // 对象内存已清零，os_unfair_lock 零值即 OS_UNFAIR_LOCK_INIT
        _screenSize = CGSizeZero;
        _addrMatrix = 0;
        _addrList = 0;
        _addrLocal = 0;
        _tick = 0;
        _failCount = 0;
    }
    return self;
}

- (void)start {
    if (_timer) return;
    dispatch_queue_t q = dispatch_queue_create("com.zhiyao.esp.sampler", DISPATCH_QUEUE_SERIAL);
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    if (!_timer) return;
    dispatch_source_set_timer(_timer,
                              dispatch_time(DISPATCH_TIME_NOW, 0),
                              33ull * NSEC_PER_MSEC,
                              5ull * NSEC_PER_MSEC);
    __weak ZYGame *ws = self;
    dispatch_source_set_event_handler(_timer, ^{
        [ws sampleOnce];
    });
    dispatch_resume(_timer);
}

- (ZYSnapshot)snapshot {
    os_unfair_lock_lock(&_lock);
    ZYSnapshot s = _snap;
    os_unfair_lock_unlock(&_lock);
    return s;
}

- (void)sampleOnce {
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    ZYSettings *st = [ZYSettings shared];

    ZYSnapshot snap;
    snap.demo = st.demo;
    snap.tick = ++_tick;

    CGSize screen = self.screenSize;
    if (screen.width < 10.0 || screen.height < 10.0) {
        // 后台线程不调用 UIScreen（UIKit 主线程约束），用兜底尺寸，Overlay 布局后会回填真实尺寸
        screen = CGSizeMake(393.0, 852.0);
    }
    snap.screen = screen;

    if (snap.demo) {
        [self sampleDemo:&snap screen:screen];
    } else if (gZYOff.liveScan && gZYOff.patHeroList[0] == 0 && gZYOff.patMatrix[0] == 0) {
        [[ZYLive shared] sample:&snap screen:screen];
    } else {
        [self sampleReal:&snap screen:screen];
    }

    snap.sampleMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0;

    static int sFirstSample = 0;
    if (sFirstSample == 0) {
        sFirstSample = 1;
        ZYBootMark("game: first sample demo=%d ok=%d entities=%zu",
                   snap.demo ? 1 : 0, snap.ok ? 1 : 0, snap.entities.size());
    }

    os_unfair_lock_lock(&_lock);
    _snap = snap;
    os_unfair_lock_unlock(&_lock);
}

#pragma mark - 演示模式

- (void)sampleDemo:(ZYSnapshot *)snap screen:(CGSize)screen {
    double t = CFAbsoluteTimeGetCurrent();
    float f = (float)screen.height * 0.78f;
    float cx = (float)screen.width * 0.5f;
    float cy = (float)screen.height * 0.5f;
    float eh = gZYOff.entityHeight > 0.2f ? gZYOff.entityHeight : 1.75f;

    const int N = 6;
    for (int i = 0; i < N; i++) {
        float ph = (float)(t * 0.45 + i * (ZY_PI * 2.0 / N));
        float wx = sinf(ph) * (2.4f + i * 0.55f);
        float wz = 13.0f + i * 2.4f + sinf((float)(t * 0.6 + i)) * 2.0f;
        float scale = f / wz;

        float groundY = cy + 1.5f * scale;
        float boxH = eh * scale;
        float boxW = boxH * 0.55f;
        float bx = cx + wx * scale;

        ZYEntity e;
        e.pos = {wx, 0.0f, wz};
        e.hpMax = 100.0f;
        e.hp = (i % 3 == 0) ? (35.0f + 60.0f * fabsf(sinf((float)t + i))) : 100.0f;
        e.team = (i == 0) ? 0 : 1;   // 0 号为模拟队友，用于验证“显示队友”开关
        e.heroId = 100 + i * 7;
        e.dist = wz;
        e.feet = CGPointMake(bx, groundY);
        e.head = CGPointMake(bx, groundY - boxH);
        e.rect = CGRectMake(bx - boxW * 0.5f, groundY - boxH, boxW, boxH);
        e.onScreen = YES;
        e.isLocal = NO;
        snap->entities.push_back(e);
    }
    snap->localTeam = 0;
    snap->ok = YES;
}

#pragma mark - 真实数据

- (void)resolveAddresses {
    if (!_addrMatrix && gZYOff.patMatrix[0]) {
        _addrMatrix = ZYMem::resolvePattern(gZYOff.imageName, gZYOff.patMatrix);
    }
    if (!_addrList && gZYOff.patHeroList[0]) {
        _addrList = ZYMem::resolvePattern(gZYOff.imageName, gZYOff.patHeroList);
    }
    if (!_addrLocal && gZYOff.patLocalPlayer[0]) {
        _addrLocal = ZYMem::resolvePattern(gZYOff.imageName, gZYOff.patLocalPlayer);
    }
}

- (void)sampleReal:(ZYSnapshot *)snap screen:(CGSize)screen {
    if (!_addrMatrix || !_addrList) {
        // 约每 3 秒重试一次，避免每帧全镜像扫描
        if (_failCount == 0 || (_tick % 90) == 0) {
            [self resolveAddresses];
        }
        if (!_addrMatrix || !_addrList) {
            _failCount++;
            return;
        }
    }

    float m[16];
    if (!ZYMem::readBytes(_addrMatrix, m, sizeof(m))) return;
    float norm = 0;
    for (int i = 0; i < 16; i++) {
        if (!ZYFinite(m[i])) return;
        norm += fabsf(m[i]);
    }
    if (norm < 1.0e-4f) return;

    int localTeam = -1;
    uintptr_t local = 0;
    if (_addrLocal && ZYMem::read(_addrLocal, local) && local > 0x1000 && local < 0x8000000000ull) {
        localTeam = ZYMem::readOr<int32_t>((uintptr_t)local + gZYOff.off_teamLocal, -1);
    }

    uintptr_t list = 0;
    if (!ZYMem::read(_addrList, list) || list < 0x1000) return;

    uint32_t count = gZYOff.maxEntities ? gZYOff.maxEntities : 12;
    if (count > 64) count = 64;
    if (gZYOff.off_listCount) {
        int32_t c = ZYMem::readOr<int32_t>(list + gZYOff.off_listCount, 0);
        if (c > 0 && c < (int32_t)count) count = (uint32_t)c;
    }

    uint32_t req = 0;
    req = MAX(req, gZYOff.off_pos + 12);
    req = MAX(req, gZYOff.off_hp + 4);
    req = MAX(req, gZYOff.off_hpMax + 4);
    req = MAX(req, gZYOff.off_team + 4);
    req = MAX(req, gZYOff.off_heroId + 4);
    uint32_t need = gZYOff.blockSize ? gZYOff.blockSize : 0x400;
    if (need < req) need = req;
    if (need > 0x2000) need = 0x2000;
    if (need < req) {
        ZYLog(@"blockSize(%u) 小于字段所需大小(%u)，请调大 ZYOffsets.plist 的 blockSize", need, req);
        return;
    }
    std::vector<uint8_t> buf(need);

    bool rowMajor = gZYOff.matrixRowMajor != 0;
    bool flipY = gZYOff.flipY != 0;
    float eh = gZYOff.entityHeight > 0.2f ? gZYOff.entityHeight : 1.75f;
    float sw = (float)screen.width;
    float sh = (float)screen.height;

    for (uint32_t i = 0; i < count; i++) {
        uintptr_t slot = list + gZYOff.off_listStart + (uintptr_t)i * gZYOff.off_listStride;
        uintptr_t ent = 0;
        if (gZYOff.heroSlotIsPtr) {
            uintptr_t holder = slot + gZYOff.off_heroPtr;
            if (!ZYMem::read(holder, ent) || ent < 0x10000) continue;
        } else {
            ent = slot + gZYOff.off_heroPtr;
            if (ent < 0x10000) continue;
        }
        if (!ZYMem::readBytes(ent, buf.data(), need)) continue;

        ZYEntity e;
        float px, py, pz;
        memcpy(&px, buf.data() + gZYOff.off_pos, 4);
        memcpy(&py, buf.data() + gZYOff.off_pos + 4, 4);
        memcpy(&pz, buf.data() + gZYOff.off_pos + 8, 4);
        if (!ZYFinite(px) || !ZYFinite(py) || !ZYFinite(pz)) continue;
        e.pos = {px, py, pz};

        memcpy(&e.hp, buf.data() + gZYOff.off_hp, 4);
        memcpy(&e.hpMax, buf.data() + gZYOff.off_hpMax, 4);
        memcpy(&e.team, buf.data() + gZYOff.off_team, 4);
        memcpy(&e.heroId, buf.data() + gZYOff.off_heroId, 4);
        if (!ZYFinite(e.hp)) e.hp = 0;
        if (!ZYFinite(e.hpMax) || e.hpMax <= 0.0f) e.hpMax = 100.0f;

        ZYProj pf = ZYProject(m, rowMajor, e.pos);
        if (!pf.valid) continue;
        ZYVec3 top = {e.pos.x, e.pos.y + eh, e.pos.z};
        ZYProj ph = ZYProject(m, rowMajor, top);
        if (!ph.valid) continue;

        float nx = pf.x;
        float ny = pf.y;
        float nyHead = ph.y;
        if (flipY) {
            ny = -ny;
            nyHead = -nyHead;
        }
        if (nx < -1.35f || nx > 1.35f || ny < -1.35f || ny > 1.35f) continue;

        float sx = (nx * 0.5f + 0.5f) * sw;
        float feetY = (1.0f - (ny * 0.5f + 0.5f)) * sh;
        float headY = (1.0f - (nyHead * 0.5f + 0.5f)) * sh;
        float h = feetY - headY;
        if (h < 2.0f || h > sh * 1.6f) continue;
        float w = h * 0.55f;

        e.dist = pf.w;
        e.feet = CGPointMake(sx, feetY);
        e.head = CGPointMake(sx, headY);
        e.rect = CGRectMake(sx - w * 0.5f, headY, w, h);
        e.onScreen = YES;
        e.isLocal = (local != 0 && ent == (uintptr_t)local);

        snap->entities.push_back(e);
    }

    snap->localTeam = localTeam;
    snap->ok = YES;
    _failCount = 0;
}

@end
