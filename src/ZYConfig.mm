//
//  ZYConfig.mm
//  知遥·王者透视
//

#import "ZYConfig.h"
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
}

void ZYConfigLoad(void) {
    ZYConfigFactory(&gZYOff);

    NSString *path = [[NSBundle mainBundle] pathForResource:@"ZYOffsets" ofType:@"plist"];
    if (!path) return;
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
    if (![d isKindOfClass:[NSDictionary class]]) return;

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
}
