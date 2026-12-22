// Definitions of the shared constants declared in MSGPlus.h: the notification
// names and every preference key.

#import "MSGPlus.h"

NSNotificationName const MSGPSettingsDidChangeNotification =
    @"MSGPlusSettingsDidChangeNotification";

NSNotificationName const MSGPTabBarVisibilityDidChangeNotification =
    @"MSGPlusTabBarVisibilityDidChangeNotification";
NSString *const MSGPTabBarFractionKey = @"fraction";

NSString *const MSGPKeyHideMetaAI = @"hideMetaAI";
NSString *const MSGPKeyHideAlsoFromMeta = @"hideAlsoFromMeta";
NSString *const MSGPKeyHidePeopleYouMayKnow = @"hidePeopleYouMayKnow";

NSString *const MSGPKeyMetaPlus = @"metaSubscriberFeatures";

NSString *const MSGPKeyWatchStoriesAnonymously = @"watchStoriesAnonymously";
NSString *const MSGPKeyHideReplyBar = @"hideReplyBar";
NSString *const MSGPKeyNoAutoAdvance = @"noAutoAdvance";
NSString *const MSGPKeyLoopStories = @"loopStories";

NSString *const MSGPKeyTabBarStyle = @"tabBarStyle";
NSString *const MSGPKeyHidePeopleTab = @"hidePeopleTab";
NSString *const MSGPKeyHideNotificationsTab = @"hideNotificationsTab";

NSString *const MSGPKeySelectedAppIcon = @"selectedAppIcon";

NSString *const MSGPKeyCustomFontEnabled = @"customFontEnabled";
NSString *const MSGPKeyCustomFontName = @"customFontName";
NSString *const MSGPKeyCustomFontScale = @"customFontScale";

NSString *const MSGPKeyLinksInSafari = @"linksInSafari";
NSString *const MSGPKeyAutoClearCache = @"autoClearCache";
NSString *const MSGPKeyCacheSchedule = @"cacheSchedule";
NSString *const MSGPKeyLastCacheSweep = @"lastCacheSweep";

NSString *const MSGPKeyUploadHDPhotos = @"uploadHDPhotos";
NSString *const MSGPKeyUnlimitedViewOnce = @"unlimitedViewOnce";
NSString *const MSGPKeySaveOnLongPress = @"saveOnLongPress";

NSString *const MSGPKeyDownloadHDMedia = @"downloadHDMedia";
NSString *const MSGPKeyCallConfirmation = @"callConfirmation";
NSString *const MSGPKeyInAppCalls = @"inAppCalls";
NSString *const MSGPKeyCallRecEnabled = @"callRecEnabled";
NSString *const MSGPKeyCallRecAuto = @"callRecAuto";
NSString *const MSGPKeyCallRecFloatingButton = @"callRecFloatingButton";
NSString *const MSGPKeyHistoryEnabled = @"historyEnabled";
NSString *const MSGPKeyHistoryKeepEdits = @"historyKeepEdits";
NSString *const MSGPKeyKeepUnsent = @"keepUnsent";

NSString *const MSGPKeyReadChatsAnonymously = @"readChatsAnonymously";
NSString *const MSGPKeyNoScreenshotDetection = @"noScreenshotDetection";
NSString *const MSGPKeyAllowScreenCapture = @"allowScreenCapture";
NSString *const MSGPKeyHideInstants = @"hideInstants";

NSString *const MSGPKeyNotifyUpdates = @"notifyUpdates";
NSString *const MSGPKeyLastNotifiedVersion = @"lastNotifiedVersion";

NSString *const MSGPKeyLogsKeep = @"logsKeep";

NSString *const MSGPKeyLanguage = @"uiLanguage";
NSString *const MSGPKeyIntroduced = @"introduced";
