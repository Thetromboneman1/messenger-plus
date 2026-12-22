// Preference and notification keys, the MSGPLog macro and the MSGP_ONCE
// deferred-install latch.

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <stdatomic.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Logging

#ifdef DEBUG
#define MSGPLog(fmt, ...) NSLog(@"[Messenger Plus] " fmt, ##__VA_ARGS__)
#else
#define MSGPLog(fmt, ...) do {} while (0)
#endif

#pragma mark - Deferred hook installation

/// Installs a hook group once. Installers re-run per dyld image, on several
/// threads: a plain static BOOL let two of them %init one group and corrupt %orig.
#define MSGP_ONCE(name)                                                        \
    static _Atomic(BOOL) name = NO;                                            \
    for (BOOL name##_expected = NO;                                            \
         atomic_compare_exchange_strong(&name, &name##_expected, YES);)

#pragma mark - Notifications

/// Posted on any preference change, so live views re-read without a relaunch.
extern NSNotificationName const MSGPSettingsDidChangeNotification;

/// Carries @c MSGPTabBarFractionKey, 0 = fully visible. Nothing posts it yet.
extern NSNotificationName const MSGPTabBarVisibilityDidChangeNotification;
extern NSString *const MSGPTabBarFractionKey;

#pragma mark - Preference keys

// The string values deliberately differ from the constant names.

#pragma mark Chrome
extern NSString *const MSGPKeyHideMetaAI;          // Remove the Meta AI tab
extern NSString *const MSGPKeyHideAlsoFromMeta;   // Drop the cross-promotion section from the menu
extern NSString *const MSGPKeyHidePeopleYouMayKnow; // Drop the People You May Know strip from the chat list

#pragma mark Subscriber features
extern NSString *const MSGPKeyMetaPlus;            // Preview Meta's paid subscriber features

#pragma mark Stories
extern NSString *const MSGPKeyWatchStoriesAnonymously; // View stories without sending a seen receipt
extern NSString *const MSGPKeyHideReplyBar;        // Remove the reply bar from the story viewer
extern NSString *const MSGPKeyNoAutoAdvance;       // Hold on a story instead of moving to the next
extern NSString *const MSGPKeyLoopStories;         // Replay a story video when it ends

#pragma mark Tab bar
// "glass" (real UIGlassEffect, iOS 26+), "black" with a grey border, or "grey"
// for Messenger's own. Glass falls back to black where the OS has none.
extern NSString *const MSGPKeyTabBarStyle;
extern NSString *const MSGPKeyHidePeopleTab;        // Drop the People tab from the bar
extern NSString *const MSGPKeyHideNotificationsTab; // Drop the Notifications tab from the bar

#pragma mark App icons
// Absent means "no choice made", which keeps the stickiness hook out of the way.
extern NSString *const MSGPKeySelectedAppIcon;     // Applied alternate icon name

#pragma mark Custom font
extern NSString *const MSGPKeyCustomFontEnabled;   // Master: restyle Messenger's text
extern NSString *const MSGPKeyCustomFontName;      // Active PostScript name, absent = system face
extern NSString *const MSGPKeyCustomFontScale;     // Text scale, percent (100 = unchanged)

#pragma mark General
extern NSString *const MSGPKeyLinksInSafari;       // Hand an off-Meta link to the default browser
extern NSString *const MSGPKeyAutoClearCache;      // Sweep the caches on every launch
extern NSString *const MSGPKeyCacheSchedule;      // Sweep on a schedule instead: "off", "12" or "24" hours
extern NSString *const MSGPKeyLastCacheSweep;     // When the last sweep ran, as a Unix time

#pragma mark Media
extern NSString *const MSGPKeyUploadHDPhotos;      // Send photos at HD quality
extern NSString *const MSGPKeyUnlimitedViewOnce;  // Never report a view-once message as opened
extern NSString *const MSGPKeySaveOnLongPress;    // Long-press the open media to save it to Photos
extern NSString *const MSGPKeyDownloadHDMedia;    // Save the original file, not the drawn image

#pragma mark Calls
extern NSString *const MSGPKeyCallConfirmation;     // Ask before an audio or video call
extern NSString *const MSGPKeyInAppCalls;           // Run answered calls in-app so recording works, CallKit still rings

#pragma mark Call recording
extern NSString *const MSGPKeyCallRecEnabled;        // Master switch for recording calls
extern NSString *const MSGPKeyCallRecAuto;           // Start recording the moment a call begins
extern NSString *const MSGPKeyCallRecFloatingButton; // Show the floating record button during a call

#pragma mark Message history
extern NSString *const MSGPKeyHistoryEnabled;       // Master: watch messages for edits
extern NSString *const MSGPKeyHistoryKeepEdits;     // Show a message's edit history on a tap
extern NSString *const MSGPKeyKeepUnsent;           // Keep messages the sender unsent, with the original text

#pragma mark Privacy
extern NSString *const MSGPKeyReadChatsAnonymously;  // Open a chat without sending a read receipt
extern NSString *const MSGPKeyNoScreenshotDetection; // Never report a screenshot
extern NSString *const MSGPKeyAllowScreenCapture;   // Show view-once media in screenshots and recordings
extern NSString *const MSGPKeyHideInstants;         // Hide the Instants (Quicksnap) entry points

#pragma mark Updates
extern NSString *const MSGPKeyNotifyUpdates;        // Check GitHub for a new version on launch
extern NSString *const MSGPKeyLastNotifiedVersion;  // Latest release the user was shown

#pragma mark Logs
extern NSString *const MSGPKeyLogsKeep;             // Keep the record across launches

#pragma mark Internal
extern NSString *const MSGPKeyLanguage;  // In-tweak UI language ("" = English/Base, "fr", …)
// Written by the welcome screen's own switch, never by showing it.
extern NSString *const MSGPKeyIntroduced;          // The welcome screen is done with

#pragma mark - View tags
// An injected view is found again by tag, so layout cannot stack duplicates.

typedef NS_ENUM(NSInteger, MSGPViewTag) {
    MSGPTabBarItemTag = 0x6567902, // "msgp" in leetspeak-adjacent hex, just needs to be unique
    MSGPStoryButtonTag = 0x6567903,
    MSGPTabBarGlassTag = 0x6567904,
    MSGPMenuPlusRowTag = 0x6567905,
};

NS_ASSUME_NONNULL_END
