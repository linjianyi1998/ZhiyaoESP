//
//  diag/DiagEmpty.mm
//  对照用空壳 dylib：只有构造函数里一行 POSIX 写文件，不链接任何框架、不创建窗口/线程。
//  用途：注入到 王者荣耀 里验证「仅加载一个外部 dylib」是否会被闪退。
//    - DiagEmpty 也闪退  → 是游戏反作弊 / 注入方式 / 签名，与 ZhiyaoESP 代码无关
//    - DiagEmpty 正常    → 再看 ZhiyaoESP 的 zy_boot.log 卡在哪一步
//

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>

__attribute__((constructor))
static void ZYDiagEmptyInit(void) {
    const char *home = getenv("HOME");
    char path[600];
    if (home && home[0]) {
        snprintf(path, sizeof(path), "%s/Documents/zy_diag.log", home);
    } else {
        snprintf(path, sizeof(path), "/tmp/zy_diag.log");
    }
    int fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) {
        fd = open("/tmp/zy_diag.log", O_WRONLY | O_CREAT | O_APPEND, 0644);
    }
    if (fd >= 0) {
        char buf[200];
        int n = snprintf(buf, sizeof(buf), "[%ld] DiagEmpty.dylib loaded pid=%d\n", (long)time(NULL), (int)getpid());
        if (n > 0) {
            ssize_t ignored = write(fd, buf, (size_t)n);
            (void)ignored;
        }
        close(fd);
    }
}
