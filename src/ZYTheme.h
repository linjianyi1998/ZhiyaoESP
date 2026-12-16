//
//  ZYTheme.h
//  知遥·王者透视 —— 配色与字体
//

#pragma once
#import <UIKit/UIKit.h>

static inline UIColor *ZYHex(uint32_t hex, CGFloat alpha) {
    return [UIColor colorWithRed:((hex >> 16) & 0xFF) / 255.0
                           green:((hex >> 8) & 0xFF) / 255.0
                            blue:(hex & 0xFF) / 255.0
                           alpha:alpha];
}

static inline UIFont *ZYFont(CGFloat size, UIFontWeight weight) {
    UIFont *base = [UIFont systemFontOfSize:size weight:weight];
    if (@available(iOS 13.0, *)) {
        UIFontDescriptor *d = [base.fontDescriptor fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded];
        if (d) {
            UIFont *f = [UIFont fontWithDescriptor:d size:size];
            if (f) return f;
        }
    }
    return base;
}

#define kZYAccent    ZYHex(0x8B5CF6, 1.0)
#define kZYAccent2   ZYHex(0x22D3EE, 1.0)
#define kZYText      ZYHex(0xF5F5FA, 1.0)
#define kZYSubText   ZYHex(0x9A9AAE, 1.0)
#define kZYCardBg    ZYHex(0xFFFFFF, 0.055)
#define kZYCardLine  [UIColor colorWithWhite:1.0 alpha:0.06].CGColor
#define kZYGreen     ZYHex(0x30D158, 1.0)
#define kZYYellow    ZYHex(0xFFD60A, 1.0)
#define kZYRed       ZYHex(0xFF4D4F, 1.0)
#define kZYCyan      ZYHex(0x34D399, 1.0)
#define kZYOrange    ZYHex(0xFBBF24, 1.0)
