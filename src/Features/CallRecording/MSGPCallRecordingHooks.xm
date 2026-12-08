// Call Recording: the call screen's appear and disappear bracket a call, so the
// recorder's active state and the floating overlay hang off them. The audio tap
// itself is rebound once the call framework is present, before any call starts.

#import "MSGPCallOverlay.h"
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
        if (MSGPEnabled(MSGPKeyCallRecEnabled)) {
            [MSGPCallRecorder.shared callDidBecomeActiveWithPeerName:nil];
            [MSGPCallOverlay show];
        }
    });
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    MSGP_GUARD(@"callrec", {
        [MSGPCallOverlay hide];
        [MSGPCallRecorder.shared callDidEnd];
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
