// Call Recording: the call screen's appear and disappear bracket a call, so the
// recorder's active state hangs off them. The record button is injected into the
// in-call control row as it lays out, so it sits in the call's own view tree.
// The audio tap is rebound once the call framework is present, before any call.

#import "MSGPCallRecordControl.h"
#import "MSGPCallRecorder.h"
#import "MSGPHeaders.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <objc/runtime.h>

%group MSGPCallRecording

%hook LSRTCCallViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    MSGP_GUARD(@"callrec", {
        if (MSGPEnabled(MSGPKeyCallRecEnabled)) [MSGPCallRecorder.shared callDidBecomeActive];
    });
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    MSGP_GUARD(@"callrec", {
        [MSGPCallRecorder.shared callDidEnd];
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
            // Rebind the audio entry points now, while the call framework is
            // loaded but before a call starts the unit we need to tap.
            [MSGPCallRecorder.shared installAudioHooksIfNeeded];
            MSGPDiag(@"callrec", @"call screen hooks installed");
        }
    }
}
