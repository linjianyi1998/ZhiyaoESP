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

NSArray<NSDictionary *> *ZYChangeLog(void) {
    return @[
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
