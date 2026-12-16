//
//  ZYProbe.h
//  知遥·王者透视 —— 内存抓取工具（环境报告 / 原始镜像 / 差分比对 / 指针回溯 / 地址转储）
//
//  v1.2.0 起改为「字节级差分」：不再依赖「坐标一定是 float 三元组」的假设，
//  ① 把可写内存整段镜像到沙盒，② 与镜像逐字节比对，找出真正发生变化的字段，
//  再用「二次读取稳定性」过滤掉动画/粒子等持续抖动的噪声。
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

/// 1. 站立采样：把可写内存整段镜像到 Documents/zy_raw.bin（+ zy_raw.idx 索引）
- (void)takeSnapshotWithCompletion:(void (^)(NSString *summary))completion;

/// 2. 移动抓取：与镜像逐字节比对，输出变化簇到 Documents/zy_diff.txt
- (void)captureMovedWithCompletion:(void (^)(NSString *summary))completion;

/// 3. 指针回溯：在可写内存中搜索指向候选结构的指针
- (void)pointerTraceWithCompletion:(void (^)(NSString *summary))completion;

/// 4. 地址转储：读取 Documents/zy_targets.txt 里的地址，导出基线+当前窗口到 zy_dump.txt
- (void)dumpTargetsWithCompletion:(void (^)(NSString *summary))completion;

/// 清空报告与缓存
- (void)clearReport;
@end
