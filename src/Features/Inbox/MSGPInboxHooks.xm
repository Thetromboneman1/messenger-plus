// The inbox "People you may know" strip is one self-sizing thread-list row:
// LSMountableTableViewCell measures its mounted content with Auto Layout and
// caches that as the row height. Emptying the controller's view and pinning it
// to zero height makes that measure collapse to nothing, so the row reclaims its
// space instead of leaving a gap. Re-applied on every layout because the list
// rebuilds the controller's content as suggestions refresh.

#import "MSGPHeaders.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <objc/runtime.h>

@interface MSGPeopleYouMayKnowHScrollListViewController : UIViewController
@end

static const char kMSGPPYMKZeroed = 0;

static void MSGPCollapsePYMK(UIViewController *controller) {
    UIView *view = controller.view;
    if (!view) return;

    for (UIView *child in [view.subviews copy]) {
        [child removeFromSuperview];
    }
    view.hidden = YES;
    view.translatesAutoresizingMaskIntoConstraints = NO;

    if (!objc_getAssociatedObject(controller, &kMSGPPYMKZeroed)) {
        [view.heightAnchor constraintEqualToConstant:0.0].active = YES;
        objc_setAssociatedObject(controller, &kMSGPPYMKZeroed, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

%group MSGPInbox

%hook MSGPeopleYouMayKnowHScrollListViewController

- (void)viewDidLoad {
    %orig;
    MSGP_GUARD(@"inbox",
               if (MSGPEnabled(MSGPKeyHidePeopleYouMayKnow)) MSGPCollapsePYMK(self));
}

- (void)viewDidLayoutSubviews {
    %orig;
    MSGP_GUARD(@"inbox",
               if (MSGPEnabled(MSGPKeyHidePeopleYouMayKnow)) MSGPCollapsePYMK(self));
}

%end

%end // MSGPInbox

void MSGPInitInboxHooks(void) {
    if (objc_getClass("MSGPeopleYouMayKnowHScrollListViewController")) {
        MSGP_ONCE(gInbox) {
            %init(MSGPInbox);
            MSGPDiag(@"inbox", @"people-you-may-know hook installed");
        }
    }
}
