//
//  ZYProbe.h
//  知遥·王者透视 —— 内存抓取工具（环境报告 / 站立采样 / 移动比对 / 指针回溯）
//
//  用途：在真实游戏进程里采集候选结构数据，生成纯文本报告，
//        一键复制后发给作者（知遥），用于离线定位实体偏移与特征码。
//

#pragma once
#import <UIKit/UIKit.h>

@interface ZYProbe : NSObject
+ (instancetype)shared;

/// 已累积的文本报告（主线程读写）
@property (nonatomic, copy, readonly) NSString *lastReport;
@property (nonatomic, assign, readonly) BOOL busy;

/// 0. 环境报告：设备、系统、应用内镜像基址与大小
- (void)environmentReportWithCompletion:(void (^)(NSString *summary))completion;

/// 1. 站立采样：扫描可写内存，记录候选坐标（浮点三元组）
- (void)takeSnapshotWithCompletion:(void (^)(NSString *summary))completion;

/// 2. 移动抓取：与基线比对，输出发生位移的候选及其邻近血量/阵营/编号线索
- (void)captureMovedWithCompletion:(void (^)(NSString *summary))completion;

/// 3. 指针回溯：在可写内存中搜索指向候选结构的指针
- (void)pointerTraceWithCompletion:(void (^)(NSString *summary))completion;

/// 清空报告与缓存
- (void)clearReport;
@end
