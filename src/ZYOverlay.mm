//
//  ZYOverlay.mm
//  知遥·王者透视 —— 可视 UI：控制面板（功能 / 更新日志 / 关于）+ ESP 绘制
//  Author: 知遥 (@linjianyi1998)
//

#import "ZYOverlay.h"
#import "ZYTheme.h"
#import "ZYConfig.h"
#import "ZYGame.h"
#import "ZYSettings.h"
#import "ZYLog.h"
#import "ZYProbe.h"

#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <vector>
#include <algorithm>

#pragma mark - 穿透窗口

@interface ZYWindow : UIWindow
@property (nonatomic, weak) UIView *panel;
@property (nonatomic, weak) UIView *ball;
@end

@implementation ZYWindow
// 只有面板和悬浮球接收触摸，其余区域触摸穿透到游戏
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    if (!v || v == self || v == self.rootViewController.view) return nil;
    if (self.panel && [v isDescendantOfView:self.panel]) return v;
    if (self.ball && [v isDescendantOfView:self.ball]) return v;
    return nil;
}
@end

#pragma mark - 绘制辅助

static void ZYDrawCornerBox(CGContextRef ctx, CGRect r, UIColor *c, CGFloat lw) {
    CGFloat x0 = CGRectGetMinX(r);
    CGFloat x1 = CGRectGetMaxX(r);
    CGFloat y0 = CGRectGetMinY(r);
    CGFloat y1 = CGRectGetMaxY(r);
    CGFloat cl = MIN(r.size.width, r.size.height) * 0.22;
    if (cl < 4.0) cl = 4.0;

    // 细描边
    CGContextSetStrokeColorWithColor(ctx, [c colorWithAlphaComponent:0.35].CGColor);
    CGContextSetLineWidth(ctx, 0.8);
    CGContextStrokeRect(ctx, r);

    // 四角粗线
    CGContextSetStrokeColorWithColor(ctx, c.CGColor);
    CGContextSetLineWidth(ctx, lw);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, x0, y0 + cl);
    CGContextAddLineToPoint(ctx, x0, y0);
    CGContextAddLineToPoint(ctx, x0 + cl, y0);
    CGContextMoveToPoint(ctx, x1 - cl, y0);
    CGContextAddLineToPoint(ctx, x1, y0);
    CGContextAddLineToPoint(ctx, x1, y0 + cl);
    CGContextMoveToPoint(ctx, x1, y1 - cl);
    CGContextAddLineToPoint(ctx, x1, y1);
    CGContextAddLineToPoint(ctx, x1 - cl, y1);
    CGContextMoveToPoint(ctx, x0 + cl, y1);
    CGContextAddLineToPoint(ctx, x0, y1);
    CGContextAddLineToPoint(ctx, x0, y1 - cl);
    CGContextStrokePath(ctx);
}

static void ZYDrawText(NSString *text, CGPoint pt, UIFont *font, UIColor *color, BOOL centered) {
    if (!text.length) return;
    NSDictionary *attrs = @{NSFontAttributeName: font, NSForegroundColorAttributeName: color};
    CGSize sz = [text sizeWithAttributes:attrs];
    CGFloat x = centered ? (pt.x - sz.width * 0.5) : pt.x;
    NSDictionary *shadow = @{NSFontAttributeName: font,
                             NSForegroundColorAttributeName: [UIColor colorWithWhite:0 alpha:0.85]};
    [text drawAtPoint:CGPointMake(x + 0.8, pt.y + 0.8) withAttributes:shadow];
    [text drawAtPoint:CGPointMake(x, pt.y) withAttributes:attrs];
}

#pragma mark - ESP 画布

@interface ZYEspView : UIView
@property (nonatomic, assign) NSInteger fps;
@end

@interface ZYEspView ()
- (void)drawHUD:(CGContextRef)ctx snap:(const ZYSnapshot *)snap drawn:(NSInteger)drawn W:(CGFloat)W H:(CGFloat)H;
@end

@implementation ZYEspView {
    CADisplayLink *_link;
    CFTimeInterval _lastTick;
    NSInteger _frames;
    BOOL _lastMaster;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.userInteractionEnabled = NO;
        self.contentMode = UIViewContentModeRedraw;
        self.fps = 60;
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [ZYGame shared].screenSize = self.bounds.size;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        if (!_link) {
            _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
            [_link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        }
    } else {
        [_link invalidate];
        _link = nil;
    }
}

- (void)dealloc {
    [_link invalidate];
}

- (void)tick:(CADisplayLink *)link {
    _frames++;
    if (_lastTick == 0) _lastTick = link.timestamp;
    CFTimeInterval dt = link.timestamp - _lastTick;
    if (dt >= 1.0) {
        self.fps = (NSInteger)llround(_frames / dt);
        _frames = 0;
        _lastTick = link.timestamp;
    }
    ZYSettings *st = [ZYSettings shared];
    if (st.master) {
        _lastMaster = YES;
        [self setNeedsDisplay];
    } else if (_lastMaster) {
        _lastMaster = NO;
        [self setNeedsDisplay];
    }
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    ZYSettings *st = [ZYSettings shared];
    if (!st.master) return;

    ZYSnapshot snap = [[ZYGame shared] snapshot];
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;
    NSInteger drawn = 0;

    if (snap.ok && !snap.entities.empty()) {
        std::vector<ZYEntity> list = snap.entities;
        std::sort(list.begin(), list.end(), [](const ZYEntity &a, const ZYEntity &b) {
            return a.dist > b.dist;
        });

        for (const ZYEntity &e : list) {
            if (!e.onScreen) continue;
            if (e.dist > (float)st.maxDist) continue;

            bool sameTeam = (snap.localTeam >= 0 && e.team == snap.localTeam);
            if (sameTeam && !st.teammates) continue;

            UIColor *col = sameTeam ? kZYCyan : kZYRed;
            if (e.isLocal) col = kZYOrange;
            drawn++;

            // 射线
            if (st.snapline) {
                CGContextSetStrokeColorWithColor(ctx, [col colorWithAlphaComponent:0.35].CGColor);
                CGContextSetLineWidth(ctx, 1.0);
                CGContextMoveToPoint(ctx, W * 0.5, H - 10.0);
                CGContextAddLineToPoint(ctx, e.feet.x, e.feet.y);
                CGContextStrokePath(ctx);
            }

            // 方框
            if (st.box) {
                ZYDrawCornerBox(ctx, e.rect, col, (CGFloat)st.lineWidth);
            }

            // 血量条
            if (st.health) {
                CGFloat bx = CGRectGetMinX(e.rect) - 7.0;
                CGFloat by = CGRectGetMinY(e.rect);
                CGFloat bh = e.rect.size.height;
                CGFloat bw = 3.5;
                CGFloat pct = (e.hpMax > 0.001f) ? (CGFloat)(e.hp / e.hpMax) : 0.0;
                pct = MIN(MAX(pct, 0.0), 1.0);

                CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0 alpha:0.55].CGColor);
                CGContextFillRect(ctx, CGRectMake(bx, by, bw, bh));

                UIColor *hc = (pct > 0.5) ? kZYGreen : ((pct > 0.25) ? kZYYellow : kZYRed);
                CGFloat fh = bh * pct;
                CGContextSetFillColorWithColor(ctx, hc.CGColor);
                CGContextFillRect(ctx, CGRectMake(bx, by + bh - fh, bw, fh));
            }

            // 英雄编号
            if (st.heroLabel) {
                NSString *t = [NSString stringWithFormat:@"#%d", e.heroId];
                ZYDrawText(t,
                           CGPointMake(CGRectGetMinX(e.rect), CGRectGetMinY(e.rect) - 15.0),
                           ZYFont(10.0, UIFontWeightSemibold),
                           col,
                           NO);
            }

            // 距离
            if (st.distance) {
                NSString *t = [NSString stringWithFormat:@"%.0fm", e.dist];
                ZYDrawText(t,
                           CGPointMake(CGRectGetMidX(e.rect), CGRectGetMaxY(e.rect) + 3.0),
                           ZYFont(10.0, UIFontWeightMedium),
                           col,
                           YES);
            }
        }
    }

    [self drawHUD:ctx snap:&snap drawn:drawn W:W H:H];
}

- (void)drawHUD:(CGContextRef)ctx snap:(const ZYSnapshot *)snap drawn:(NSInteger)drawn W:(CGFloat)W H:(CGFloat)H {
    CGFloat top = self.safeAreaInsets.top + 8.0;
    if (top < 14.0) top = 14.0;

    NSString *title = [NSString stringWithFormat:@"知遥ESP v%@", ZY_VERSION];
    NSString *status;
    if (snap->demo) {
        status = @"演示模式";
    } else if (snap->live) {
        status = snap->ok ? [NSString stringWithFormat:@"实时扫描 · 目标 %ld  FPS %ld",
                             (long)drawn, (long)self.fps]
                          : @"实时扫描中…";
    } else if (snap->ok) {
        status = [NSString stringWithFormat:@"目标 %ld  FPS %ld", (long)drawn, (long)self.fps];
    } else {
        status = @"未配置偏移";
    }
    NSString *line = [NSString stringWithFormat:@"%@  ·  %@", title, status];

    UIFont *font = ZYFont(11.0, UIFontWeightSemibold);
    NSDictionary *attrs = @{NSFontAttributeName: font,
                            NSForegroundColorAttributeName: ZYHex(0xF5F5FA, 0.95)};
    CGSize ts = [line sizeWithAttributes:attrs];
    CGRect pill = CGRectMake(12.0, top, ts.width + 36.0, 26.0);

    UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:pill cornerRadius:13.0];
    [[UIColor colorWithRed:0.05 green:0.05 blue:0.08 alpha:0.62] setFill];
    [p fill];
    CGContextSetStrokeColorWithColor(ctx, kZYAccent.CGColor);
    CGContextSetLineWidth(ctx, 0.9);
    CGContextAddPath(ctx, p.CGPath);
    CGContextStrokePath(ctx);

    BOOL live = (snap->ok && !snap->demo);
    CGContextSetFillColorWithColor(ctx, (live ? kZYGreen : kZYOrange).CGColor);
    CGContextFillEllipseInRect(ctx, CGRectMake(12.0 + 11.0, top + 9.0, 8.0, 8.0));

    [line drawAtPoint:CGPointMake(12.0 + 25.0, top + 5.5) withAttributes:attrs];

    if (!snap->ok && !snap->demo) {
        NSString *hint = snap->live
            ? @"正在扫描内存定位 VP 矩阵与节点数组…\n进入对局 / 训练营后会自动出框（每 8 秒重试一次）"
            : @"未检测到透视数据\n请在 ZYOffsets.plist 中配置特征码与偏移";
        NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
        ps.alignment = NSTextAlignmentCenter;
        ps.lineSpacing = 5.0;
        NSDictionary *ha = @{
            NSFontAttributeName: ZYFont(12.0, UIFontWeightMedium),
            NSForegroundColorAttributeName: ZYHex(0xF5F5FA, 0.78),
            NSParagraphStyleAttributeName: ps
        };
        [hint drawInRect:CGRectMake(20.0, H * 0.5 - 26.0, W - 40.0, 64.0) withAttributes:ha];
    }
}

@end

#pragma mark - 控制面板

@interface ZYPanelView : UIView
@property (nonatomic, copy) void (^onCollapse)(void);
- (void)rebuildContent;
@end

@interface ZYPanelView ()
- (UILabel *)makeLabel:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight color:(UIColor *)color;
- (void)buildHeader;
- (void)buildTabs;
- (void)buildContent;
- (void)buildFooter;
- (void)buildFuncTab;
- (void)buildLogTab;
- (void)buildProbeTab;
- (void)buildAboutTab;
- (void)switchTab:(NSInteger)idx;
- (CGFloat)addActionButton:(UIView *)parent y:(CGFloat)y title:(NSString *)title sub:(NSString *)sub primary:(BOOL)primary act:(void (^)(void))act;
- (void)runProbeAction:(NSInteger)which;
- (CGFloat)addSwitchRow:(UIView *)parent y:(CGFloat)y title:(NSString *)title sub:(NSString *)sub on:(BOOL)on onChange:(void (^)(BOOL))cb;
- (CGFloat)addSliderRow:(UIView *)parent y:(CGFloat)y title:(NSString *)title value:(CGFloat)value minV:(CGFloat)minV maxV:(CGFloat)maxV fmt:(NSString *)fmt onChange:(void (^)(CGFloat))cb;
- (void)handleHeaderPan:(UIPanGestureRecognizer *)g;
@end

@implementation ZYPanelView {
    CGFloat _panelW;
    CGFloat _panelH;
    UIView *_header;
    UIButton *_minBtn;
    UIView *_tabBar;
    NSArray<UIButton *> *_tabButtons;
    UIView *_content;
    UIScrollView *_tabFunc;
    UIScrollView *_tabLog;
    UIScrollView *_tabProbe;
    UIScrollView *_tabAbout;
    UILabel *_probeStatus;
    UITextView *_probePreview;
    NSInteger _tabIndex;
    CGPoint _panStartCenter;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _panelW = frame.size.width;
        _panelH = frame.size.height;
        _tabIndex = 0;

        self.backgroundColor = [UIColor clearColor];
        self.layer.cornerRadius = 24.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 0.8;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
        self.clipsToBounds = YES;

        // 毛玻璃底
        UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:
            [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
        blur.frame = self.bounds;
        blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        blur.userInteractionEnabled = NO;
        [self addSubview:blur];

        // 压暗
        UIView *tint = [[UIView alloc] initWithFrame:self.bounds];
        tint.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        tint.backgroundColor = ZYHex(0x0B0B12, 0.55);
        tint.userInteractionEnabled = NO;
        [self addSubview:tint];

        // 顶部高光
        CAGradientLayer *glow = [CAGradientLayer layer];
        glow.frame = CGRectMake(0, 0, _panelW, 130.0);
        glow.colors = @[(id)ZYHex(0x8B5CF6, 0.24).CGColor, (id)ZYHex(0x8B5CF6, 0.0).CGColor];
        glow.startPoint = CGPointMake(0.5, 0.0);
        glow.endPoint = CGPointMake(0.5, 1.0);
        [self.layer addSublayer:glow];

        ZYBootMark("panel: base views ready");
        [self buildHeader];
        ZYBootMark("panel: header built");
        [self buildTabs];
        ZYBootMark("panel: tabs built");
        [self buildContent];
        ZYBootMark("panel: content built");
        [self buildFooter];
        [self switchTab:0];
        ZYBootMark("panel: footer+tab done");
    }
    return self;
}

- (UILabel *)makeLabel:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight color:(UIColor *)color {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.font = ZYFont(size, weight);
    l.textColor = color;
    l.backgroundColor = [UIColor clearColor];
    l.numberOfLines = 1;
    return l;
}

#pragma mark 头部

- (void)buildHeader {
    _header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, _panelW, 58)];
    _header.backgroundColor = [UIColor clearColor];
    [self addSubview:_header];

    // 头像小徽标
    UIView *badge = [[UIView alloc] initWithFrame:CGRectMake(16, 17, 24, 24)];
    badge.layer.cornerRadius = 8.0;
    badge.layer.cornerCurve = kCACornerCurveContinuous;
    badge.backgroundColor = kZYAccent;
    [_header addSubview:badge];
    UILabel *glyph = [self makeLabel:@"遥" size:12.0 weight:UIFontWeightHeavy color:[UIColor whiteColor]];
    glyph.textAlignment = NSTextAlignmentCenter;
    glyph.frame = badge.bounds;
    [badge addSubview:glyph];

    UILabel *title = [self makeLabel:ZY_NAME size:16.0 weight:UIFontWeightBold color:kZYText];
    title.frame = CGRectMake(48, 11, _panelW - 48 - 50, 20);
    [_header addSubview:title];

    NSString *sub = [NSString stringWithFormat:@"v%@  ·  地图透视  ·  by %@", ZY_VERSION, ZY_AUTHOR];
    UILabel *subLabel = [self makeLabel:sub size:10.0 weight:UIFontWeightMedium color:kZYSubText];
    subLabel.frame = CGRectMake(48, 31, _panelW - 48 - 50, 14);
    [_header addSubview:subLabel];

    _minBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _minBtn.frame = CGRectMake(_panelW - 40, 15, 28, 28);
    _minBtn.layer.cornerRadius = 14.0;
    _minBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    [_minBtn setTitle:@"–" forState:UIControlStateNormal];
    [_minBtn setTitleColor:kZYText forState:UIControlStateNormal];
    _minBtn.titleLabel.font = ZYFont(15.0, UIFontWeightBold);
    __weak ZYPanelView *ws = self;
    [_minBtn addAction:[UIAction actionWithHandler:^(__kindof UIAction * _Nonnull action) {
        if (ws.onCollapse) ws.onCollapse();
    }] forControlEvents:UIControlEventTouchUpInside];
    [_header addSubview:_minBtn];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleHeaderPan:)];
    [_header addGestureRecognizer:pan];
}

- (void)handleHeaderPan:(UIPanGestureRecognizer *)g {
    UIView *sv = self.superview;
    if (!sv) return;
    CGPoint t = [g translationInView:sv];
    if (g.state == UIGestureRecognizerStateBegan) {
        _panStartCenter = self.center;
    }
    CGPoint c = CGPointMake(_panStartCenter.x + t.x, _panStartCenter.y + t.y);
    CGFloat hw = self.bounds.size.width * 0.5;
    CGFloat hh = self.bounds.size.height * 0.5;
    c.x = MIN(MAX(c.x, hw + 4.0), sv.bounds.size.width - hw - 4.0);
    c.y = MIN(MAX(c.y, hh + 4.0), sv.bounds.size.height - hh - 4.0);
    self.center = c;
}

#pragma mark 标签栏

- (void)buildTabs {
    _tabBar = [[UIView alloc] initWithFrame:CGRectMake(14, 60, _panelW - 28, 34)];
    _tabBar.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    _tabBar.layer.cornerRadius = 11.0;
    _tabBar.layer.cornerCurve = kCACornerCurveContinuous;
    [self addSubview:_tabBar];

    NSArray<NSString *> *titles = @[@"功能", @"日志", @"抓取", @"关于"];
    CGFloat barW = _tabBar.bounds.size.width;
    NSInteger tabCount = (NSInteger)titles.count;
    CGFloat gap = 4.0;
    CGFloat btnW = (barW - 8.0 - gap * (tabCount - 1)) / tabCount;
    NSMutableArray<UIButton *> *btns = [NSMutableArray arrayWithCapacity:titles.count];
    __weak ZYPanelView *ws = self;
    for (NSInteger i = 0; i < tabCount; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(4.0 + i * (btnW + gap), 4.0, btnW, 26.0);
        b.layer.cornerRadius = 8.0;
        b.layer.cornerCurve = kCACornerCurveContinuous;
        [b setTitle:titles[i] forState:UIControlStateNormal];
        b.titleLabel.font = ZYFont(12.0, UIFontWeightSemibold);
        b.tag = i;
        [b addAction:[UIAction actionWithHandler:^(__kindof UIAction * _Nonnull action) {
            UIView *sv = action.sender;
            if (![sv isKindOfClass:[UIButton class]]) return;
            [ws switchTab:sv.tag];
        }] forControlEvents:UIControlEventTouchUpInside];
        [_tabBar addSubview:b];
        [btns addObject:b];
    }
    _tabButtons = [btns copy];
}

- (void)switchTab:(NSInteger)idx {
    _tabIndex = idx;
    for (NSInteger i = 0; i < _tabButtons.count; i++) {
        UIButton *b = _tabButtons[i];
        BOOL sel = (i == idx);
        b.backgroundColor = sel ? kZYAccent : [UIColor clearColor];
        [b setTitleColor:(sel ? [UIColor whiteColor] : kZYSubText) forState:UIControlStateNormal];
    }
    [_tabFunc setHidden:(idx != 0)];
    [_tabLog setHidden:(idx != 1)];
    [_tabProbe setHidden:(idx != 2)];
    [_tabAbout setHidden:(idx != 3)];
}

#pragma mark 内容区

- (void)buildContent {
    _content = [[UIView alloc] initWithFrame:CGRectMake(12, 102, _panelW - 24, _panelH - 102 - 38)];
    _content.backgroundColor = [UIColor clearColor];
    _content.clipsToBounds = YES;
    [self addSubview:_content];
    [self rebuildContent];
}

- (void)rebuildContent {
    if (!_content) return;
    for (UIView *v in [_content.subviews copy]) {
        [v removeFromSuperview];
    }
    _tabFunc = nil;
    _tabLog = nil;
    _tabProbe = nil;
    _tabAbout = nil;
    _probeStatus = nil;
    _probePreview = nil;
    ZYBootMark("panel: build func tab");
    [self buildFuncTab];
    ZYBootMark("panel: build log tab");
    [self buildLogTab];
    ZYBootMark("panel: build probe tab");
    [self buildProbeTab];
    ZYBootMark("panel: build about tab");
    [self buildAboutTab];
    [self switchTab:_tabIndex];
}

- (void)buildFuncTab {
    UIScrollView *sv = [[UIScrollView alloc] initWithFrame:_content.bounds];
    sv.showsVerticalScrollIndicator = NO;
    sv.alwaysBounceVertical = YES;
    sv.backgroundColor = [UIColor clearColor];
    _tabFunc = sv;
    [_content addSubview:sv];

    CGFloat w = sv.bounds.size.width;
    CGFloat y = 2.0;

    UILabel *cap1 = [self makeLabel:@"地图透视" size:10.5 weight:UIFontWeightSemibold color:kZYAccent];
    cap1.frame = CGRectMake(4, y, w - 8, 14);
    [sv addSubview:cap1];
    y += 20.0;

    ZYSettings *st = [ZYSettings shared];
    __weak ZYPanelView *ws = self;

    y = [self addSwitchRow:sv y:y title:@"总开关" sub:@"透视绘制总闸" on:st.master onChange:^(BOOL v) {
        [ZYSettings shared].master = v;
        [[ZYSettings shared] synchronize];
    }];
    y = [self addSwitchRow:sv y:y title:@"方框透视" sub:@"四角框线 + 细描边" on:st.box onChange:^(BOOL v) {
        [ZYSettings shared].box = v;
        [[ZYSettings shared] synchronize];
    }];
    y = [self addSwitchRow:sv y:y title:@"射线" sub:@"屏幕底部指向目标脚底" on:st.snapline onChange:^(BOOL v) {
        [ZYSettings shared].snapline = v;
        [[ZYSettings shared] synchronize];
    }];
    y = [self addSwitchRow:sv y:y title:@"血量条" sub:@"方框左侧显示剩余血量" on:st.health onChange:^(BOOL v) {
        [ZYSettings shared].health = v;
        [[ZYSettings shared] synchronize];
    }];
    y = [self addSwitchRow:sv y:y title:@"距离显示" sub:@"目标脚下显示距离（米）" on:st.distance onChange:^(BOOL v) {
        [ZYSettings shared].distance = v;
        [[ZYSettings shared] synchronize];
    }];
    y = [self addSwitchRow:sv y:y title:@"英雄编号" sub:@"方框上方显示英雄 ID" on:st.heroLabel onChange:^(BOOL v) {
        [ZYSettings shared].heroLabel = v;
        [[ZYSettings shared] synchronize];
    }];
    y = [self addSwitchRow:sv y:y title:@"显示队友" sub:@"关闭后仅显示敌方目标" on:st.teammates onChange:^(BOOL v) {
        [ZYSettings shared].teammates = v;
        [[ZYSettings shared] synchronize];
    }];

    y += 6.0;
    UILabel *cap2 = [self makeLabel:@"参数" size:10.5 weight:UIFontWeightSemibold color:kZYAccent];
    cap2.frame = CGRectMake(4, y, w - 8, 14);
    [sv addSubview:cap2];
    y += 20.0;

    y = [self addSliderRow:sv y:y title:@"视野范围" value:st.maxDist minV:10.0 maxV:120.0 fmt:@"%.0f m" onChange:^(CGFloat v) {
        [ZYSettings shared].maxDist = round(v);
        [[ZYSettings shared] synchronize];
    }];
    y = [self addSliderRow:sv y:y title:@"方框线宽" value:st.lineWidth minV:0.8 maxV:4.0 fmt:@"%.1f px" onChange:^(CGFloat v) {
        [ZYSettings shared].lineWidth = v;
        [[ZYSettings shared] synchronize];
    }];

    y += 6.0;
    y = [self addSwitchRow:sv y:y title:@"演示模式" sub:@"无需游戏偏移，模拟目标预览" on:st.demo onChange:^(BOOL v) {
        [ZYSettings shared].demo = v;
        [[ZYSettings shared] synchronize];
    }];

    UIButton *reset = [UIButton buttonWithType:UIButtonTypeCustom];
    reset.frame = CGRectMake(0, y, w, 38.0);
    reset.layer.cornerRadius = 12.0;
    reset.layer.cornerCurve = kCACornerCurveContinuous;
    reset.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    [reset setTitle:@"恢复默认设置" forState:UIControlStateNormal];
    reset.titleLabel.font = ZYFont(12.5, UIFontWeightSemibold);
    [reset setTitleColor:ZYHex(0xF5F5FA, 0.92) forState:UIControlStateNormal];
    [reset addAction:[UIAction actionWithHandler:^(__kindof UIAction * _Nonnull action) {
        [[ZYSettings shared] resetDefaults];
        [ws rebuildContent];
    }] forControlEvents:UIControlEventTouchUpInside];
    [sv addSubview:reset];
    y += 46.0;

    sv.contentSize = CGSizeMake(w, y);
}

- (CGFloat)addSwitchRow:(UIView *)parent y:(CGFloat)y title:(NSString *)title sub:(NSString *)sub on:(BOOL)on onChange:(void (^)(BOOL))cb {
    CGFloat w = parent.bounds.size.width;
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(0, y, w, 48.0)];
    card.backgroundColor = kZYCardBg;
    card.layer.cornerRadius = 13.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = kZYCardLine;
    [parent addSubview:card];

    UILabel *t = [self makeLabel:title size:13.0 weight:UIFontWeightSemibold color:kZYText];
    t.frame = CGRectMake(14, 7, w - 82, 18);
    [card addSubview:t];

    UILabel *s = [self makeLabel:sub size:10.0 weight:UIFontWeightRegular color:kZYSubText];
    s.frame = CGRectMake(14, 25, w - 82, 14);
    [card addSubview:s];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.onTintColor = kZYAccent;
    sw.on = on;
    sw.transform = CGAffineTransformMakeScale(0.82, 0.82);
    [sw sizeToFit];
    sw.center = CGPointMake(w - 14.0 - sw.bounds.size.width * 0.5, 24.0);
    [card addSubview:sw];

    __weak UISwitch *wsw = sw;
    [sw addAction:[UIAction actionWithHandler:^(__kindof UIAction * _Nonnull action) {
        if (cb) cb(wsw.isOn);
    }] forControlEvents:UIControlEventValueChanged];

    return y + 48.0 + 7.0;
}

- (CGFloat)addSliderRow:(UIView *)parent y:(CGFloat)y title:(NSString *)title value:(CGFloat)value minV:(CGFloat)minV maxV:(CGFloat)maxV fmt:(NSString *)fmt onChange:(void (^)(CGFloat))cb {
    CGFloat w = parent.bounds.size.width;
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(0, y, w, 62.0)];
    card.backgroundColor = kZYCardBg;
    card.layer.cornerRadius = 13.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = kZYCardLine;
    [parent addSubview:card];

    UILabel *t = [self makeLabel:title size:13.0 weight:UIFontWeightSemibold color:kZYText];
    t.frame = CGRectMake(14, 8, 140, 18);
    [card addSubview:t];

    UILabel *val = [self makeLabel:[NSString stringWithFormat:fmt, value]
                              size:12.0
                            weight:UIFontWeightBold
                             color:kZYAccent2];
    val.textAlignment = NSTextAlignmentRight;
    val.frame = CGRectMake(w - 14 - 96, 8, 96, 18);
    [card addSubview:val];

    UISlider *sl = [[UISlider alloc] initWithFrame:CGRectMake(14, 30, w - 28, 26)];
    sl.minimumValue = (float)minV;
    sl.maximumValue = (float)maxV;
    sl.value = (float)value;
    sl.minimumTrackTintColor = kZYAccent;
    sl.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    [card addSubview:sl];

    __weak UILabel *wval = val;
    [sl addAction:[UIAction actionWithHandler:^(__kindof UIAction * _Nonnull action) {
        UISlider *s = (UISlider *)action.sender;
        if (![s isKindOfClass:[UISlider class]]) return;
        if (wval) wval.text = [NSString stringWithFormat:fmt, (CGFloat)s.value];
        if (cb) cb((CGFloat)s.value);
    }] forControlEvents:UIControlEventValueChanged];

    return y + 62.0 + 7.0;
}

- (void)buildLogTab {
    UIScrollView *sv = [[UIScrollView alloc] initWithFrame:_content.bounds];
    sv.showsVerticalScrollIndicator = NO;
    sv.alwaysBounceVertical = YES;
    sv.backgroundColor = [UIColor clearColor];
    _tabLog = sv;
    [_content addSubview:sv];

    CGFloat w = sv.bounds.size.width;
    CGFloat y = 2.0;
    NSArray<NSDictionary *> *logs = ZYChangeLog();

    for (NSDictionary *entry in logs) {
        NSArray *items = entry[@"items"];
        if (![items isKindOfClass:[NSArray class]]) items = @[];
        CGFloat cardH = 42.0 + items.count * 19.0 + 8.0;

        UIView *card = [[UIView alloc] initWithFrame:CGRectMake(0, y, w, cardH)];
        card.backgroundColor = kZYCardBg;
        card.layer.cornerRadius = 14.0;
        card.layer.cornerCurve = kCACornerCurveContinuous;
        card.layer.borderWidth = 0.5;
        card.layer.borderColor = kZYCardLine;
        [sv addSubview:card];

        UILabel *ver = [self makeLabel:entry[@"ver"] size:13.0 weight:UIFontWeightBold color:kZYText];
        CGSize vs = [ver sizeThatFits:CGSizeMake(160, 20)];
        ver.frame = CGRectMake(14, 11, vs.width + 2.0, 18);
        [card addSubview:ver];

        UILabel *date = [self makeLabel:entry[@"date"] size:10.0 weight:UIFontWeightRegular color:kZYSubText];
        date.textAlignment = NSTextAlignmentRight;
        date.frame = CGRectMake(w - 14 - 66, 13, 66, 14);
        [card addSubview:date];

        CGFloat titleX = 14 + vs.width + 10.0;
        CGFloat titleW = (w - 14 - 66 - 8) - titleX;
        if (titleW > 20.0) {
            UILabel *ttl = [self makeLabel:entry[@"title"] size:11.0 weight:UIFontWeightSemibold color:kZYAccent];
            ttl.frame = CGRectMake(titleX, 12, titleW, 16);
            [card addSubview:ttl];
        }

        for (NSUInteger i = 0; i < items.count; i++) {
            CGFloat iy = 38.0 + i * 19.0;
            UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(16, iy + 6.0, 4.0, 4.0)];
            dot.layer.cornerRadius = 2.0;
            dot.backgroundColor = kZYAccent;
            [card addSubview:dot];

            UILabel *line = [self makeLabel:[items objectAtIndex:i]
                                       size:10.5
                                     weight:UIFontWeightRegular
                                      color:ZYHex(0xC4C4D4, 1.0)];
            line.frame = CGRectMake(27, iy, w - 27 - 12, 16);
            [card addSubview:line];
        }

        y += cardH + 8.0;
    }

    sv.contentSize = CGSizeMake(w, y);
}

#pragma mark 抓取页

- (void)buildProbeTab {
    UIScrollView *sv = [[UIScrollView alloc] initWithFrame:_content.bounds];
    sv.showsVerticalScrollIndicator = NO;
    sv.alwaysBounceVertical = YES;
    sv.backgroundColor = [UIColor clearColor];
    _tabProbe = sv;
    [_content addSubview:sv];

    CGFloat w = sv.bounds.size.width;
    CGFloat y = 2.0;
    __weak ZYPanelView *ws = self;

    UILabel *cap = [self makeLabel:@"内存抓取（结果发给作者定位偏移）"
                              size:10.5
                            weight:UIFontWeightSemibold
                             color:kZYAccent];
    cap.frame = CGRectMake(4, y, w - 8, 14);
    [sv addSubview:cap];
    y += 20.0;

    UILabel *desc = [self makeLabel:@"训练营/对局中：人物站定 → 点 ①；走 2~3 秒停稳 → 点 ②；再点 ③；把 Documents/zy_diff.txt 发给知遥。"
                              size:10.0
                            weight:UIFontWeightRegular
                             color:kZYSubText];
    desc.numberOfLines = 2;
    desc.frame = CGRectMake(4, y, w - 8, 30);
    [sv addSubview:desc];
    y += 36.0;

    y = [self addActionButton:sv y:y title:@"① 站立采样" sub:@"站着不动时点击，整段内存镜像到 zy_raw.bin" primary:NO act:^{
        if (ws) [ws runProbeAction:1];
    }];
    y = [self addActionButton:sv y:y title:@"② 移动抓取" sub:@"向前走 2~3 秒后点击，逐字节差分写 zy_diff.txt" primary:NO act:^{
        if (ws) [ws runProbeAction:2];
    }];
    y = [self addActionButton:sv y:y title:@"③ 指针回溯" sub:@"回溯指向候选结构的指针引用" primary:NO act:^{
        if (ws) [ws runProbeAction:3];
    }];
    y = [self addActionButton:sv y:y title:@"④ 地址转储" sub:@"按 zy_targets.txt 里的地址导出基线+当前窗口" primary:NO act:^{
        if (ws) [ws runProbeAction:6];
    }];
    y = [self addActionButton:sv y:y title:@"环境报告" sub:@"镜像基址 / 设备 / 应用信息" primary:NO act:^{
        if (ws) [ws runProbeAction:0];
    }];
    y = [self addActionButton:sv y:y title:@"复制报告" sub:@"复制到剪贴板，粘贴发给知遥" primary:YES act:^{
        if (ws) [ws runProbeAction:4];
    }];
    y = [self addActionButton:sv y:y title:@"清空报告" sub:@"重新开始一轮抓取" primary:NO act:^{
        if (ws) [ws runProbeAction:5];
    }];

    UILabel *status = [self makeLabel:@"状态：空闲" size:10.5 weight:UIFontWeightMedium color:kZYSubText];
    status.numberOfLines = 0;
    CGSize sts = [status sizeThatFits:CGSizeMake(w - 8, 90)];
    status.frame = CGRectMake(4, y, w - 8, MAX(16.0, sts.height));
    [sv addSubview:status];
    _probeStatus = status;
    y += MAX(16.0, sts.height) + 8.0;

    UITextView *tv = [[UITextView alloc] initWithFrame:CGRectMake(0, y, w, 118.0)];
    tv.backgroundColor = ZYHex(0x000000, 0.42);
    tv.textColor = ZYHex(0xC8C8D8, 1.0);
    tv.font = [UIFont monospacedSystemFontOfSize:8.0 weight:UIFontWeightRegular];
    tv.layer.cornerRadius = 10.0;
    tv.layer.cornerCurve = kCACornerCurveContinuous;
    tv.clipsToBounds = YES;
    tv.editable = NO;
    tv.selectable = YES;
    tv.scrollEnabled = YES;
    tv.textContainerInset = UIEdgeInsetsMake(6, 6, 6, 6);
    ZYProbe *probe = [ZYProbe shared];
    tv.text = probe.lastReport.length ? probe.lastReport : @"（尚未生成报告）";
    [sv addSubview:tv];
    _probePreview = tv;
    y += 118.0 + 12.0;

    sv.contentSize = CGSizeMake(w, y);
}

- (CGFloat)addActionButton:(UIView *)parent y:(CGFloat)y title:(NSString *)title sub:(NSString *)sub primary:(BOOL)primary act:(void (^)(void))act {
    CGFloat w = parent.bounds.size.width;
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.frame = CGRectMake(0, y, w, 46.0);
    btn.layer.cornerRadius = 13.0;
    btn.layer.cornerCurve = kCACornerCurveContinuous;
    btn.backgroundColor = primary ? kZYAccent : kZYCardBg;
    if (!primary) {
        btn.layer.borderWidth = 0.5;
        btn.layer.borderColor = kZYCardLine;
    }
    [parent addSubview:btn];

    UILabel *t = [self makeLabel:title
                            size:13.0
                          weight:UIFontWeightSemibold
                           color:(primary ? [UIColor whiteColor] : kZYText)];
    t.frame = CGRectMake(14, 7, w - 28, 18);
    t.userInteractionEnabled = NO;
    [btn addSubview:t];

    UILabel *s = [self makeLabel:sub
                            size:10.0
                          weight:UIFontWeightRegular
                           color:(primary ? ZYHex(0xFFFFFF, 0.82) : kZYSubText)];
    s.frame = CGRectMake(14, 25, w - 28, 14);
    s.userInteractionEnabled = NO;
    [btn addSubview:s];

    [btn addAction:[UIAction actionWithHandler:^(__kindof UIAction * _Nonnull action) {
        if (act) act();
    }] forControlEvents:UIControlEventTouchUpInside];
    return y + 46.0 + 7.0;
}

- (void)runProbeAction:(NSInteger)which {
    ZYProbe *probe = [ZYProbe shared];
    __weak ZYPanelView *weakSelf = self;

    if (which == 4) {   // 复制
        if (probe.lastReport.length == 0) {
            if (_probeStatus) _probeStatus.text = @"状态：报告为空，请先执行 ① ②";
            return;
        }
        [UIPasteboard generalPasteboard].string = probe.lastReport;
        if (_probeStatus) {
            _probeStatus.text = [NSString stringWithFormat:@"已复制 %ld 字符到剪贴板，直接粘贴发给知遥即可",
                                 (long)probe.lastReport.length];
        }
        return;
    }
    if (which == 5) {   // 清空
        [probe clearReport];
        if (_probeStatus) _probeStatus.text = @"状态：已清空，可重新开始抓取";
        if (_probePreview) _probePreview.text = @"（尚未生成报告）";
        return;
    }
    if (probe.busy) {
        if (_probeStatus) _probeStatus.text = @"状态：正在处理上一个任务，请稍候…";
        return;
    }

    if (_probeStatus) {
        _probeStatus.text = (which == 1) ? @"状态：① 正在镜像内存，请稍候…"
                           : (which == 2) ? @"状态：② 正在逐字节差分，请稍候…"
                           : (which == 3) ? @"状态：③ 正在回溯指针，请稍候…"
                           : (which == 6) ? @"状态：④ 正在按地址转储，请稍候…"
                           : @"状态：正在生成环境报告…";
    }

    void (^done)(NSString *) = ^(NSString *summary) {
        ZYPanelView *ss = weakSelf;
        if (!ss) return;
        if (ss->_probeStatus) ss->_probeStatus.text = summary ?: @"";
        if (ss->_probePreview) {
            ss->_probePreview.text = probe.lastReport.length ? probe.lastReport : @"（尚未生成报告）";
            [ss->_probePreview setContentOffset:CGPointZero animated:NO];
        }
    };

    switch (which) {
        case 0: [probe environmentReportWithCompletion:done]; break;
        case 1: [probe takeSnapshotWithCompletion:done]; break;
        case 2: [probe captureMovedWithCompletion:done]; break;
        case 6: [probe dumpTargetsWithCompletion:done]; break;
        default: [probe pointerTraceWithCompletion:done]; break;
    }
}

- (void)buildAboutTab {
    UIScrollView *sv = [[UIScrollView alloc] initWithFrame:_content.bounds];
    sv.showsVerticalScrollIndicator = NO;
    sv.alwaysBounceVertical = YES;
    sv.backgroundColor = [UIColor clearColor];
    _tabAbout = sv;
    [_content addSubview:sv];

    CGFloat w = sv.bounds.size.width;
    CGFloat y = 8.0;

    // 头像（带阴影的外壳 + 渐变圆）
    UIView *avatarWrap = [[UIView alloc] initWithFrame:CGRectMake(w * 0.5 - 36.0, y, 72.0, 72.0)];
    avatarWrap.layer.shadowColor = kZYAccent.CGColor;
    avatarWrap.layer.shadowOpacity = 0.55;
    avatarWrap.layer.shadowRadius = 14.0;
    avatarWrap.layer.shadowOffset = CGSizeMake(0, 6.0);
    [sv addSubview:avatarWrap];

    UIView *avatar = [[UIView alloc] initWithFrame:avatarWrap.bounds];
    avatar.layer.cornerRadius = 36.0;
    avatar.layer.cornerCurve = kCACornerCurveContinuous;
    avatar.clipsToBounds = YES;
    CAGradientLayer *grad = [CAGradientLayer layer];
    grad.frame = avatar.bounds;
    grad.colors = @[(id)ZYHex(0x8B5CF6, 1.0).CGColor, (id)ZYHex(0x22D3EE, 1.0).CGColor];
    grad.startPoint = CGPointMake(0.0, 0.0);
    grad.endPoint = CGPointMake(1.0, 1.0);
    [avatar.layer addSublayer:grad];
    UILabel *glyph = [self makeLabel:@"遥" size:28.0 weight:UIFontWeightHeavy color:[UIColor whiteColor]];
    glyph.textAlignment = NSTextAlignmentCenter;
    glyph.frame = avatar.bounds;
    [avatar addSubview:glyph];
    [avatarWrap addSubview:avatar];
    y += 72.0 + 12.0;

    UILabel *name = [self makeLabel:ZY_AUTHOR size:20.0 weight:UIFontWeightBold color:kZYText];
    name.textAlignment = NSTextAlignmentCenter;
    name.frame = CGRectMake(0, y, w, 26);
    [sv addSubview:name];
    y += 27.0;

    UILabel *role = [self makeLabel:@"作者  ·  逆向工程 / iOS 插件" size:11.0 weight:UIFontWeightMedium color:kZYSubText];
    role.textAlignment = NSTextAlignmentCenter;
    role.frame = CGRectMake(0, y, w, 16);
    [sv addSubview:role];
    y += 26.0;

    UIButton *gh = [UIButton buttonWithType:UIButtonTypeCustom];
    gh.frame = CGRectMake((w - 196.0) * 0.5, y, 196.0, 32.0);
    gh.layer.cornerRadius = 16.0;
    gh.layer.borderWidth = 1.0;
    gh.layer.borderColor = ZYHex(0x8B5CF6, 0.8).CGColor;
    gh.backgroundColor = ZYHex(0x8B5CF6, 0.14);
    [gh setTitle:[NSString stringWithFormat:@"GitHub  @%@", ZY_GITHUB] forState:UIControlStateNormal];
    gh.titleLabel.font = ZYFont(11.5, UIFontWeightSemibold);
    [gh setTitleColor:ZYHex(0xC4B5FD, 1.0) forState:UIControlStateNormal];
    [gh addAction:[UIAction actionWithHandler:^(__kindof UIAction * _Nonnull action) {
        NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"https://github.com/%@", ZY_GITHUB]];
        if (u) [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
    }] forControlEvents:UIControlEventTouchUpInside];
    [sv addSubview:gh];
    y += 32.0 + 16.0;

    // 信息卡
    NSArray<NSArray<NSString *> *> *rows = @[
        @[@"插件名称", ZY_NAME],
        @[@"版本 / 构建", [NSString stringWithFormat:@"v%@ (%@)", ZY_VERSION, ZY_BUILD]],
        @[@"适配系统", @"iOS 15.0 – 16.4.1"],
        @[@"设备架构", @"arm64 / arm64e"],
        @[@"更新日志", [NSString stringWithFormat:@"共 %lu 个版本", (unsigned long)ZYChangeLog().count]],
    ];
    CGFloat cardH = rows.count * 28.0 + 8.0;
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(0, y, w, cardH)];
    card.backgroundColor = kZYCardBg;
    card.layer.cornerRadius = 14.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = kZYCardLine;
    [sv addSubview:card];

    for (NSUInteger i = 0; i < rows.count; i++) {
        NSArray<NSString *> *r = rows[i];
        CGFloat ry = 6.0 + i * 28.0;
        UILabel *k = [self makeLabel:r[0] size:11.0 weight:UIFontWeightMedium color:kZYSubText];
        k.frame = CGRectMake(14, ry + 4.0, 100, 16);
        [card addSubview:k];

        UILabel *v = [self makeLabel:r[1] size:11.0 weight:UIFontWeightSemibold color:kZYText];
        v.textAlignment = NSTextAlignmentRight;
        v.frame = CGRectMake(w - 14 - 160, ry + 4.0, 160, 16);
        [card addSubview:v];

        if (i + 1 < rows.count) {
            UIView *sep = [[UIView alloc] initWithFrame:CGRectMake(14, ry + 27.0, w - 28, 0.5)];
            sep.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
            [card addSubview:sep];
        }
    }
    y += cardH + 12.0;

    // 免责声明
    UILabel *tip = [self makeLabel:@"免责声明：本插件仅供学习交流与逆向技术研究使用，请在下载后 24 小时内删除，不得用于任何商业用途。使用本插件产生的一切后果由使用者自行承担，作者不承担任何责任。"
                              size:10.0
                            weight:UIFontWeightRegular
                             color:ZYHex(0x8A8A9E, 1.0)];
    tip.numberOfLines = 0;
    CGSize ts = [tip sizeThatFits:CGSizeMake(w - 8.0, 200.0)];
    tip.frame = CGRectMake(4, y, w - 8.0, ts.height);
    [sv addSubview:tip];
    y += ts.height + 12.0;

    sv.contentSize = CGSizeMake(w, y);
}

#pragma mark 底栏

- (void)buildFooter {
    UIView *sep = [[UIView alloc] initWithFrame:CGRectMake(16, _panelH - 34.0, _panelW - 32, 0.5)];
    sep.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    [self addSubview:sep];

    NSString *foot = [NSString stringWithFormat:@"by %@  ·  GitHub @%@", ZY_AUTHOR, ZY_GITHUB];
    UILabel *l = [self makeLabel:foot size:10.0 weight:UIFontWeightMedium color:kZYSubText];
    l.textAlignment = NSTextAlignmentCenter;
    l.frame = CGRectMake(0, _panelH - 27.0, _panelW, 14);
    [self addSubview:l];
}

@end

#pragma mark - 悬浮球

@interface ZYBallView : UIView
@property (nonatomic, copy) void (^onTap)(void);
@end

@implementation ZYBallView {
    CGPoint _startCenter;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        self.layer.cornerRadius = frame.size.width * 0.5;
        self.layer.masksToBounds = YES;
        self.layer.borderWidth = 1.2;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.35].CGColor;

        CAGradientLayer *g = [CAGradientLayer layer];
        g.frame = self.bounds;
        g.colors = @[(id)ZYHex(0x8B5CF6, 0.98).CGColor, (id)ZYHex(0x6D28D9, 0.98).CGColor];
        g.startPoint = CGPointMake(0.0, 0.0);
        g.endPoint = CGPointMake(1.0, 1.0);
        [self.layer addSublayer:g];

        UILabel *l = [[UILabel alloc] initWithFrame:self.bounds];
        l.text = @"遥";
        l.textAlignment = NSTextAlignmentCenter;
        l.textColor = [UIColor whiteColor];
        l.font = ZYFont(19.0, UIFontWeightBold);
        l.userInteractionEnabled = NO;
        [self addSubview:l];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
        [self addGestureRecognizer:tap];
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        [self addGestureRecognizer:pan];
    }
    return self;
}

- (void)handleTap:(UITapGestureRecognizer *)g {
    if (self.onTap) self.onTap();
}

- (void)handlePan:(UIPanGestureRecognizer *)g {
    UIView *sv = self.superview;
    if (!sv) return;
    CGPoint t = [g translationInView:sv];
    if (g.state == UIGestureRecognizerStateBegan) {
        _startCenter = self.center;
    }
    CGFloat r = self.bounds.size.width * 0.5;
    CGPoint c = CGPointMake(_startCenter.x + t.x, _startCenter.y + t.y);
    c.x = MIN(MAX(c.x, r + 6.0), sv.bounds.size.width - r - 6.0);
    c.y = MIN(MAX(c.y, r + 6.0), sv.bounds.size.height - r - 6.0);
    self.center = c;
}

@end

#pragma mark - 总控

@interface ZYOverlay ()
@property (nonatomic, strong) ZYWindow *window;
@property (nonatomic, strong) ZYEspView *espView;
@property (nonatomic, strong) ZYPanelView *panel;
@property (nonatomic, strong) ZYBallView *ball;
@end

@implementation ZYOverlay {
    int _attempts;
}

+ (instancetype)shared {
    static ZYOverlay *ins;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ins = [[ZYOverlay alloc] init];
    });
    return ins;
}

- (UIWindowScene *)activeScene {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        if (s.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)s;
        }
    }
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)s;
        }
    }
    return nil;
}

- (void)install {
    if (self.window) return;

    UIWindowScene *scene = [self activeScene];
    if (!scene) {
        if (_attempts == 0) ZYBootMark("overlay: waiting for UIWindowScene");
        if (_attempts++ < 80) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self install];
            });
        }
        return;
    }

    ZYBootMark("overlay: scene ready, creating window (stage=%u)", gZYOff.stage);
    if (gZYOff.stage >= 3) {
        ZYBootMark("overlay: stage>=3 -> skip window");
        return;
    }
    ZYWindow *win = [[ZYWindow alloc] initWithWindowScene:scene];
    CGRect sb = scene.coordinateSpace.bounds;
    if (sb.size.width < 10.0) sb = [UIScreen mainScreen].bounds;
    ZYBootMark("overlay: screen %.0fx%.0f", sb.size.width, sb.size.height);
    win.frame = sb;
    win.backgroundColor = [UIColor clearColor];
    win.windowLevel = UIWindowLevelAlert + 100.0;
    ZYBootMark("overlay: window configured");
    win.rootViewController = [[UIViewController alloc] init];
    ZYBootMark("overlay: rootVC set");
    win.rootViewController.view.backgroundColor = [UIColor clearColor];

    UIView *root = win.rootViewController.view;
    CGRect b = root.bounds;
    ZYBootMark("overlay: root view accessed %.0fx%.0f", b.size.width, b.size.height);

    if (gZYOff.stage == 2) {
        win.hidden = NO;
        self.window = win;
        ZYBootMark("overlay: stage=2 shown (window only)");
        return;
    }

    // 1. ESP 画布（不接收触摸）
    self.espView = [[ZYEspView alloc] initWithFrame:b];
    self.espView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    ZYBootMark("overlay: espView created");
    [root addSubview:self.espView];
    ZYBootMark("overlay: espView added");

    if (gZYOff.stage == 1) {
        win.hidden = NO;
        self.window = win;
        ZYBootMark("overlay: stage=1 shown (window+esp)");
        return;
    }

    // 2. 控制面板
    CGFloat pw = 320.0;
    CGFloat ph = 468.0;
    CGFloat margin = 12.0;
    CGFloat px = MAX(margin, b.size.width - pw - margin);
    CGFloat py = MAX(56.0, b.size.height * 0.13);
    if (py + ph > b.size.height - 8.0) py = MAX(margin, b.size.height - ph - 8.0);
    ZYBootMark("overlay: creating panel");
    self.panel = [[ZYPanelView alloc] initWithFrame:CGRectMake(px, py, pw, ph)];
    ZYBootMark("overlay: panel created");
    __weak ZYOverlay *ws = self;
    self.panel.onCollapse = ^{
        [ws collapse];
    };
    [root addSubview:self.panel];
    ZYBootMark("overlay: panel added");

    // 3. 悬浮球（收起后显示）
    CGFloat bs = 52.0;
    self.ball = [[ZYBallView alloc] initWithFrame:CGRectMake(b.size.width - bs - 12.0,
                                                            MAX(80.0, b.size.height * 0.32),
                                                            bs, bs)];
    ZYBootMark("overlay: ball created");
    self.ball.hidden = YES;
    self.ball.onTap = ^{
        [ws expand];
    };
    [root addSubview:self.ball];
    ZYBootMark("overlay: ball added");

    win.panel = self.panel;
    win.ball = self.ball;
    win.hidden = NO;
    self.window = win;
    ZYBootMark("overlay: window shown (panel=%.0fx%.0f)", pw, ph);

    // 4. 前后台切换
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self
           selector:@selector(appDidBackground:)
               name:UIApplicationDidEnterBackgroundNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(appWillForeground:)
               name:UIApplicationWillEnterForegroundNotification
             object:nil];

    ZYLog(@"overlay installed · screen=%.0fx%.0f", b.size.width, b.size.height);
}

- (void)collapse {
    self.panel.hidden = YES;
    self.ball.hidden = NO;
    self.panel.alpha = 1.0;
}

- (void)expand {
    self.ball.hidden = YES;
    self.panel.hidden = NO;
    self.panel.alpha = 0.0;
    self.panel.transform = CGAffineTransformMakeScale(0.94, 0.94);
    [UIView animateWithDuration:0.22
                          delay:0.0
         usingSpringWithDamping:0.82
          initialSpringVelocity:0.4
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.panel.alpha = 1.0;
        self.panel.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)appDidBackground:(NSNotification *)n {
    self.window.hidden = YES;
}

- (void)appWillForeground:(NSNotification *)n {
    self.window.hidden = NO;
}

@end
