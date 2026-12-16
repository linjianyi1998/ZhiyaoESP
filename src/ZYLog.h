//
//  ZYLog.h
//  知遥·王者透视 —— 更新日志数据与运行日志
//

#pragma once
#import <Foundation/Foundation.h>

NSArray<NSDictionary *> *ZYChangeLog(void);
void ZYLog(NSString *fmt, ...);

// 启动自检日志：纯 POSIX 追加到 $HOME/Documents/zy_boot.log（每次启动进程清空重建）
// 可在构造函数/任意线程安全调用，不依赖 Foundation 初始化
void ZYBootMark(const char *fmt, ...);

// 安装崩溃捕获：信号 (SIGSEGV/SIGBUS/SIGABRT/SIGILL/SIGTRAP/SIGFPE) 与未捕获 NSException
// 崩溃现场堆栈会直接追加写入 zy_boot.log，便于无 .ips 时定位
void ZYInstallCrashHandler(void);
