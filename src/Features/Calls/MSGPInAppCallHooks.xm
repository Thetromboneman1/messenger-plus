// In-App Calls: CallKit keeps ringing every incoming call, and the answered
// call is steered onto the app's own in-call screen, where the recording hooks
// live. Only the in-app-UI decision changes; the push and CallKit reporting
// path is observed, never touched, because iOS throttles VoIP delivery for an
// app whose push does not reach CallKit in time.

#import "MSGPHeaders.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <objc/runtime.h>

%group MSGPInAppCalls

// Granting in-app UI brings the call onto LSRTCCallViewController, where capture
// attaches. Gated on the app being frontmost: while locked or backgrounded the
// stock answer stands, so CallKit alone rings and no call is lost. The nudge
// takes effect on unlock, when a lock-screen answer moves in-app.
%hook LSRCXCallKitController

- (BOOL)shouldShowInAppCallUIForCall:(id)call {
    if (!MSGPEnabled(MSGPKeyInAppCalls)) return %orig;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        return %orig;
    }
    MSGPDiag(@"calls", @"granting in-app call UI");
    return YES;
}

%end

%end // MSGPInAppCalls

// Observe only: runs %orig first, then records that a push arrived, so an
// on-device trace confirms the pipeline without changing it.
%group MSGPInAppCallsPushTrace

%hook LSPushKitRegistrySessionless

- (void)pushRegistry:(id)registry
    didReceiveIncomingPushWithPayload:(id)payload
                              forType:(id)type
                withCompletionHandler:(void (^)(void))completion {
    %orig;
    MSGP_GUARD(@"calls", {
        if (MSGPEnabled(MSGPKeyInAppCalls)) {
            MSGPDiag(@"calls", @"voip push handled, type=%@", type);
        }
    });
}

%end

%end // MSGPInAppCallsPushTrace

void MSGPInitInAppCallHooks(void) {
    Class controller = objc_getClass("LSRCXCallKitController");
    if (controller && [controller instancesRespondToSelector:@selector(shouldShowInAppCallUIForCall:)]) {
        MSGP_ONCE(gInAppCalls) {
            %init(MSGPInAppCalls);
            MSGPDiag(@"calls", @"in-app call steering installed");
        }
    }

    Class registry = objc_getClass("LSPushKitRegistrySessionless");
    if (registry && [registry instancesRespondToSelector:@selector(pushRegistry:didReceiveIncomingPushWithPayload:forType:withCompletionHandler:)]) {
        MSGP_ONCE(gInAppCallsPush) {
            %init(MSGPInAppCallsPushTrace);
        }
    }
}
