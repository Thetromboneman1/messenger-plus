// Custom fonts.
//
// UIFont's factory methods are the one chokepoint every UIKit (and SwiftUI,
// through its UIKit bridge) label passes to build a font. LightSpeedCore, which
// draws Messenger's UI, dispatches each of the selectors hooked here. The hook
// defers entirely to MSGPFontManager: when the feature is off it returns the
// app's own font unchanged, so a disabled feature changes nothing.

#import "MSGPlus.h"
#import "MSGPPrefs.h"
#import "MSGPFontManager.h"

#import <objc/runtime.h>

%group MSGPFonts

%hook UIFont

+ (UIFont *)systemFontOfSize:(CGFloat)fontSize {
    UIFont *orig = %orig;
    return [MSGPFontManager.shared applyToFont:orig];
}
+ (UIFont *)systemFontOfSize:(CGFloat)fontSize weight:(UIFontWeight)weight {
    UIFont *orig = %orig;
    return [MSGPFontManager.shared applyToFont:orig];
}
+ (UIFont *)boldSystemFontOfSize:(CGFloat)fontSize {
    UIFont *orig = %orig;
    return [MSGPFontManager.shared applyToFont:orig];
}
+ (UIFont *)italicSystemFontOfSize:(CGFloat)fontSize {
    UIFont *orig = %orig;
    return [MSGPFontManager.shared applyToFont:orig];
}
+ (UIFont *)monospacedSystemFontOfSize:(CGFloat)fontSize weight:(UIFontWeight)weight {
    UIFont *orig = %orig;
    return [MSGPFontManager.shared applyToFont:orig];
}
+ (UIFont *)monospacedDigitSystemFontOfSize:(CGFloat)fontSize weight:(UIFontWeight)weight {
    UIFont *orig = %orig;
    return [MSGPFontManager.shared applyToFont:orig];
}
+ (UIFont *)preferredFontForTextStyle:(UIFontTextStyle)style {
    UIFont *orig = %orig;
    return [MSGPFontManager.shared applyToFont:orig];
}
+ (UIFont *)preferredFontForTextStyle:(UIFontTextStyle)style
                compatibleWithTraitCollection:(UITraitCollection *)traitCollection {
    UIFont *orig = %orig;
    return [MSGPFontManager.shared applyToFont:orig];
}
+ (UIFont *)fontWithName:(NSString *)fontName size:(CGFloat)fontSize {
    UIFont *orig = %orig;
    return [MSGPFontManager.shared applyToFont:orig];
}
+ (UIFont *)fontWithDescriptor:(UIFontDescriptor *)descriptor size:(CGFloat)pointSize {
    UIFont *orig = %orig;
    return [MSGPFontManager.shared applyToFont:orig];
}

%end

%end // MSGPFonts

void MSGPInitFontHooks(void) {
    if (objc_getClass("UIFont")) {
        MSGP_ONCE(gFonts) {
            [MSGPFontManager.shared registerImportedFonts];
            %init(MSGPFonts);
        }
    }
}
