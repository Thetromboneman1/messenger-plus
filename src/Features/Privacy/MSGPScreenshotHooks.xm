// Two independent toggles. NoScreenshotDetection withholds the notice, sent
// along three paths (chat admin message, view-once, generic viewer), so all
// three are suppressed. AllowScreenCapture lets view-once media be captured at
// all: Messenger hides it with a secure UITextField canvas (dropped from a
// still) and an overlay -_didCaptureContent draws when recording starts, so
// the provider returns nil and that method is neutralised. Instants
// ("Quicksnap") carry their own capture-protection gate, so AllowScreenCapture
// also answers that gate NO and brings Instants under the same universal toggle.

#import "MSGPHeaders.h"
#import "MSGPPrefs.h"
#import "MSGPlus.h"

#import <objc/runtime.h>

/// Either toggle neutralises -_didCaptureContent.
static inline BOOL MSGPCaptureReactionSuppressed(void) {
    return MSGPEnabled(MSGPKeyNoScreenshotDetection) ||
           MSGPEnabled(MSGPKeyAllowScreenCapture);
}

#pragma mark - In-chat notice

%group MSGPScreenshotChat

%hook MSGMessageListViewController

- (void)_handleUserDidTakeScreenshot:(id)notification {
    if (MSGPEnabled(MSGPKeyNoScreenshotDetection)) return;
    %orig;
}

%end

%end // MSGPScreenshotChat

#pragma mark - Block-based screenshot observers

// The in-thread "You took a screenshot" notice is sent from a block the
// thread-view intent provider registers for UIApplicationUserDidTakeScreenshot,
// not from -_handleUserDidTakeScreenshot: above, so the per-controller hooks
// never see it. Wrap any block registered for that one notification: the
// wrapper drops it while the toggle is on, read live at fire time, which
// covers every block-based screenshot observer at a single point.

%group MSGPScreenshotNotification

%hook NSNotificationCenter

- (id)addObserverForName:(NSNotificationName)name
                  object:(id)object
                   queue:(NSOperationQueue *)queue
              usingBlock:(void (^)(NSNotification *note))block {
    if (![name isEqualToString:UIApplicationUserDidTakeScreenshotNotification]) {
        return %orig;
    }
    void (^guarded)(NSNotification *) = ^(NSNotification *note) {
        if (MSGPEnabled(MSGPKeyNoScreenshotDetection)) return;
        if (block) block(note);
    };
    return %orig(name, object, queue, guarded);
}

%end

%end // MSGPScreenshotNotification

#pragma mark - View-once and media viewer

%group MSGPScreenshotEphemeral

%hook MSGEphemeralMediaViewController

- (void)_didCaptureContent {
    if (MSGPCaptureReactionSuppressed()) return;
    %orig;
}

%end

%end // MSGPScreenshotEphemeral

%group MSGPScreenshotViewer

%hook LSMediaViewerViewController

- (void)_didCaptureContent {
    if (MSGPCaptureReactionSuppressed()) return;
    %orig;
}

%end

%end // MSGPScreenshotViewer

#pragma mark - Capture exclusion

%group MSGPCaptureExclusion

%hook MSGBlockScreenshotViewProvider

+ (id)createBlockScreenshotViewWithMailbox:(id)mailbox {
    if (!MSGPEnabled(MSGPKeyAllowScreenCapture)) return %orig;
    // Not nil: a caller themes the result without a nil check and crashes on it.
    // A plain view stands in for the secure canvas, same role but no capture
    // exclusion, so the media shows in a still and nothing derefs nil. The
    // identifier is kept in case a caller looks the view up by it.
    UIView *view = [[UIView alloc] init];
    view.accessibilityIdentifier = @"block-screenshot-view";
    return view;
}

%end

%end // MSGPCaptureExclusion

#pragma mark - Instants (Quicksnap) capture gate

// One policy call decides whether Instants build their secure capture canvas.

%group MSGPQuicksnapCapture

%hook _TtC18MSGQuicksnapGating18MSGQuicksnapGating

+ (BOOL)isScreenCaptureProtectionEnabledWithMailbox:(id)mailbox {
    if (MSGPEnabled(MSGPKeyAllowScreenCapture)) return NO;
    return %orig;
}

%end

%end // MSGPQuicksnapCapture

void MSGPInitScreenshotHooks(void) {
    // Gated per group on the selector as well as the class: hooking one a class
    // has lost installs an override nothing calls.
    Class list = objc_getClass("MSGMessageListViewController");
    Class ephemeral = objc_getClass("MSGEphemeralMediaViewController");
    Class viewer = objc_getClass("LSMediaViewerViewController");

    if (list && [list instancesRespondToSelector:@selector(_handleUserDidTakeScreenshot:)]) {
        MSGP_ONCE(gScreenshotChat) { %init(MSGPScreenshotChat); }
    }
    // NSNotificationCenter is an Apple class, always present: no host gate.
    MSGP_ONCE(gScreenshotNotification) { %init(MSGPScreenshotNotification); }
    if (ephemeral && [ephemeral instancesRespondToSelector:@selector(_didCaptureContent)]) {
        MSGP_ONCE(gScreenshotEphemeral) { %init(MSGPScreenshotEphemeral); }
    }
    if (viewer && [viewer instancesRespondToSelector:@selector(_didCaptureContent)]) {
        MSGP_ONCE(gScreenshotViewer) { %init(MSGPScreenshotViewer); }
    }
    if (objc_getClass("MSGBlockScreenshotViewProvider")) {
        MSGP_ONCE(gCaptureExclusion) { %init(MSGPCaptureExclusion); }
    }
    Class quicksnap = objc_getClass("_TtC18MSGQuicksnapGating18MSGQuicksnapGating");
    if (quicksnap && [quicksnap respondsToSelector:@selector(isScreenCaptureProtectionEnabledWithMailbox:)]) {
        MSGP_ONCE(gQuicksnapCapture) { %init(MSGPQuicksnapCapture); }
    }
}
