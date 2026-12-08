// Call Recording: the screen appearing marks a call active; the end is detected
// from the call's audio unit stopping, because the screen outlives the call (it
// shows the post-call survey). The record button is injected into the control row.

#import "MSGPCallRecordControl.h"
#import "MSGPCallRecorder.h"
#import "MSGPHeaders.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <objc/runtime.h>

%group MSGPCallRecording

%hook LSRTCCallViewController

// viewWillAppear, not viewDidAppear: the control row lays out between them, and
// a call taken from the background lays out just once, so the gate must open now.
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    MSGP_GUARD(@"callrec", {
        if (!MSGPEnabled(MSGPKeyCallRecEnabled)) return;
        // The call's status view model carries the other side's name as its title.
        __weak id weakVC = self;
        MSGPCallRecorder.shared.nameProvider = ^NSString * {
            @try {
                id title = [[weakVC valueForKey:@"callStatusViewModel"] valueForKey:@"title"];
                return [title isKindOfClass:NSString.class] ? title : nil;
            } @catch (__unused NSException *e) { return nil; }
        };
        [MSGPCallRecorder.shared callDidBecomeActive];
    });
}

%end

%hook LSRTCDrawerControlsSectionView

- (void)layoutSubviews {
    %orig;
    MSGP_GUARD(@"callrec", {
        [MSGPCallRecordControl installAboveRow:self];
    });
}

%end

%end // MSGPCallRecording

void MSGPInitCallRecordingHooks(void) {
    Class vc = objc_getClass("LSRTCCallViewController");
    if (vc && [vc instancesRespondToSelector:@selector(viewDidAppear:)]) {
        MSGP_ONCE(gCallRecording) {
            %init(MSGPCallRecording);
            // Rebind the audio entry points before any call starts its unit.
            [MSGPCallRecorder.shared installAudioHooksIfNeeded];
            MSGPDiag(@"callrec", @"call screen hooks installed");
        }
    }
}
