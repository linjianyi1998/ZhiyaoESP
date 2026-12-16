//
//  ZYLog.mm
//  知遥·王者透视
//

#import "ZYLog.h"
#import "ZYConfig.h"
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <execinfo.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>

static int gZYBootFd = -1;

static void ZYBootOpen(void) {
    if (gZYBootFd >= 0) return;
    const char *home = getenv("HOME");
    char path[600];
    if (home && home[0]) {
        snprintf(path, sizeof(path), "%s/Documents/zy_boot.log", home);
    } else {
        snprintf(path, sizeof(path), "/tmp/zy_boot.log");
    }
    gZYBootFd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0644);
    if (gZYBootFd < 0) {
        gZYBootFd = open("/tmp/zy_boot.log", O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0644);
    }
}

void ZYBootMark(const char *fmt, ...) {
    ZYBootOpen();
    if (gZYBootFd < 0) return;
    char buf[600];
    int n = snprintf(buf, sizeof(buf), "[%ld] ", (long)time(NULL));
    if (n < 0) n = 0;
    va_list ap;
    va_start(ap, fmt);
    int m = vsnprintf(buf + n, sizeof(buf) - (size_t)n - 1, fmt, ap);
    va_end(ap);
    if (m < 0) m = 0;
    n += m;
    if (n > (int)sizeof(buf) - 2) n = (int)sizeof(buf) - 2;
    buf[n++] = '\n';
    ssize_t ignored = write(gZYBootFd, buf, (size_t)n);
    (void)ignored;
}

static void ZYCrashSignalHandler(int sig, siginfo_t *info, void *uap) {
    (void)uap;
    if (gZYBootFd < 0) ZYBootOpen();
    char head[160];
    int n = snprintf(head, sizeof(head), "\n!!! CRASH signal=%d addr=%p\n",
                     sig, info ? info->si_addr : (void *)0);
    if (gZYBootFd >= 0 && n > 0) {
        ssize_t ig = write(gZYBootFd, head, (size_t)n);
        (void)ig;
    }
    void *frames[96];
    int cnt = backtrace(frames, 96);
    for (int i = 0; i < cnt; i++) {
        Dl_info dli;
        memset(&dli, 0, sizeof(dli));
        char line[512];
        int len;
        if (dladdr(frames[i], &dli) && dli.dli_fname) {
            uintptr_t off = (uintptr_t)frames[i] - (uintptr_t)dli.dli_fbase;
            len = snprintf(line, sizeof(line), "  #%02d 0x%llx %s+0x%llx (%s)\n",
                           i,
                           (unsigned long long)(uintptr_t)frames[i],
                           dli.dli_fname,
                           (unsigned long long)off,
                           dli.dli_sname ? dli.dli_sname : "?");
        } else {
            len = snprintf(line, sizeof(line), "  #%02d 0x%llx ?\n",
                           i, (unsigned long long)(uintptr_t)frames[i]);
        }
        if (gZYBootFd >= 0 && len > 0) {
            ssize_t ig = write(gZYBootFd, line, (size_t)len);
            (void)ig;
        }
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

static void ZYUncaughtExceptionHandler(NSException *exception) {
    ZYBootMark("!!! NSException %s: %s",
               exception.name.UTF8String ? exception.name.UTF8String : "?",
               exception.reason.UTF8String ? exception.reason.UTF8String : "?");
    NSArray<NSString *> *syms = [exception callStackSymbols];
    for (NSString *s in syms) {
        ZYBootMark("  %s", s.UTF8String ? s.UTF8String : "?");
    }
}

void ZYInstallCrashHandler(void) {
    NSSetUncaughtExceptionHandler(&ZYUncaughtExceptionHandler);
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = ZYCrashSignalHandler;
    sa.sa_flags = SA_SIGINFO | SA_RESTART;
    sigemptyset(&sa.sa_mask);
    int sigs[] = {SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGTRAP, SIGFPE};
    for (size_t i = 0; i < sizeof(sigs) / sizeof(sigs[0]); i++) {
        sigaction(sigs[i], &sa, NULL);
    }
}

NSArray<NSDictionary *> *ZYChangeLog(void) {
    return @[
        @{ @"ver": @"v1.3.1", @"date": @"2026-12-17", @"title": @"实时扫描修复", @"items": @[
            @"扫描改为收集全部候选再配对验证",
            @"用 VP 投影节点坐标落屏数打分选最佳配对",
            @"配对后延迟 25ms 复查，过滤临时矩阵",
            @"单帧校验失败不再立刻清零，连续失败才重扫",
            @"日志新增候选数 / 落屏数 / 采样统计",
        ]},
        @{ @"ver": @"v1.3.0", @"date": @"2026-12-17", @"title": @"实时透视", @"items": @[
            @"无需特征码：自动扫描 VP 矩阵与节点数组",
            @"节点坐标在 ptr+0x38，逐个投影绘制方框",
            @"默认只画活动节点，屏幕位置去重",
            @"离屏幕中心最近的目标标记为本地英雄",
            @"新增 liveScan / espNodeAll 开关",
        ]},
        @{ @"ver": @"v1.2.0", @"date": @"2026-12-16", @"title": @"字节级差分", @"items": @[
            @"① 改为整段内存镜像（zy_raw.bin）",
            @"② 改为逐字节差分，不假设 float 坐标",
            @"新增 250ms 二次读取，剔除抖动噪声",
            @"每簇同时给出 float / int32 前后值",
            @"差异窗口写入 zy_diff.txt 文件",
            @"新增 ④ 地址转储（zy_targets.txt）",
        ]},
        @{ @"ver": @"v1.1.5", @"date": @"2026-12-16", @"title": @"抓取增强", @"items": @[
            @"基线样本落盘，不再 80 万截断",
            @"默认只扫 libmalloc 区域降噪",
            @"剔除等值/等差浮点串误报",
            @"评分偏向真实血量区间",
            @"报告补充覆盖范围与区域统计",
        ]},
        @{ @"ver": @"v1.1.4", @"date": @"2026-12-16", @"title": @"修复闪退", @"items": @[
            @"修复抓取页单例初始化陷阱崩溃",
            @"dispatch_once 谓词改为静态",
            @"面板与抓取页可正常打开",
            @"stage=0 全功能模式恢复可用",
        ]},
        @{ @"ver": @"v1.1.3", @"date": @"2026-12-16", @"title": @"沙盒配置", @"items": @[
            @"配置改为读沙盒 Documents 下的 plist",
            @"首次启动自动生成可编辑模板",
            @"无需注入器附带 ZYOffsets.plist",
            @"Filza 直接改文档即可调偏移与 stage",
        ]},
        @{ @"ver": @"v1.1.2", @"date": @"2026-12-16", @"title": @"崩溃定位", @"items": @[
            @"启动日志细化到每一步控件",
            @"内置崩溃堆栈捕获写入日志",
            @"新增 stage 分级启动开关",
            @"窗口改为分阶段创建便于定位",
        ]},
        @{ @"ver": @"v1.1.1", @"date": @"2026-12-16", @"title": @"启动自检", @"items": @[
            @"新增启动自检日志 zy_boot.log",
            @"新增 autostart 安全模式开关",
            @"启动流程改为延迟 0.25s 初始化",
            @"随包附带 DiagEmpty 对照 dylib",
        ]},
        @{ @"ver": @"v1.1.0", @"date": @"2026-12-16", @"title": @"抓取工具", @"items": @[
            @"新增「抓取」页：采样 / 比对 / 回溯",
            @"环境报告：镜像基址与设备信息",
            @"报告一键复制，直接发给作者",
            @"标签扩展为 功能 / 日志 / 抓取 / 关于",
        ]},
        @{ @"ver": @"v1.0.0", @"date": @"2026-12-16", @"title": @"正式版", @"items": @[
            @"悬浮窗三标签：功能 / 日志 / 关于",
            @"方框、射线、血量、距离、编号",
            @"后台 30Hz 采样，60Hz 绘制",
            @"支持 ZYOffsets.plist 热配置",
            @"新增演示模式，离线即可预览",
            @"适配 iOS 15.0–16.4.1 / arm64",
        ]},
        @{ @"ver": @"v0.3.0", @"date": @"2026-12-10", @"title": @"内存层", @"items": @[
            @"安全读写 vm_read_overwrite 封装",
            @"IDA 特征码扫描与镜像解析",
        ]},
        @{ @"ver": @"v0.2.0", @"date": @"2026-12-06", @"title": @"绘制原型", @"items": @[
            @"世界坐标 → 屏幕投影实现",
            @"方框与血量条基础绘制",
        ]},
        @{ @"ver": @"v0.1.0", @"date": @"2026-12-01", @"title": @"立项", @"items": @[
            @"工程搭建与悬浮窗原型",
            @"作者：知遥",
        ]},
    ];
}

void ZYLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!msg) return;

    NSLog(@"[知遥ESP] %@", msg);

    NSString *file = [NSTemporaryDirectory() stringByAppendingPathComponent:@"zhiyao_esp.log"];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *line = [msg stringByAppendingString:@"\n"];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (![fm fileExistsAtPath:file]) {
        [data writeToFile:file atomically:YES];
    } else {
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:file];
        if (fh) {
            @try {
                [fh seekToEndOfFile];
                [fh writeData:data];
            } @catch (__unused NSException *e) {
            }
            [fh closeFile];
        }
    }
}
