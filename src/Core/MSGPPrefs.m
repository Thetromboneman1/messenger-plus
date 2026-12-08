// Preference store implementation. Registers default values at launch and posts
// a change notification on commit.

#import "MSGPPrefs.h"

static NSString *const kSuiteName = @"com.shajon.msgplus";

@implementation MSGPPrefs {
    NSUserDefaults *_defaults;
}

+ (MSGPPrefs *)shared {
    static MSGPPrefs *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[self alloc] init]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        _defaults = [[NSUserDefaults alloc] initWithSuiteName:kSuiteName];
        [_defaults registerDefaults:[self.class defaultValues]];
    }
    return self;
}

+ (NSDictionary<NSString *, id> *)defaultValues {
    // A fresh install arrives with the features already on, apart from those
    // whose effect reaches the account rather than this device.
    return @{
        MSGPKeyHideMetaAI : @YES,
        MSGPKeyHideAlsoFromMeta : @YES,
        // This turns on paid subscriber UI the servers have not granted, and
        // acting on such a perk can get the account flagged, so it stays a
        // deliberate opt-in behind its confirmation.
        MSGPKeyMetaPlus : @NO,
        MSGPKeyWatchStoriesAnonymously : @YES,
        MSGPKeyHideReplyBar : @YES,
        MSGPKeyNoAutoAdvance : @YES,
        MSGPKeyLoopStories : @YES,
        MSGPKeyLinksInSafari : @YES,
        MSGPKeyUploadHDPhotos : @YES,
        MSGPKeyUnlimitedViewOnce : @YES,
        MSGPKeySaveOnLongPress : @YES,
        MSGPKeyDownloadHDMedia : @YES,
        // A tap on a call button places a real call, so the guard that stops it
        // is the user's to switch on.
        MSGPKeyCallConfirmation : @NO,
        // Recording another person's call captures their voice without telling
        // them, so the master switch is the user's to turn on. The in-call
        // indicator is always shown while recording, never behind a flag.
        MSGPKeyCallRecEnabled : @NO,
        MSGPKeyCallRecAuto : @NO,
        MSGPKeyCallRecFloatingButton : @YES,
        // Withholding a read receipt changes what other people are told, so it
        // is the user's call to make rather than a default.
        MSGPKeyReadChatsAnonymously : @NO,
        MSGPKeyNoScreenshotDetection : @YES,
        MSGPKeyAllowScreenCapture : @YES,
        // The automatic sweep is the schedule, not every launch: a launch sweep
        // makes the app re-download its caches on every cold start.
        MSGPKeyAutoClearCache : @NO,
        MSGPKeyCacheSchedule : @"24",
        MSGPKeyTabBarStyle : @"glass",
        MSGPKeyHidePeopleTab : @NO,
        MSGPKeyHideNotificationsTab : @NO,
        MSGPKeyNotifyUpdates : @YES,
        MSGPKeyLogsKeep : @YES,
    };
}

- (BOOL)boolForKey:(NSString *)key {
    return [_defaults boolForKey:key];
}

- (void)setBool:(BOOL)value forKey:(NSString *)key {
    [_defaults setBool:value forKey:key];
}

- (double)doubleForKey:(NSString *)key {
    return [_defaults doubleForKey:key];
}

- (void)setDouble:(double)value forKey:(NSString *)key {
    [_defaults setDouble:value forKey:key];
}

- (NSString *)stringForKey:(NSString *)key {
    id value = [_defaults objectForKey:key];
    return [value isKindOfClass:NSString.class] ? value : nil;
}

- (void)setString:(NSString *)value forKey:(NSString *)key {
    if (value) {
        [_defaults setObject:value forKey:key];
    } else {
        [_defaults removeObjectForKey:key];
    }
}

- (NSData *)dataForKey:(NSString *)key {
    id value = [_defaults objectForKey:key];
    return [value isKindOfClass:NSData.class] ? value : nil;
}

- (void)setData:(NSData *)value forKey:(NSString *)key {
    if (value) {
        [_defaults setObject:value forKey:key];
    } else {
        [_defaults removeObjectForKey:key];
    }
}

- (void)commit {
    [_defaults synchronize];
    [NSNotificationCenter.defaultCenter
        postNotificationName:MSGPSettingsDidChangeNotification
                      object:nil];
}

- (void)resetToDefaults {
    // The welcome screen is not a setting: a reset must not bring it back for
    // someone who has already dismissed it for good.
    BOOL introduced = [_defaults boolForKey:MSGPKeyIntroduced];
    [_defaults removePersistentDomainForName:kSuiteName];
    [_defaults registerDefaults:[self.class defaultValues]];
    [_defaults setBool:introduced forKey:MSGPKeyIntroduced];
    [self commit];
}

@end
