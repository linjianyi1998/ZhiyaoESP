//
//  ZYConfig.h
//  知遥·王者透视 (ZhiyaoESP)
//  Author: 知遥 (@linjianyi1998)
//
//  所有可调参数与偏移量集中在这里。
//  运行期会被 .app 内的 ZYOffsets.plist 覆盖（存在即覆盖，无需重新编译）。
//

#pragma once
#include <stdint.h>
#include <stddef.h>

#define ZY_NAME     @"知遥·王者透视"
#define ZY_VERSION  @"1.3.0"
#define ZY_BUILD    @"20261216"
#define ZY_AUTHOR   @"知遥"
#define ZY_GITHUB   @"linjianyi1998"

typedef struct ZYOffsets {
    // ---- 目标模块 ----
    char imageName[64];         // 主模块名: "UnityFramework" / "sgame" 等

    // ---- IDA 风格特征码（例: "48 8B 05 ? ? ? ? 48 8B 88"）----
    char patLocalPlayer[256];   // 命中“全局指针”本身：该地址存放 本地玩家指针
    char patHeroList[256];      // 命中“全局指针”本身：该地址存放 英雄列表指针
    char patMatrix[256];        // 命中“视图投影矩阵”数据本身（16 个 float）

    // ---- 英雄列表遍历 ----
    uint32_t off_listStart;     // 列表对象 -> 第 0 个槽位
    uint32_t off_listStride;    // 槽位步长（字节）
    uint32_t maxEntities;       // 最大遍历数量
    uint32_t off_heroPtr;       // 槽位 -> 实体（heroSlotIsPtr=1 时为指针字段偏移；=0 时直接加到槽位地址）
    uint32_t heroSlotIsPtr;     // 1: 槽位里存的是实体指针  0: 槽位内联实体
    uint32_t off_listCount;     // 列表对象内的数量字段偏移（0 = 不使用，固定按 maxEntities 遍历）

    // ---- 实体字段偏移（相对实体基址）----
    uint32_t off_pos;           // Vec3 (float x,y,z)
    uint32_t off_hp;            // float
    uint32_t off_hpMax;         // float
    uint32_t off_team;          // int32 阵营
    uint32_t off_heroId;        // int32 英雄 ID
    uint32_t off_teamLocal;     // 本地玩家阵营（通常 == off_team）
    uint32_t blockSize;         // 单实体一次性读取的块大小（字节，<= 0x2000）

    // ---- 矩阵与投影 ----
    uint32_t matrixRowMajor;    // 0 = 列主序 (Unity/OpenGL, clip = M * v)；1 = 行主序存储
    uint32_t flipY;             // 1 = 屏幕 Y 反向（若透视上下颠倒时打开）
    float    entityHeight;      // 人物高度（米），用于从脚底推算头顶

    // ---- 演示 ----
    int32_t  demoMode;          // -1 自动（未配置特征码即演示）；0 强制关闭；1 强制开启

    // ---- 启动安全模式 ----
    uint32_t autostart;         // 1 = 正常启动 UI/采样（默认）；0 = 仅加载 dylib 不创建任何窗口/线程（排查用）
    uint32_t stage;             // 0 = 完整；1 = 窗口+ESP 画布（无面板/悬浮球）；2 = 仅窗口；3 = 不建窗口（只留采样）

    // ---- 抓取工具 ----
    uint32_t probeAllRegions;   // 0 = 只扫 libmalloc 区域（默认，噪声小）；1 = 扫全部可写区域（含 Metal/IOAccelerator 缓冲）

    // ---- 实时扫描模式（v1.3.0）----
    uint32_t liveScan;          // 1 = 未配置特征码时自动扫描 VP 矩阵 + 节点数组并绘制（默认）；0 = 关闭
    uint32_t espNodeAll;        // 0 = 只画 state==2.0 的活动节点（默认）；1 = 画所有节点
} ZYOffsets;

extern ZYOffsets gZYOff;

void ZYConfigLoad(void);
