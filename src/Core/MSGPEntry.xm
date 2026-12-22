// Single constructor. A group installs only once its target class exists, so a
// missing target degrades one feature rather than the tweak.

#import "MSGPlus.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"

#import <mach-o/dyld.h>

extern void MSGPInitChromeHooks(void);
extern void MSGPInitUniversalHooks(void);
extern void MSGPInitAppIconHooks(void);
extern void MSGPInitPlusHooks(void);
extern void MSGPInitStoryHooks(void);
extern void MSGPInitTabBarHooks(void);
extern void MSGPInitInboxHooks(void);
extern void MSGPInitMediaHooks(void);
extern void MSGPInitCallHooks(void);
extern void MSGPInitInAppCallHooks(void);
extern void MSGPInitCallRecordingHooks(void);
extern void MSGPInitReadReceiptHooks(void);
extern void MSGPInitScreenshotHooks(void);
extern void MSGPInitInstantHooks(void);
extern void MSGPInitLinkHooks(void);
extern void MSGPInitNotificationHooks(void);
extern void MSGPInitMessagesHooks(void);
extern void MSGPInitFontHooks(void);

/// Safe to call repeatedly: every group latches itself with MSGP_ONCE.
static void MSGPInstallHooks(void) {
    MSGPInitChromeHooks();
    MSGPInitUniversalHooks();
    MSGPInitAppIconHooks();
    MSGPInitPlusHooks();
    MSGPInitStoryHooks();
    MSGPInitTabBarHooks();
    MSGPInitInboxHooks();
    MSGPInitMediaHooks();
    MSGPInitCallHooks();
    MSGPInitInAppCallHooks();
    MSGPInitCallRecordingHooks();
    MSGPInitReadReceiptHooks();
    MSGPInitScreenshotHooks();
    MSGPInitInstantHooks();
    MSGPInitLinkHooks();
    MSGPInitNotificationHooks();
    MSGPInitMessagesHooks();
    MSGPInitFontHooks();
}

// What the tweak itself costs at launch, so a slow start can be attributed
// instead of argued about. The installers re-run for every image dyld loads,
// on the main thread during startup, which is where the cost would be.
static double gMSGPInstallSeconds = 0.0;
static unsigned long gMSGPInstallPasses = 0;
static double gMSGPLoadedAt = 0.0;

static void MSGPInstallHooksTimed(void) {
    double started = NSProcessInfo.processInfo.systemUptime;
    MSGPInstallHooks();
    gMSGPInstallSeconds += NSProcessInfo.processInfo.systemUptime - started;
    gMSGPInstallPasses++;
}

/// Reported once, from the moment the chat list first lays out.
void MSGPLogLaunchCost(void) {
    MSGPDiag(@"launch", @"hooks %.0f ms over %lu passes, chat list up %.2f s after load",
             gMSGPInstallSeconds * 1000.0, gMSGPInstallPasses,
             NSProcessInfo.processInfo.systemUptime - gMSGPLoadedAt);
}

/// Called for every image already loaded, then for each new one: a one-shot
/// %ctor would see only a fraction of the app's classes.
static void MSGPImageDidLoad(const struct mach_header *header, intptr_t slide) {
    MSGPInstallHooksTimed();
}

%ctor {
    @autoreleasepool {
        // No bundle id is hardcoded, so a re-signed IPA still activates.
        (void)MSGPPrefs.shared;

        // Before any hook, so nothing a hook logs is wiped a moment later.
        MSGPLogClearIfDue();
        MSGPDiag(@"boot", @"v%@ on %@ into %@", MSGP_VERSION,
                 MSGPDeviceDisplayName(), NSBundle.mainBundle.bundleIdentifier);

        // What is available now, then again as each framework arrives.
        gMSGPLoadedAt = NSProcessInfo.processInfo.systemUptime;
        MSGPInstallHooksTimed();
        _dyld_register_func_for_add_image(&MSGPImageDidLoad);

        MSGPLog(@"loaded into %@", NSBundle.mainBundle.bundleIdentifier);
    }
}
