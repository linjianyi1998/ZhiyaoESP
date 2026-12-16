//
//  ZYMemory.h
//  知遥·王者透视 —— 进程内安全内存读写 / 模块解析 / IDA 特征码扫描
//

#pragma once
#include <stdint.h>
#include <stddef.h>
#include <string.h>

namespace ZYMem {

    // 按模块名（子串匹配，如 "UnityFramework"）取基址，找不到返回 0
    uintptr_t imageBase(const char *name);
    size_t    imageSize(const char *name);

    // 基于 vm_read_overwrite 的安全读取（地址非法时返回 false，不崩溃）
    bool readBytes(uintptr_t addr, void *dst, size_t size);

    // 在 [start, start + size) 内搜索 IDA 风格特征码，返回首个命中地址
    uintptr_t findPattern(const char *idaPattern, uintptr_t start, size_t size);

    // 先扫指定模块，失败再遍历全部镜像
    uintptr_t resolvePattern(const char *imageName, const char *idaPattern);

    template <typename T>
    inline bool read(uintptr_t addr, T &out) {
        return readBytes(addr, &out, sizeof(T));
    }

    template <typename T>
    inline T readOr(uintptr_t addr, T defVal) {
        T v = defVal;
        if (!readBytes(addr, &v, sizeof(T))) return defVal;
        return v;
    }
}
