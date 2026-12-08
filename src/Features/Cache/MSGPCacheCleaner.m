#import "MSGPCacheCleaner.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"

#import <WebKit/WebKit.h>

// Paths and rationale: .agents/features/cache.md. A store counts as a cache by
// position, never name: a durable "cask" sits one level above a cache named
// "cask". Sweep Caches, stale tmp and known paths; never Documents or a group.

#pragma mark - What must survive

/// Never removed, matched per path component as the sweep descends:
/// -removeItemAtPath: takes a whole tree, so a top-only check protects
/// Library/Caches/Cookies and still loses .../something/Cookies.
static BOOL MSGPIsProtectedComponent(NSString *name) {
    static NSSet<NSString *> *protected;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        protected = [NSSet setWithArray:@[
            // Losing HTTPStorages signs the user out. The last three may be
            // absent; over-protecting is free.
            @"Cookies",
            @"Cookies.binarycookies",
            @"HTTPStorages",
            @"Keychains",
            @"WebKit",
            @"WebsiteData",

            @"Preferences",
            @"metaUserDefaults",
            @"com.facebook.Messenger.preferences",

            // Named a cache, holds outgoing attachments: sweeping it
            // mid-send loses the upload.
            @"com.facebook.Messenger.MDCoreOutgoingMessageMediaCache",

            // Unsent messages, and pending mutations.
            @"pending_message_file_store",
            @"mcm_mdcore",

            @"MessengerPlus",
            @".com.apple.mobile_container_manager.metadata.plist",
        ]];
    });

    if (!name.length) return YES;
    if ([protected containsObject:name]) return YES;

    // Prefixes, because the real names carry an account id. "lightspeed-" is
    // the important one: the message databases, the E2EE store and the
    // on-device models are all lightspeed-<something>, so an equality test on
    // "msys" or "lightspeed" would protect none of them. The two lightspeed- CDN
    // caches are reached by exact path, which tests their children instead.
    if ([name hasPrefix:@"lightspeed-"] ||
        [name hasPrefix:@"msys_temp_database_file"] ||
        [name hasPrefix:@"group.com.facebook."] ||
        [name hasPrefix:@"group.com.metaplatforms."]) {
        return YES;
    }

    // A prefix: the log has a window marker beside it, and deleting what an
    // open descriptor is writing to loses the log.
    if ([name hasPrefix:@"messenger-plus-trace.log"]) return YES;

    return [name hasSuffix:@".plist"];
}

/// YES when any component of a relative path is protected, only ever what an
/// enumerator yields inside the directory being considered. Never an absolute
/// path: the sideload layer resolves this container under a
/// "group.com.facebook.*" component, which would protect everything silently.
static BOOL MSGPIsProtectedPath(NSString *relativePath) {
    if (!relativePath.length) return YES;
    for (NSString *component in relativePath.pathComponents) {
        if (MSGPIsProtectedComponent(component)) return YES;
    }
    return NO;
}

/// Scratch this tweak owns, kept out of the temporary-directory sweep.
static BOOL MSGPIsOurScratch(NSString *name) {
    return [name hasPrefix:@"MSGP"] || [name hasPrefix:@"Messenger-Plus-"];
}

#pragma mark - Staging and the schedule

/// A fresh directory to rename doomed items into, or nil. Renaming is what makes
/// a launch sweep safe: unlinking pulls files from under stores the app has
/// opened. Named "MSGP…" so the tmp pass skips it.
static NSString *_Nullable MSGPStagingDirectory(NSFileManager *fm) {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"MSGPCacheSweep-%@", NSUUID.UUID.UUIDString]];
    if (![fm createDirectoryAtPath:path
       withIntermediateDirectories:YES
                        attributes:nil
                             error:NULL]) {
        return nil;
    }
    return path;
}

static NSTimeInterval MSGPSchedulePeriod(void) {
    NSString *choice = [MSGPPrefs.shared stringForKey:MSGPKeyCacheSchedule];
    if ([choice isEqualToString:@"12"]) return 12 * 3600;
    if ([choice isEqualToString:@"24"]) return 24 * 3600;
    return 0;
}

static void MSGPRecordSweep(void) {
    [MSGPPrefs.shared setDouble:NSDate.date.timeIntervalSince1970
                         forKey:MSGPKeyLastCacheSweep];
}

/// Whether a scheduled sweep is owed. Clock times in UTC, not an elapsed-time
/// countdown, so one is owed once per period in any zone. Arithmetic, not
/// NSCalendar: Unix time has no leap seconds, so flooring lands on the boundary.
static BOOL MSGPScheduledSweepIsDue(void) {
    NSTimeInterval period = MSGPSchedulePeriod();
    if (period <= 0) return NO;

    NSTimeInterval last = [MSGPPrefs.shared doubleForKey:MSGPKeyLastCacheSweep];
    // Never swept, the first launch after switching the schedule on included.
    if (last <= 0) return YES;

    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    // The clock moved backwards: sweep now rather than park one in the future.
    if (now < last) return YES;

    return last < floor(now / period) * period;
}

#pragma mark - Measuring and deleting

static unsigned long long MSGPSizeOfPath(NSString *path, NSFileManager *fm) {
    if (!path.length) return 0;

    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:path isDirectory:&isDirectory]) return 0;
    if (!isDirectory) return [fm attributesOfItemAtPath:path error:NULL].fileSize;

    unsigned long long total = 0;
    NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:path];
    // The loop variable is unused: -fileAttributes describes the item just made.
    for (NSString *__unused relative in enumerator) {
        NSDictionary *attributes = enumerator.fileAttributes;
        if (![attributes[NSFileType] isEqual:NSFileTypeDirectory]) {
            total += attributes.fileSize;
        }
    }
    return total;
}

/// Reclaims a file, or the unprotected parts of a directory, reporting bytes
/// freed. A directory is taken outright only once it is known to hold nothing
/// protected; otherwise its children are handled one by one and it stays.
/// Renamed into @c staging when given, unlinked otherwise. Only the unlinking
/// path measures: a size is a second walk, and staging runs during launch.
static unsigned long long MSGPReclaimItem(NSString *path,
                                          NSFileManager *fm,
                                          NSString *_Nullable staging) {
    if (staging.length) {
        NSString *destination =
            [staging stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [fm moveItemAtPath:path toPath:destination error:NULL];
        return 0;
    }
    unsigned long long size = MSGPSizeOfPath(path, fm);
    return [fm removeItemAtPath:path error:NULL] ? size : 0;
}

static unsigned long long MSGPReclaimPath(NSString *path,
                                          NSFileManager *fm,
                                          NSString *_Nullable staging) {
    // This item's own name only (see MSGPIsProtectedPath). Callers descend
    // child by child, so every component above it has been through here.
    if (!path.length || MSGPIsProtectedComponent(path.lastPathComponent)) return 0;

    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:path isDirectory:&isDirectory]) return 0;

    if (!isDirectory) return MSGPReclaimItem(path, fm, staging);

    BOOL holdsProtected = NO;
    for (NSString *relative in [fm enumeratorAtPath:path]) {
        if (MSGPIsProtectedPath(relative)) {
            holdsProtected = YES;
            break;
        }
    }

    // Nothing in the tree has to survive, so one operation does it.
    if (!holdsProtected) return MSGPReclaimItem(path, fm, staging);

    unsigned long long freed = 0;
    for (NSString *child in [fm contentsOfDirectoryAtPath:path error:NULL]) {
        freed += MSGPReclaimPath([path stringByAppendingPathComponent:child], fm, staging);
    }
    return freed;
}

static unsigned long long MSGPReclaimContentsOfDirectory(NSString *directory,
                                                         NSFileManager *fm,
                                                         NSString *_Nullable staging) {
    if (!directory.length) return 0;

    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:directory isDirectory:&isDirectory] || !isDirectory) return 0;

    unsigned long long freed = 0;
    for (NSString *child in [fm contentsOfDirectoryAtPath:directory error:NULL]) {
        freed += MSGPReclaimPath([directory stringByAppendingPathComponent:child], fm, staging);
    }
    return freed;
}

/// Abandoned scratch only: ours and Messenger's transcode scratch live here.
static unsigned long long MSGPClearStaleTemporaryFiles(NSFileManager *fm,
                                                       NSString *_Nullable staging) {
    NSString *directory = NSTemporaryDirectory();
    if (!directory.length) return 0;

    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-3600];
    unsigned long long freed = 0;
    for (NSString *child in [fm contentsOfDirectoryAtPath:directory error:NULL]) {
        if (MSGPIsOurScratch(child)) continue;

        NSString *path = [directory stringByAppendingPathComponent:child];
        NSDate *modified = [fm attributesOfItemAtPath:path error:NULL].fileModificationDate;
        if (modified && [modified compare:cutoff] == NSOrderedDescending) continue;

        freed += MSGPReclaimPath(path, fm, staging);
    }
    return freed;
}

#pragma mark - The sweep

/// The group container's caches, one by one, never walked, since a walk would
/// meet lightspeed-userDatabases sitting beside these. Clearing by contents
/// tests the hash-named files, not the protected directory name. Both spellings:
/// the sideload layer resolves the group path twice.
static unsigned long long MSGPClearGroupContainerCaches(NSFileManager *fm,
                                                        NSString *_Nullable staging) {
    NSURL *group = [fm containerURLForSecurityApplicationGroupIdentifier:
                           @"group.com.facebook.Messenger"];
    if (!group.path.length) return 0;

    NSArray<NSString *> *roots = @[
        group.path,
        [group.path stringByAppendingPathComponent:@"group.com.facebook.Messenger"],
    ];
    // Images and thumbnails, video range chunks, crash reports.
    NSArray<NSString *> *relative = @[
        @"Library/Caches/lightspeed-imageCache",
        @"Library/Caches/lightspeed-FNFRangeCache",
        @"TerminationReporter",
    ];

    unsigned long long freed = 0;
    for (NSString *root in roots) {
        for (NSString *leaf in relative) {
            freed += MSGPReclaimContentsOfDirectory(
                [root stringByAppendingPathComponent:leaf], fm, staging);
        }
    }
    return freed;
}

/// What a sweep covers, so the launch pass and the Settings button cannot
/// drift. Bytes freed is zero while staging.
static unsigned long long MSGPRunSweep(NSString *_Nullable staging) {
    NSFileManager *fm = NSFileManager.defaultManager;
    unsigned long long freed = 0;

    NSString *caches = NSSearchPathForDirectoriesInDomains(
        NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    NSString *appSupport = NSSearchPathForDirectoriesInDomains(
        NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;

    // Library itself is never swept, so the durable "cask" is out of reach.
    freed += MSGPReclaimContentsOfDirectory(caches, fm, staging);
    freed += MSGPClearStaleTemporaryFiles(fm, staging);

    // Queued telemetry, the biggest cache in this container and one level
    // deeper than it looks. By contents, so the config plists beside it live.
    if (appSupport.length) {
        freed += MSGPReclaimContentsOfDirectory(
            [appSupport stringByAppendingPathComponent:
                            @"com.facebook.Messenger/analytics"], fm, staging);
    }

    freed += MSGPClearGroupContainerCaches(fm, staging);

    [NSURLCache.sharedURLCache removeAllCachedResponses];
    return freed;
}

/// WebKit's own stores, answered for asynchronously. Cookies stay, and local
/// and session storage with them: a web login keeps its token in either.
static void MSGPClearWebsiteData(void (^_Nullable completion)(void)) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![WKWebsiteDataStore class]) {
            if (completion) completion();
            return;
        }
        NSMutableSet *types = [[WKWebsiteDataStore allWebsiteDataTypes] mutableCopy];
        [types removeObject:WKWebsiteDataTypeCookies];
        [types removeObject:WKWebsiteDataTypeLocalStorage];
        [types removeObject:WKWebsiteDataTypeSessionStorage];

        [WKWebsiteDataStore.defaultDataStore removeDataOfTypes:types
                                                modifiedSince:NSDate.distantPast
                                            completionHandler:^{
            if (completion) completion();
        }];
    });
}

@implementation MSGPCacheCleaner

+ (void)clearAllCachesWithCompletion:(void (^)(unsigned long long bytesFreed))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        unsigned long long freed = MSGPRunSweep(nil);
        // A hand-cleared cache restarts the schedule: the next automatic sweep
        // is due a full interval from here, not from whenever the last one ran.
        MSGPRecordSweep();
        MSGPDiag(@"cache", @"cleared %@ from disk", [self formattedByteSize:freed]);

        // WebKit last: it answers asynchronously, and the completion has to
        // wait for it or the total it reports is not the whole figure.
        MSGPClearWebsiteData(^{
            if (completion) completion(freed);
        });
    });
}

+ (void)clearCachesAtLaunchIfDue {
    if (!MSGPEnabled(MSGPKeyAutoClearCache) && !MSGPScheduledSweepIsDue()) return;

    // Off the main thread: the caller is the chat list's first layout, where the
    // protected-path walk alone held the app for seconds. Staging is unchanged.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *staging = MSGPStagingDirectory(fm);
        if (!staging) {
            // No staging means no safe sweep, and deleting in place is the risk.
            MSGPDiag(@"cache", @"no staging directory - skipping the launch sweep");
            return;
        }

        NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
        MSGPRunSweep(staging);
        MSGPRecordSweep();
        [fm removeItemAtPath:staging error:NULL];

        MSGPDiag(@"cache", @"launch sweep complete in %.0f ms",
                 (NSProcessInfo.processInfo.systemUptime - started) * 1000.0);

        MSGPClearWebsiteData(nil);
    });
}

+ (NSString *)formattedByteSize:(unsigned long long)bytes {
    return [NSByteCountFormatter stringFromByteCount:(long long)bytes
                                          countStyle:NSByteCountFormatterCountStyleFile];
}

@end
