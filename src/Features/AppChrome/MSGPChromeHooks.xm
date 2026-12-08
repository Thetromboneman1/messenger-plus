// App chrome: the settings entry point and the launch bootstrap.
//
// A long-press on the Messenger wordmark above the chat list opens settings.
// The wordmark is the hook target because it is name-stable and laid out as
// soon as the chat list appears, unlike the thread-list controller, whose name
// is Swift-mangled and moves between builds. Anything that needs Messenger's
// own UI to exist first belongs in the MSGP_ONCE(gBootstrapped) block below:
// the %ctor has no window yet.

#import "MSGPlus.h"
#import "MSGPPrefs.h"
#import "MSGPHeaders.h"
#import "MSGPCacheCleaner.h"
#import "MSGPSettingsController.h"
#import "MSGPTrace.h"
#import "MSGPUpdateChecker.h"
#import "MSGPWelcomeController.h"

#import <objc/runtime.h>

static const void *kMSGPWordmarkGestureKey = &kMSGPWordmarkGestureKey;

#pragma mark - Settings gesture

@interface MSGPSettingsGesture : UILongPressGestureRecognizer
@end
@implementation MSGPSettingsGesture
@end

@interface MSGPSettingsTarget : NSObject
@end

@implementation MSGPSettingsTarget

+ (instancetype)shared {
    static MSGPSettingsTarget *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[self alloc] init]; });
    return shared;
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateBegan) return;

    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc]
        initWithStyle:UIImpactFeedbackStyleMedium];
    [feedback impactOccurred];

    [MSGPSettingsController presentFromViewController:nil];
}

@end

#pragma mark - Settings entry point + launch bootstrap

/// Defined in MSGPEntry.xm, which owns the launch counters.
extern void MSGPLogLaunchCost(void);

%group MSGPChrome

%hook MSGMessengerWordmarkView

- (void)layoutSubviews {
    %orig;

    MSGP_GUARD(@"chrome",
        self.userInteractionEnabled = YES;
        if (!objc_getAssociatedObject(self, kMSGPWordmarkGestureKey)) {
            MSGPSettingsGesture *gesture =
                [[MSGPSettingsGesture alloc] initWithTarget:MSGPSettingsTarget.shared
                                                     action:@selector(handleLongPress:)];
            gesture.minimumPressDuration = 0.5;
            gesture.cancelsTouchesInView = NO;
            [self addGestureRecognizer:gesture];
            objc_setAssociatedObject(self, kMSGPWordmarkGestureKey, gesture,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }

        MSGP_ONCE(gBootstrapped) {
            MSGPLog(@"chat list is up");
            MSGPLogLaunchCost();
            [MSGPCacheCleaner clearCachesAtLaunchIfDue];
            [MSGPWelcomeController presentIfNeeded];
            [MSGPUpdateChecker checkOnLaunch];
        }
    );
}

%end

%end // MSGPChrome

void MSGPInitChromeHooks(void) {
    if (objc_getClass("MSGMessengerWordmarkView")) {
        MSGP_ONCE(gChrome) { %init(MSGPChrome); }
    }
}
