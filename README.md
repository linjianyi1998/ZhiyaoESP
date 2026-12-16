# 知遥·王者透视 (ZhiyaoESP)

> 王者荣耀 iOS 悬浮窗透视插件（dylib），作者：**知遥**（GitHub [@linjianyi1998](https://github.com/linjianyi1998)）  
> 适配：iPhone 14 Pro / iOS 16.4.1（部署目标 iOS 15.0+，arm64 + arm64e）  
> 构建：GitHub Actions 云端编译（macOS + Xcode，无需本地 Mac）

---

## 一、功能一览

| 模块 | 说明 |
| --- | --- |
| 可视化悬浮窗 | 毛玻璃圆角面板，可拖动、可收起为悬浮球「遥」，四标签页：**功能 / 日志 / 抓取 / 关于** |
| 功能页 | 总开关、方框透视、射线、血量条、距离显示、英雄编号、显示队友；滑杆：视野范围、方框线宽；演示模式；恢复默认 |
| 更新日志页 | 版本时间线卡片（v1.3.0 → v0.1.0），带圆点列表 |
| 抓取页 | 环境报告、① 站立采样（内存镜像）、② 移动抓取（字节级差分）、③ 指针回溯、④ 地址转储、报告预览与一键复制 |
| 关于页 | 作者「知遥」头像 / 简介 / GitHub 链接 / 版本信息 / 免责声明 |
| 地图透视 | 后台 30Hz 采样 + 60Hz `CADisplayLink` 绘制；世界坐标 → 屏幕投影；四角框、射线、血量条、距离、编号；敌方红色、队友绿色、自己橙色 |
| 演示模式 | 未配置偏移时自动开启，模拟 6 个移动目标，安装即可验证 UI 与绘制 |
| 热配置 | `.app/ZYOffsets.plist` 覆盖偏移与特征码，改完重启游戏生效，无需重新编译 |

---

## 二、目录结构

```
ZhiyaoESP/
├── .github/workflows/
│   ├── build.yml          # 云端编译 dylib（Artifact: ZhiyaoESP-dylib）
│   └── inject.yml         # 手动触发：下载 IPA → 注入 dylib → 重签名 → 输出 IPA
├── scripts/
│   ├── build.sh           # xcrun clang++ 编译脚本（arm64 + arm64e）
│   └── inject_dylib.py    # 纯 Python Mach-O 注入器（追加 LC_LOAD_DYLIB）+ ldid 重签
├── src/
│   ├── Tweak.mm           # dylib 构造函数入口
│   ├── ZYConfig.h/.mm     # 参数 / 偏移 / ZYOffsets.plist 读取
│   ├── ZYMemory.h/.mm     # vm_read_overwrite 安全读写、镜像解析、IDA 特征码扫描
│   ├── ZYGame.h/.mm       # 30Hz 采样线程、投影、演示数据
│   ├── ZYSettings.h/.mm   # 开关持久化（NSUserDefaults）
│   ├── ZYLog.h/.mm        # 更新日志数据 + 运行日志
│   ├── ZYProbe.h/.mm      # 内存抓取：环境报告 / 内存镜像 / 字节级差分 / 指针回溯 / 地址转储
│   ├── ZYLive.h/.mm       # 实时扫描：VP 矩阵 + 节点数组 → 投影绘制
│   ├── ZYOverlay.h/.mm    # 穿透窗口 + ESP 画布 + 面板 + 悬浮球
│   └── ZYTheme.h          # 配色 / 圆体字体
├── ZYOffsets.plist        # 偏移配置（会打包进 .app 根目录）
├── Makefile               # macOS 本地 make 包装
└── README.md
```

---

## 三、GitHub 云端编译（你的账号 linjianyi1998）

### 1. 上传仓库

在 GitHub 新建仓库（例如 `ZhiyaoESP`），把本目录全部文件推上去：

```bash
cd ZhiyaoESP
git init
git add .
git commit -m "feat: ZhiyaoESP v1.0.0 by 知遥"
git branch -M main
git remote add origin https://github.com/linjianyi1998/ZhiyaoESP.git
git push -u origin main
```

> Windows 上也可以在 GitHub 网页端「Add file → Upload files」直接拖入整个目录（注意保留 `.github/workflows` 目录）。

### 2. 自动构建

- 推送后 `Actions → Build ZhiyaoESP Dylib` 自动运行；也可以点 **Run workflow** 手动触发。
- 流程：`macos-14` → `xcodebuild -version` → `brew install ldid` → `bash scripts/build.sh` → `ldid -S` 签名 → 上传 Artifact。
- 成功后在该次运行页面底部下载 **`ZhiyaoESP-dylib`**，内含 `ZhiyaoESP.dylib` 与 `ZYOffsets.plist`。
- 编译命令等价于：

```bash
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun --sdk iphoneos clang++ -arch arm64 -arch arm64e \
  -miphoneos-version-min=15.0 -isysroot "$SDK" \
  -std=gnu++17 -fobjc-arc -O2 -dynamiclib \
  -Wl,-install_name,@executable_path/ZhiyaoESP.dylib \
  -framework UIKit -framework Foundation -framework CoreGraphics -framework QuartzCore \
  src/*.mm -o ZhiyaoESP.dylib
ldid -S ZhiyaoESP.dylib
```

如果 `arm64e` 切片编译失败，脚本会自动回退为 `arm64` 单架构（A16 设备同样可加载）。

---

## 四、注入 IPA（两种方式）

> 你的 iPhone 14 Pro / iOS 16.4.1 没有越狱，推荐 **TrollStore 2** 安装注入后的 IPA。  
> ⚠ **必须使用已解密（破壳，cryptid=0）的 IPA**。App Store 原版 IPA 的代码页是 FairPlay 加密的（cryptid=1），一旦注入 dylib 并重签名，系统无法解密代码页，会在启动画面/Logo 之后直接闪退。  
> 注入前可先自检：`python3 scripts/check_ipa_encrypt.py 王者荣耀.ipa`（输出 `cryptid=0` 才可注入）。

### 方式 A：GitHub Actions 一键注入（推荐）

1. 把你的 IPA 上传到某个可直链下载的位置（例如本仓库的 Release 附件）。
2. `Actions → Inject Dylib Into IPA → Run workflow`，填入 `ipa_url`。
3. 流程会自动：编译 dylib → 下载 IPA → 复制 dylib 与 `ZYOffsets.plist` 到 `.app` → 向主程序写入 `LC_LOAD_DYLIB @executable_path/ZhiyaoESP.dylib` → `ldid -S` 重签 → 重新打包。
4. 下载 Artifact **`ZhiyaoESP-ipa`**（`ZhiyaoESP_YYYYMMDD.ipa`），传到手机用 TrollStore 安装。

> ⚠ 游戏 IPA 通常 2GB 左右，下载/重打包/上传需要数分钟，Artifact 保留 7 天。  
> ⚠ 若头部空闲空间不足或为 FAT 二进制，脚本会明确报错。

### 方式 B：手机端注入（免重打包）

1. 安装 [TrollStore 2](https://github.com/opa334/TrollStore)（iOS 16.4.1 支持）。
2. 用 **轻松签 / ESign** 打开游戏 IPA → 「注入动态库」→ 选择 `ZhiyaoESP.dylib` → 同时把 `ZYOffsets.plist` 添加到 `.app` 根目录 → 签名（仅签名/假签名）→ 导出 IPA → TrollStore 安装。

### 本地 / 其他注入命令

```bash
python3 scripts/inject_dylib.py game.ipa ZhiyaoESP.dylib out.ipa --plist ZYOffsets.plist
# 需要 ldid: brew install ldid
```

---

## 五、偏移配置 `ZYOffsets.plist`

> **v1.1.3 起配置优先读沙盒**（巨魔注入器只能注入 dylib、不能注入 plist）：
> `$HOME/Documents/ZYOffsets.plist`，即游戏沙盒 `/var/mobile/Containers/Data/Application/<UUID>/Documents/ZYOffsets.plist`，用 **Filza 可直接编辑**。
> 查找顺序：`Documents/ZYOffsets.plist` → `Library/ZYOffsets.plist` → `.app/ZYOffsets.plist`（整包 IPA 时附带）。
> 三处都没有时，首次启动会在 `Documents/` 自动生成一份默认模板（XML plist，含全部键）。
> 改完不需要重新注入，**重启游戏**即生效。

`.app` 根目录下的 `ZYOffsets.plist` 会覆盖源码默认值。**未填写 `patHeroList` 时自动进入演示模式**，可先验证 UI。

| Key | 类型 | 说明 |
| --- | --- | --- |
| `imageName` | string | 目标模块名（子串匹配），如 `UnityFramework` |
| `patLocalPlayer` | string | IDA 特征码，命中「存放本地玩家指针的全局变量地址」 |
| `patHeroList` | string | IDA 特征码，命中「存放英雄列表指针的全局变量地址」 |
| `patMatrix` | string | IDA 特征码，命中「16 个 float 的视图投影矩阵数据」本身 |
| `off_listStart` | int | 列表对象 → 第 0 个槽位偏移 |
| `off_listStride` | int | 槽位步长（指针数组一般为 8） |
| `off_listCount` | int | 列表对象内数量字段偏移；`0` 表示不读取，固定遍历 `maxEntities` |
| `maxEntities` | int | 最大遍历数（上限 64） |
| `off_heroPtr` | int | 槽位 → 实体：`heroSlotIsPtr=1` 时为指针字段偏移，`=0` 时直接加到槽位地址 |
| `heroSlotIsPtr` | int | 1 = 槽位存实体指针；0 = 槽位内联实体 |
| `off_pos` | int | 实体基址 + 该偏移 = `Vec3(x,y,z)` float×3 |
| `off_hp` / `off_hpMax` | int | 当前血量 / 最大血量（float） |
| `off_team` | int | 阵营（int32） |
| `off_teamLocal` | int | 本地玩家阵营偏移（通常等于 `off_team`） |
| `off_heroId` | int | 英雄 ID（int32） |
| `blockSize` | int | 单实体一次性读取块大小（字节，≤ 8192；需 ≥ 最大字段偏移+4） |
| `matrixRowMajor` | int | `0` = 列主序（Unity/OpenGL，`clip = M * v`）；`1` = 行主序存储 |
| `flipY` | int | `1` = 屏幕 Y 翻转（透视上下颠倒时打开） |
| `entityHeight` | real | 人物高度（米），用于从脚底推算头顶，默认 1.75 |
| `demoMode` | int | `-1` 自动；`0` 强制关闭；`1` 强制开启 |
| `autostart` | int | `1` 正常启动 UI/采样（默认）；`0` 安全模式：dylib 只加载并写启动日志，不创建窗口/线程（排查闪退用） |
| `stage` | int | 窗口创建阶段：`0` 完整（默认）；`1` 窗口+ESP 画布（无面板/悬浮球）；`2` 仅窗口；`3` 不建窗口只留采样线程（排查闪退用） |
| `probeAllRegions` | int | 抓取范围：`0` 只扫 libmalloc 区域（默认，噪声小）；`1` 扫全部可写区域（含 Metal/IOAccelerator 缓冲，噪声大） |
| `liveScan` | int | `1` 未配置特征码时自动扫描 VP 矩阵 + 节点数组并绘制（v1.3.0 默认）；`0` 关闭 |
| `espNodeAll` | int | `0` 只画 `state==2.0` 的活动节点（默认）；`1` 画全部节点（会画出大量非单位节点） |

### 特征码写法

- IDA 风格十六进制字节，空格分隔，`?` / `??` 为通配：`48 8B 05 ? ? ? ? 48 8B 88 F0 00 00 00`
- 命中地址即作为数据地址使用（不再解引用），所以请让特征码**直接命中数据/全局变量本身**；若只找到引用它的代码指令，请在 IDA 中换算到目标地址后调整特征码。

### 定位思路（合法学习用途）

1. 用 IDA Pro / Hopper 加载解密后的 `UnityFramework` 或主程序（`sgame`），等待分析完成。
2. **矩阵**：搜索 `Unity` 相机相关导出/字符串，或从 `Camera::WorldToScreenPoint` 交叉引用找到 `viewProjectionMatrix` 所在全局数据；取其前后字节作特征码。
3. **英雄列表**：从英雄对象（血量/坐标/阵营连续布局）反向找数组；也可从 `GetComponent` 相关调用链定位托管对象数组。
4. **本地玩家**：从 `Input`/相机跟随逻辑找到 `localPlayer` 指针。
5. 写进 `ZYOffsets.plist`，重新注入（或直接覆盖已安装 `.app` 里的 plist，需重签）后重启游戏。
6. 界面显示「未配置偏移」= 特征码未命中或矩阵读出非法；显示「目标 N」= 已命中并采样到实体。

> 游戏每次大版本更新后偏移/特征码通常会变化，重新定位并更新 `ZYOffsets.plist` 即可，无需改代码。

---

## 五之补、实时扫描模式（v1.3.1，无需特征码）

v1.2.0 的差分抓取在真机上定位到了两组结构，v1.3.0 直接据此实现**无需特征码**的实时透视：

| 结构 | 定位方式 | 说明 |
| --- | --- | --- |
| **VP 矩阵** | 扫描 4x4 float 块：w 行模长≈1、z 行≈m22×w 行、x/y 行与 w 行正交、x 行模长∈[0.8,4]、y 行模长∈[1.5,8] | 列主序；实测 m00=1.7202、m11=3.732（FOV 30°）、m22=-1.0006、m32=-0.6002（near 0.3 / far 600） |
| **节点数组** | 扫描 24 字节元素 `{uint64 ptr; int32 type; int32 flag(-1/0); double state(0.0/2.0)}`，要求连续 ≥24 个且其中 ≥8 个 `ptr+0x38` 处是 `float x,y,z,w=1.0` | `ptr` 指向变换子结构，**坐标在 `ptr + 0x38`** |

采样时逐元素读坐标 → 用 VP 投影 → 画方框；默认只画 `state == 2.0` 的活动节点，屏幕位置 3pt 内去重（同一单位常有多个变换节点），离屏幕中心最近的标记为本地英雄（橙色）。

**v1.3.1 扫描策略**：收集全部 VP / 节点数组候选 → 用 VP 投影节点坐标，按落屏数打分选最佳配对 → 延迟 25ms 复查（过滤临时缓冲与瞬时矩阵）；单帧校验失败不再立刻清零地址，连续 4 次失败才重扫；`zy_boot.log` 记录 `live: scan done ... on=... cands=...` 与每 3 秒的 `live: stats ...`。

**使用**：注入 v1.3.1 的 dylib → 进训练营/对局 → 面板「演示模式」保持关闭 → HUD 显示「实时扫描 · 目标 N」即成功。首次扫描约 1~2 秒，没找到时每 8 秒自动重试。

**可调项**：`entityHeight`（方框身高，默认 1.75）、`espNodeAll`（是否画全部节点）、`liveScan`（关闭实时扫描）。

---

## 六、抓取工具（v1.1.0 新增，v1.2.0 改为字节级差分）

面板「抓取」页用于在**真实游戏进程**里采集数据，生成文件与摘要报告，发给作者（知遥）离线分析偏移。

### v1.2.0 的做法（重要变更）

v1.1.x 只找「像坐标的 float 三元组」，实测抓到的大部分是顶点缓冲 / 渲染描述符；v1.2.0 改为**不假设编码**的字节级差分：

- **① 站立采样**：把可写内存（默认只 `VM_MEMORY_MALLOC*`）整段镜像到 `Documents/zy_raw.bin`，索引写 `Documents/zy_raw.idx`（每行 `地址 大小 tag 文件偏移`）。任何编码（float / 定点 int / 压缩）都被完整记录。
- **② 移动抓取**：重新读一遍内存，与镜像**逐字节比对**，按 4 字节对齐收集「变化 dword」，再按 `0x40` 间隙聚成簇；聚簇后隔 250ms 再读一次，仍在变的簇标记为 `volatile`（动画 / 粒子 / 计时器噪声）并降权。
- 每个簇同时给出 **float 与 int32 两种解释**的「基线 → 当前」值与位移幅度 `df` / `di`；真实坐标簇的典型特征是：2~4 个 dword、跨度 ≤16 字节、位移落在行走量级、且非 volatile。
- 前 120 个簇的**基线窗口 + 当前窗口**十六进制写入 `Documents/zy_diff.txt`（请用**文件**发给作者，剪贴板只放摘要）。
- **③ 指针回溯**：目标默认取 ② 的 Top 簇地址；若 `Documents/zy_targets.txt` 存在则改用文件里的地址（每行一个十六进制地址）。
- **④ 地址转储**（新增）：按 `Documents/zy_targets.txt` 里的地址，导出 `0x200` 字节的**当前 + 基线**窗口到 `Documents/zy_dump.txt`，用于精确核对字段布局。

### 使用流程（建议在训练营 / 人机对局中）

1. 点 **「环境报告」**：记录设备型号、系统、应用内镜像基址与大小、可写内存规模与 tag 分布。
2. 人物**站着不动**，点 **「① 站立采样」**（约 0.3~1.2 GB 镜像，1~5 秒）。旧文件 `zy_base.bin` / `zy_diff.txt` / `zy_dump.txt` 会被自动清理。
3. 让人物**向前走 2~3 秒**，停稳后点 **「② 移动抓取」**：生成 `Documents/zy_diff.txt`。
4. 点 **「③ 指针回溯」**：看这些变化地址是否被指针引用（能看出数组槽位）。
5. 把 `Documents/zy_diff.txt`（以及需要时的 `zy_dump.txt`）用 **Filza 分享 / Telegram 发文件**给作者。
6. 作者给出需要精确核对的地址后，用 Filza 在 `Documents/` 下新建 `zy_targets.txt`（每行一个十六进制地址），点 **「④ 地址转储」**，再把 `zy_dump.txt` 发回。
7. **「清空报告」**：开始新一轮抓取前清空缓存、报告与镜像文件。

### 输出示例（节选）

```
==== [2] 移动抓取（字节级差分）====
mirrorEntries=1320 compared=1298 noisy=12 failed=10 changedDwords=180605 clusters=9642 cost=2.19s
diff file: Documents/zy_diff.txt（120 个簇，含基线+当前窗口）
 1. addr=0x10c3be16c dwords=3 span=12 score=11 vol=0
    f: (0.743,0.743,26.598) -> (0.743,0.743,2.417)  df=24.181
    i: (1069546934,1069545916,1119021440) -> (1069546934,1069545916,1076499040)  di=42522400
```

### 说明与边界

- 只读取内存（`vm_read_overwrite`），不写游戏内存、不 hook 游戏代码；
- 扫描在后台串行队列执行，busy 期间重复点击会被忽略；
- ① 的镜像上限 1.5 GB；需要覆盖 Metal / IOAccelerator 等非 malloc 区域时把 `probeAllRegions` 设为 `1`；
- 拿到 `zy_diff.txt` 后由作者定位「实体基址、坐标 / 血量 / 阵营 / 编号的相对偏移、指针链」，最终换算成 `ZYOffsets.plist` 里的特征码与字段偏移。

---

## 七、启动闪退排查（v1.1.1 起）

v1.1.1 把构造函数改成极简（只写一行 POSIX 日志 + 延迟 0.25s 初始化），并加了三个排查抓手：

### 1) 启动自检日志 `zy_boot.log`

每次启动清空重建，位于游戏沙盒：`/var/mobile/Containers/Data/Application/<UUID>/Documents/zy_boot.log`（Filza / TrollStore 文件管理 / 轻松签文件管理可看）。正常应依次看到：

```
[..] ctor enter: ZhiyaoESP v1.1.1 build=20261216 pid=...
[..] main queue block enter
[..] config loaded: image=UnityFramework patHero=0 demoMode=-1 autostart=1
[..] game sampler started
[..] overlay: scene ready, creating window
[..] overlay: screen 393x852
[..] overlay: window shown (panel=320x468)
[..] overlay install returned
[..] game: first sample demo=1 ok=1 entities=6
```

停在哪一行就说明崩在哪一步；**连第一行都没有** → dylib 根本没被加载（注入路径 / 加载命令 / 签名问题）。

### 2) 安全模式 `autostart`

`ZYOffsets.plist` 设 `autostart = 0`：dylib 照常加载、只写日志，不创建任何窗口/线程；改回 `1` 恢复正常。用来判断"仅加载 dylib"是否安全。

### 3) 对照空壳 `DiagEmpty.dylib`

产物里附带（源码 `diag/DiagEmpty.mm`）：只有构造函数一行 POSIX 写 `Documents/zy_diag.log`，不链接任何框架、不建窗口/线程。

| 现象 | 结论 |
| --- | --- |
| 只注入 `DiagEmpty.dylib` 也闪退 | 注入方式/签名 或 游戏自身保护（与 ZhiyaoESP 代码无关） |
| `DiagEmpty` 正常、`ZhiyaoESP` 闪退 | 看 `zy_boot.log` 停在哪一步 |
| `ZhiyaoESP` + `autostart=0` 正常、`=1` 闪退 | 问题在 UI/采样启动阶段，对照日志定位 |

### 4) 内置崩溃堆栈（v1.1.2 起）

> **已定位根因（v1.1.4 修复）**：v1.1.3 及之前的闪退来自 `+[ZYProbe shared]` —— `dispatch_once_t once` 写成了**未初始化的局部变量**，属于 UB，clang 直接把整个方法折叠成一条 `brk #1` 陷阱指令（`zy_boot.log` 里表现为 `CRASH signal=5`，栈顶 `buildProbeTab`）。v1.1.4 改为 `static dispatch_once_t once;` 后，`stage=0` 完整面板可正常打开。


v1.1.2 起 `zy_boot.log` 会在崩溃时自动追加 `!!! CRASH signal=... addr=...` 和逐帧 `#NN 0x地址 镜像名+偏移 (符号)`，以及 `!!! NSException ...` 堆栈；即使系统 CrashReporter 里找不到 `.ips` 也能定位。

### 5) 崩溃报告 `.ips`

iPhone：设置 → 隐私与安全性 → 分析与改进 → 分析数据 → 找到闪退时间点的 `sgame`（或王者对应进程）条目 → 分享发出来。重点看 `exception` / `termination` / `faultingThread` 的堆栈是否包含 `ZhiyaoESP`。

---

## 八、界面说明

- **悬浮球**：收起面板后显示在右侧，可拖动；点击展开面板。
- **面板**：按住头部区域可拖动；右上角「–」收起为悬浮球。
- **顶部 HUD**（左上角小胶囊）：`知遥ESP v1.0.0 · 演示模式 / 目标 N FPS 60 / 未配置偏移`；绿色点 = 实时数据，橙色点 = 演示或等待配置。
- **触摸穿透**：除面板与悬浮球外，整屏触摸全部穿透到游戏，不影响操作。
- **后台**：切到后台自动隐藏悬浮窗，回前台自动恢复。
- **日志**：`NSLog` 前缀 `[知遥ESP]`，同时写入 `tmp/zhiyao_esp.log`。

---

## 九、常见问题

| 问题 | 排查 |
| --- | --- |
| 安装后没有悬浮窗 | 确认 dylib 已复制进 `.app` 且主程序有 `LC_LOAD_DYLIB @executable_path/ZhiyaoESP.dylib`；用 `otool -L <主程序>` 检查；确认已用 ldid 重签主程序 |
| 有面板但无方框 | 演示模式下上方 HUD 应为「演示模式」；若显示「未配置偏移」说明 `patHeroList`/`patMatrix` 未配或未命中 |
| 方框上下颠倒 | `flipY` 改为 `1` |
| 方框位置偏移/横向拉伸 | 检查 `matrixRowMajor`（0/1 互换）、确认矩阵为 view-projection 而非单独的 view 或 projection |
| 视野里没有目标 | 调大 `maxEntities`、确认 `heroSlotIsPtr`/`off_heroPtr`、调大 `maxDist`、检查 `localTeam` 过滤（`off_teamLocal` 不对会导致全部被当敌人或自己） |
| 读到乱值 | `blockSize` 需 ≥ 所有字段偏移 +4，且 ≤ 8192；字段类型需与 plist 约定一致（位置/血量为 float，阵营/ID 为 int32） |
| 云端 arm64e 编译失败 | 已自动回退 arm64；或检查 Actions 日志中 `build.err` 输出 |
| 注入报「头部空闲空间不足」 | 换用标准瘦身 IPA；或用轻松签在手机端注入 |

---

## 十、免责声明

本插件仅供 **学习交流与 iOS 逆向技术研究** 使用，请在下载后 24 小时内删除，不得用于任何商业用途。  
使用本插件可能违反游戏用户协议并导致账号处罚，产生的一切后果由使用者自行承担，作者不承担任何责任。

---

**作者：知遥 · GitHub [@linjianyi1998](https://github.com/linjianyi1998) · v1.3.0 (20261217)**
