//
//  ZYLog.h
//  知遥·王者透视 —— 更新日志数据与运行日志
//

#pragma once
#import <Foundation/Foundation.h>

NSArray<NSDictionary *> *ZYChangeLog(void);
void ZYLog(NSString *fmt, ...);
