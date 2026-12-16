//
//  ZYLog.mm
//  知遥·王者透视
//

#import "ZYLog.h"
#import "ZYConfig.h"
#include <stdarg.h>

NSArray<NSDictionary *> *ZYChangeLog(void) {
    return @[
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
