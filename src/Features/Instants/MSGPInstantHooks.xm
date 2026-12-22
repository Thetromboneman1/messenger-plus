// Hide Instants: MSGQuicksnapEntrypointGating is the master gate the app asks
// before building any Instants ("Quicksnap") entry (inbox tray pile, camera,
// more menu, settings). Forcing isEntrypointEnabled... NO is the same answer the
// app already gives for accounts without the feature, so every surface stays
// away, read live per open so no relaunch. The Instants screenshot/recording
// block is handled by the universal screenshot feature, not here.

#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <objc/runtime.h>

%group MSGPInstants

%hook _TtC18MSGQuicksnapGating28MSGQuicksnapEntrypointGating

+ (BOOL)isEntrypointEnabledWithEntryPoint:(NSInteger)entryPoint mailbox:(id)mailbox loggingEnabled:(BOOL)loggingEnabled {
    if (MSGPEnabled(MSGPKeyHideInstants)) return NO;
    return %orig;
}

%end

%end // MSGPInstants

void MSGPInitInstantHooks(void) {
    if (objc_getClass("_TtC18MSGQuicksnapGating28MSGQuicksnapEntrypointGating")) {
        MSGP_ONCE(gInstants) {
            %init(MSGPInstants);
            MSGPDiag(@"instants", @"entry-point gate installed");
        }
    }
}
