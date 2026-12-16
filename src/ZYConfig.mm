//
//  ZYConfig.mm
//  知遥·王者透视 —— 配置读取（v1.1.3 起优先读沙盒 Documents/ZYOffsets.plist）
//
//  配置查找顺序：
//    1) $HOME/Documents/ZYOffsets.plist   （首次启动自动生成模板，用 Filza 直接编辑）
//    2) $HOME/Library/ZYOffsets.plist
//    3) .app/ZYOffsets.plist              （注入器/整包 IPA 时附带）
//  巨魔注入器只能注入 dylib、不能注入 plist，所以默认走沙盒路径。
//

#import "ZYConfig.h"
#import "ZYLog.h"
#import <Foundation/Foundation.h>
#include <string.h>

ZYOffsets gZYOff;

static void ZYConfigFactory(ZYOffsets *o) {
    memset(o, 0, sizeof(*o));
    strncpy(o->imageName, "UnityFramework", sizeof(o->imageName) - 1);
    o->patLocalPlayer[0] = 0;
    o->patHeroList[0] = 0;
    o->patMatrix[0] = 0;

    o->off_listStart = 0;
    o->off_listStride = 8;
    o->maxEntities = 12;
    o->off_heroPtr = 0;
    o->heroSlotIsPtr = 1;
    o->off_listCount = 0;

    o->off_pos = 0x00;
    o->off_hp = 0x10;
    o->off_hpMax = 0x14;
    o->off_team = 0x18;
    o->off_heroId = 0x20;
    o->off_teamLocal = 0x18;
    o->blockSize = 0x400;

    o->matrixRowMajor = 0;
    o->flipY = 0;
    o->entityHeight = 1.75f;

    o->demoMode = -1;
    o->autostart = 1;
    o->stage = 0;
    o->probeAllRegions = 0;
    o->liveScan = 1;
    o->espNodeAll = 0;
}

// 用当前（默认）参数生成可编辑模板
static NSDictionary *ZYTemplateFromOffsets(const ZYOffsets *o) {
    return @{
        @"imageName": [NSString stringWithUTF8String:o->imageName] ?: @"UnityFramework",
        @"patLocalPlayer": [NSString stringWithUTF8String:o->patLocalPlayer] ?: @"",
        @"patHeroList": [NSString stringWithUTF8String:o->patHeroList] ?: @"",
        @"patMatrix": [NSString stringWithUTF8String:o->patMatrix] ?: @"",

        @"off_listStart": @(o->off_listStart),
        @"off_listStride": @(o->off_listStride),
        @"off_listCount": @(o->off_listCount),
        @"maxEntities": @(o->maxEntities),
        @"off_heroPtr": @(o->off_heroPtr),
        @"heroSlotIsPtr": @(o->heroSlotIsPtr),

        @"off_pos": @(o->off_pos),
        @"off_hp": @(o->off_hp),
        @"off_hpMax": @(o->off_hpMax),
        @"off_team": @(o->off_team),
        @"off_heroId": @(o->off_heroId),
        @"off_teamLocal": @(o->off_teamLocal),
        @"blockSize": @(o->blockSize),

        @"matrixRowMajor": @(o->matrixRowMajor),
        @"flipY": @(o->flipY),
        @"entityHeight": @(o->entityHeight),

        @"demoMode": @(o->demoMode),
        @"autostart": @(o->autostart),
        @"stage": @(o->stage),
        @"probeAllRegions": @(o->probeAllRegions),
        @"liveScan": @(o->liveScan),
        @"espNodeAll": @(o->espNodeAll),
    };
}

static NSString *ZYConfigResolvePath(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *home = NSHomeDirectory();
    if (home.length == 0) return nil;

    NSString *docs = [home stringByAppendingPathComponent:@"Documents"];
    NSString *docPath = [docs stringByAppendingPathComponent:@"ZYOffsets.plist"];
    if ([fm fileExistsAtPath:docPath]) return docPath;

    NSString *libPath = [home stringByAppendingPathComponent:@"Library/ZYOffsets.plist"];
    if ([fm fileExistsAtPath:libPath]) return libPath;

    NSString *bundled = [[NSBundle mainBundle] pathForResource:@"ZYOffsets" ofType:@"plist"];
    if (bundled) return bundled;

    // 首次运行：在沙盒 Documents 生成一份模板，方便用 Filza 直接改
    if (![fm fileExistsAtPath:docs]) {
        [fm createDirectoryAtPath:docs withIntermediateDirectories:YES attributes:nil error:nil];
    }
    NSDictionary *tpl = ZYTemplateFromOffsets(&gZYOff);
    if ([tpl writeToFile:docPath atomically:YES]) {
        ZYBootMark("config: template created at %s", docPath.UTF8String ?: "?");
        return docPath;
    }
    return nil;
}

void ZYConfigLoad(void) {
    ZYConfigFactory(&gZYOff);

    NSString *path = ZYConfigResolvePath();
    if (!path) {
        ZYBootMark("config: no plist, using built-in defaults");
        return;
    }
    ZYBootMark("config file: %s", path.UTF8String ?: "?");

    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
    if (![d isKindOfClass:[NSDictionary class]]) {
        ZYBootMark("config: plist parse failed, using defaults");
        return;
    }

#define ZY_STR(key) \
    do { id _v = d[@#key]; if ([_v isKindOfClass:[NSString class]]) { \
        strncpy(gZYOff.key, [(NSString *)_v UTF8String], sizeof(gZYOff.key) - 1); \
        gZYOff.key[sizeof(gZYOff.key) - 1] = 0; } } while (0)

#define ZY_U32(key) \
    do { id _v = d[@#key]; if ([_v isKindOfClass:[NSNumber class]]) \
        gZYOff.key = (uint32_t)[(NSNumber *)_v unsignedIntValue]; } while (0)

#define ZY_F32(key) \
    do { id _v = d[@#key]; if ([_v isKindOfClass:[NSNumber class]]) \
        gZYOff.key = [(NSNumber *)_v floatValue]; } while (0)

    ZY_STR(imageName);
    ZY_STR(patLocalPlayer);
    ZY_STR(patHeroList);
    ZY_STR(patMatrix);

    ZY_U32(off_listStart);
    ZY_U32(off_listStride);
    ZY_U32(maxEntities);
    ZY_U32(off_heroPtr);
    ZY_U32(heroSlotIsPtr);
    ZY_U32(off_listCount);

    ZY_U32(off_pos);
    ZY_U32(off_hp);
    ZY_U32(off_hpMax);
    ZY_U32(off_team);
    ZY_U32(off_heroId);
    ZY_U32(off_teamLocal);
    ZY_U32(blockSize);

    ZY_U32(matrixRowMajor);
    ZY_U32(flipY);
    ZY_F32(entityHeight);
    ZY_U32(autostart);
    ZY_U32(stage);
    ZY_U32(probeAllRegions);
    ZY_U32(liveScan);
    ZY_U32(espNodeAll);

    {
        id _v = d[@"demoMode"];
        if ([_v isKindOfClass:[NSNumber class]]) gZYOff.demoMode = (int32_t)[(NSNumber *)_v intValue];
    }

#undef ZY_STR
#undef ZY_U32
#undef ZY_F32

    if (gZYOff.maxEntities == 0) gZYOff.maxEntities = 12;
    if (gZYOff.blockSize == 0) gZYOff.blockSize = 0x400;
    if (gZYOff.entityHeight <= 0.1f || gZYOff.entityHeight > 10.0f) gZYOff.entityHeight = 1.75f;
    gZYOff.autostart = gZYOff.autostart ? 1u : 0u;
    if (gZYOff.stage > 3) gZYOff.stage = 0;
    gZYOff.liveScan = gZYOff.liveScan ? 1u : 0u;
    gZYOff.espNodeAll = gZYOff.espNodeAll ? 1u : 0u;
}
