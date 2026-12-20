// The inbox "People you may know" strip is one self-sizing thread-list row:
// LSMountableTableViewCell measures its mounted content with a cached measure and
// reports that as the row height, so emptying the mounted controller's view alone
// leaves the row (and a black gap) at its old height. The fix reports a zero
// height for the row whose mounted view belongs to the strip's controller, and
// nudges the list to re-measure once so the cached height is dropped. The content
// is still emptied so nothing flashes before the row collapses.

#import "MSGPHeaders.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <objc/runtime.h>

@interface MSGPeopleYouMayKnowHScrollListViewController : UIViewController
@end

@interface LSMountableTableViewCell : UITableViewCell
@property (nonatomic, readonly) UIView *mountedView;
@end

static Class gPYMKClass;
static const char kMSGPPYMKRemeasured = 0;

// A mounted view's next responder is its own view controller, so the strip's row
// is the one whose mounted content is the people-you-may-know controller.
static BOOL MSGPCellIsPYMK(LSMountableTableViewCell *cell) {
    if (!gPYMKClass) return NO;
    UIView *mounted = cell.mountedView;
    return mounted && [mounted.nextResponder isKindOfClass:gPYMKClass];
}

static UIView *MSGPAncestorOfClass(UIView *view, Class cls) {
    while (view && ![view isKindOfClass:cls]) view = view.superview;
    return view;
}

static void MSGPCollapsePYMK(UIViewController *controller) {
    UIView *view = controller.view;
    if (!view) return;
    for (UIView *child in [view.subviews copy]) [child removeFromSuperview];
    view.hidden = YES;

    // The row keeps a cached height, so ask the list to re-measure it once; the
    // cell hooks below then report zero and the row reclaims its space.
    Class cellClass = objc_getClass("LSMountableTableViewCell");
    UIView *cell = cellClass ? MSGPAncestorOfClass(view, cellClass) : nil;
    UITableView *table = (UITableView *)MSGPAncestorOfClass(view, UITableView.class);
    if (cell && table && !objc_getAssociatedObject(controller, &kMSGPPYMKRemeasured)) {
        objc_setAssociatedObject(controller, &kMSGPPYMKRemeasured, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [cell invalidateIntrinsicContentSize];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (table.window) [table performBatchUpdates:nil completion:nil];
        });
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

%hook LSMountableTableViewCell

- (CGSize)sizeThatFits:(CGSize)size {
    CGSize s = %orig;
    MSGP_GUARD(@"inbox", {
        if (MSGPEnabled(MSGPKeyHidePeopleYouMayKnow) && MSGPCellIsPYMK(self)) s.height = 0;
    });
    return s;
}

- (CGSize)intrinsicContentSize {
    CGSize s = %orig;
    MSGP_GUARD(@"inbox", {
        if (MSGPEnabled(MSGPKeyHidePeopleYouMayKnow) && MSGPCellIsPYMK(self)) s.height = 0;
    });
    return s;
}

%end

%end // MSGPInbox

void MSGPInitInboxHooks(void) {
    if (objc_getClass("MSGPeopleYouMayKnowHScrollListViewController")) {
        MSGP_ONCE(gInbox) {
            gPYMKClass = objc_getClass("MSGPeopleYouMayKnowHScrollListViewController");
            %init(MSGPInbox);
            MSGPDiag(@"inbox", @"people-you-may-know hook installed");
        }
    }
}
