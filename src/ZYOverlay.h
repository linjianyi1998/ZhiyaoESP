//
//  ZYOverlay.h
//  知遥·王者透视 —— 悬浮窗总控（ESP 画布 + 控制面板 + 悬浮球）
//

#pragma once
#import <UIKit/UIKit.h>

@interface ZYOverlay : NSObject
+ (instancetype)shared;
- (void)install;
@end
