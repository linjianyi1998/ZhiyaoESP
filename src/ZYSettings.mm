//
//  ZYSettings.mm
//  知遥·王者透视
//

#import "ZYSettings.h"
#import "ZYConfig.h"

@implementation ZYSettings {
    NSUserDefaults *_ud;
}

+ (instancetype)shared {
    static ZYSettings *ins;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ins = [[ZYSettings alloc] init];
    });
    return ins;
}

- (instancetype)init {
    if ((self = [super init])) {
        _ud = [NSUserDefaults standardUserDefaults];
        [self loadFactory];
        if ([_ud objectForKey:@"zy.master"] != nil) {
            [self loadFromDefaults];
        } else {
            [self synchronize];
        }
    }
    return self;
}

- (void)loadFactory {
    self.master = YES;
    self.box = YES;
    self.snapline = YES;
    self.health = YES;
    self.distance = YES;
    self.heroLabel = YES;
    self.teammates = NO;
    if (gZYOff.demoMode >= 0) {
        self.demo = (gZYOff.demoMode != 0);
    } else if (gZYOff.liveScan && gZYOff.patHeroList[0] == 0 && gZYOff.patMatrix[0] == 0) {
        self.demo = NO;   // v1.3.0：实时扫描模式优先于演示模式
    } else {
        self.demo = (gZYOff.patHeroList[0] == 0);
    }
    self.maxDist = 60.0;
    self.lineWidth = 1.6;
}

- (void)loadFromDefaults {
    self.master = [_ud boolForKey:@"zy.master"];
    self.box = [_ud boolForKey:@"zy.box"];
    self.snapline = [_ud boolForKey:@"zy.snapline"];
    self.health = [_ud boolForKey:@"zy.health"];
    self.distance = [_ud boolForKey:@"zy.distance"];
    self.heroLabel = [_ud boolForKey:@"zy.heroLabel"];
    self.teammates = [_ud boolForKey:@"zy.teammates"];
    self.demo = [_ud boolForKey:@"zy.demo"];
    // v1.3.0：首次升级到实时扫描模式时，自动关闭演示模式（之后尊重用户开关）
    NSString *ack = [_ud stringForKey:@"zy.liveAck"];
    if (gZYOff.liveScan && gZYOff.patHeroList[0] == 0 && gZYOff.patMatrix[0] == 0 &&
        ![ack isEqualToString:ZY_VERSION]) {
        self.demo = NO;
        [_ud setObject:ZY_VERSION forKey:@"zy.liveAck"];
    }
    self.maxDist = [_ud doubleForKey:@"zy.maxDist"];
    self.lineWidth = [_ud doubleForKey:@"zy.lineWidth"];
    if (self.maxDist < 5.0) self.maxDist = 60.0;
    if (self.lineWidth < 0.5) self.lineWidth = 1.6;
}

- (void)synchronize {
    [_ud setBool:self.master forKey:@"zy.master"];
    [_ud setBool:self.box forKey:@"zy.box"];
    [_ud setBool:self.snapline forKey:@"zy.snapline"];
    [_ud setBool:self.health forKey:@"zy.health"];
    [_ud setBool:self.distance forKey:@"zy.distance"];
    [_ud setBool:self.heroLabel forKey:@"zy.heroLabel"];
    [_ud setBool:self.teammates forKey:@"zy.teammates"];
    [_ud setBool:self.demo forKey:@"zy.demo"];
    [_ud setDouble:self.maxDist forKey:@"zy.maxDist"];
    [_ud setDouble:self.lineWidth forKey:@"zy.lineWidth"];
    [_ud synchronize];
}

- (void)resetDefaults {
    [self loadFactory];
    [self synchronize];
}

@end
