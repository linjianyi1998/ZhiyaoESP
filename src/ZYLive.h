//
//  ZYLive.h
//  知遥·王者透视 —— 实时扫描模式（无需特征码）
//
//  v1.3.0：基于真机差分抓取定位到的两组结构，直接在运行时扫描并绘制：
//    * 视图投影矩阵（VP）：4x4 float，行正交 + 行模长符合投影矩阵特征
//    * 节点数组：24 字节元素 {ptr, int32 type, int32 flag, double state}，
//      ptr 指向变换子结构，坐标在 ptr + 0x38（float x,y,z,w=1.0）
//

#pragma once
#import <UIKit/UIKit.h>
#import "ZYGame.h"

@interface ZYLive : NSObject
+ (instancetype)shared;

@property (nonatomic, assign, readonly) uintptr_t vpAddr;      // VP 矩阵地址（0 = 未找到）
@property (nonatomic, assign, readonly) uintptr_t nodeAddr;    // 节点数组地址
@property (nonatomic, assign, readonly) int nodeCount;         // 元素个数
@property (nonatomic, assign, readonly) int scanAttempts;      // 扫描次数
@property (nonatomic, assign, readonly) double lastScanMs;     // 最近一次扫描耗时
@property (nonatomic, assign, readonly) int lastNodeValid;     // 最近一次采样里有效坐标数

/// 扫描内存定位 VP 与节点数组（内部按间隔节流，失败返回 NO）
- (BOOL)resolveIfNeeded;

/// 采样一帧：读取节点数组 → 坐标 → 投影 → 填充快照
- (void)sample:(ZYSnapshot *)snap screen:(CGSize)screen;

@end
