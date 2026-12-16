//
//  ZYGame.h
//  知遥·王者透视 —— 后台采样（30Hz），输出屏幕坐标快照
//

#pragma once
#import <UIKit/UIKit.h>
#include <vector>

struct ZYVec3 {
    float x, y, z;
};

struct ZYEntity {
    ZYVec3 pos;
    float hp;
    float hpMax;
    int team;
    int heroId;
    float dist;
    CGRect rect;      // 屏幕方框（点）
    CGPoint feet;     // 脚底（点）
    CGPoint head;     // 头顶（点）
    bool onScreen;
    bool isLocal;

    ZYEntity()
        : pos{0, 0, 0}, hp(0), hpMax(0), team(0), heroId(0), dist(0),
          rect(CGRectZero), feet(CGPointZero), head(CGPointZero),
          onScreen(false), isLocal(false) {}
};

struct ZYSnapshot {
    bool ok;
    bool demo;
    bool live;       // 实时扫描模式（无需特征码）
    int64_t tick;
    int localTeam;
    CGSize screen;
    double sampleMs;
    std::vector<ZYEntity> entities;

    ZYSnapshot()
        : ok(false), demo(false), live(false), tick(0), localTeam(-1),
          screen(CGSizeZero), sampleMs(0) {}
};

@interface ZYGame : NSObject
@property (nonatomic, assign) CGSize screenSize; // 主线程写入（UIKit 点坐标）
+ (instancetype)shared;
- (void)start;
- (ZYSnapshot)snapshot;
@end
