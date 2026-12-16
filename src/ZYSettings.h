//
//  ZYSettings.h
//  知遥·王者透视 —— 运行时开关（NSUserDefaults 持久化）
//

#pragma once
#import <UIKit/UIKit.h>

@interface ZYSettings : NSObject
@property (nonatomic, assign) BOOL master;     // 总开关
@property (nonatomic, assign) BOOL box;        // 方框
@property (nonatomic, assign) BOOL snapline;   // 射线
@property (nonatomic, assign) BOOL health;     // 血量条
@property (nonatomic, assign) BOOL distance;   // 距离
@property (nonatomic, assign) BOOL heroLabel;  // 英雄编号
@property (nonatomic, assign) BOOL teammates;  // 显示队友
@property (nonatomic, assign) BOOL demo;       // 演示模式
@property (nonatomic, assign) CGFloat maxDist;   // 视野范围（米）
@property (nonatomic, assign) CGFloat lineWidth; // 方框线宽

+ (instancetype)shared;
- (void)synchronize;
- (void)resetDefaults;
@end
