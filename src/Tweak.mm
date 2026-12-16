//
//  Tweak.mm
//  知遥·王者透视 —— dylib 入口（v1.1.1：构造函数只写启动痕迹 + 延迟初始化）
//

#import <UIKit/UIKit.h>
#import <dispatch/dispatch.h>
#import <unistd.h>
#import "ZYConfig.h"
#import "ZYGame.h"
#import "ZYOverlay.h"
#import "ZYLog.h"

__attribute__((constructor))
static void ZYTweakEntry(void) {
    // 1) 构造函数里只做 POSIX 写日志，不碰 UIKit / NSBundle / 大对象，降低早期崩溃风险
    ZYBootMark("ctor enter: pid=%d", (int)getpid());

    dispatch_async(dispatch_get_main_queue(), ^{
        ZYBootMark("main queue block enter");
        ZYInstallCrashHandler();
        ZYBootMark("crash handler installed");
        // 2) 等 UIApplication / 首帧稳定后再初始化（0.25s）
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            @autoreleasepool {
                ZYConfigLoad();
                ZYBootMark("config loaded: image=%s patHero=%d demoMode=%d autostart=%u",
                           gZYOff.imageName,
                           gZYOff.patHeroList[0] ? 1 : 0,
                           (int)gZYOff.demoMode,
                           gZYOff.autostart);
                ZYLog(@"ZhiyaoESP v%@ (%@) loaded · by %@", ZY_VERSION, ZY_BUILD, ZY_AUTHOR);

                if (!gZYOff.autostart) {
                    ZYBootMark("autostart=0 -> skip game/overlay (safe mode)");
                    return;
                }

                [[ZYGame shared] start];
                ZYBootMark("game sampler started");

                [[ZYOverlay shared] install];
                ZYBootMark("overlay install returned");
            }
        });
    });
}
