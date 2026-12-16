//
//  Tweak.mm
//  知遥·王者透视 —— dylib 入口
//

#import <UIKit/UIKit.h>
#import "ZYConfig.h"
#import "ZYGame.h"
#import "ZYOverlay.h"
#import "ZYLog.h"

__attribute__((constructor))
static void ZYTweakEntry(void) {
    @autoreleasepool {
        ZYConfigLoad();
        ZYLog(@"ZhiyaoESP v%@ (%@) loaded · by %@", ZY_VERSION, ZY_BUILD, ZY_AUTHOR);
        dispatch_async(dispatch_get_main_queue(), ^{
            [[ZYGame shared] start];
            [[ZYOverlay shared] install];
        });
    }
}
