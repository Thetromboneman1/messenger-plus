#import "MSGPTrace.h"

#import <fcntl.h>
#import <os/lock.h>
#import <stdlib.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <time.h>
#import <unistd.h>

#ifndef MSGP_VERSION
#define MSGP_VERSION @"0.0.0"
#endif

#pragma mark - Line format

//     [HH:mm | dd/MM/yy] [+] [tag] message
// localtime_r and snprintf rather than NSDateFormatter: this runs on layout and
// download paths where a formatter's locale work would show up.
static NSString *MSGPLogStamp(void) {
    time_t now = time(NULL);
    struct tm parts;
    localtime_r(&now, &parts);

    char stamp[32];
    snprintf(stamp, sizeof(stamp), "%02d:%02d | %02d/%02d/%02d",
             parts.tm_hour, parts.tm_min,
             parts.tm_mday, parts.tm_mon + 1, (parts.tm_year + 1900) % 100);
    return @(stamp);
}

static BOOL MSGPTraceIsExtension(void);

// The one place the line format lives. Extension lines carry an extra [NSE]
// marker, because the app and the extension append to one shared file.
static NSString *MSGPLogFormatLine(BOOL ok, NSString *_Nullable tag, NSString *message) {
    NSString *process = MSGPTraceIsExtension() ? @"[NSE] " : @"";
    if (tag.length) {
        return [NSString stringWithFormat:@"[%@] [%@] %@[%@] %@",
                                          MSGPLogStamp(), ok ? @"+" : @"-", process, tag, message];
    }
    return [NSString stringWithFormat:@"[%@] [%@] %@%@",
                                      MSGPLogStamp(), ok ? @"+" : @"-", process, message];
}

#pragma mark - The log handle

os_log_t MSGPTraceLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create("com.shajon.msgplus", "tweak");
    });
    return log;
}

#pragma mark - Settings read directly from the preferences suite

// Read straight from the defaults suite (never through MSGPPrefs/UIKit) so this
// file stays Foundation-only. kMSGPTraceSuite mirrors MSGPPrefs's own kSuiteName,
// and the key mirrors MSGPKeyLogsKeep, which the Logs page writes: a raw string
// because linking MSGPlus.m here would pull UIKit in. Unset reads as YES, so a
// fresh install keeps the record across launches.
static NSString *const kMSGPTraceSuite     = @"com.shajon.msgplus";
static NSString *const kMSGPTraceKeepKey   = @"logsKeep";

// Read once, and never while holding a lock. Building an NSUserDefaults for a
// suite runs the tweak's own -_initWithSuiteName:container: hook, whose resolver
// logs, which re-enters MSGPLogRecord (gMSGPLogLock) and MSGPLogMirrorToFile
// (gMSGPTraceFileLock), and os_unfair_lock is not recursive. So the value is
// primed once, from the one place that runs before any lock is taken, and locked
// callers read the cache.
static BOOL gMSGPLogsKeep = YES;
static BOOL gMSGPLogsKeepPrimed = NO;

static void MSGPLogsPrimeKeepPreference(void) {
    if (gMSGPLogsKeepPrimed) return;

    // Same reentrancy guard as MSGPTracePath: the read can log, and that log
    // would prime again.
    static _Thread_local BOOL priming = NO;
    if (priming) return;

    priming = YES;
    id value = [[[NSUserDefaults alloc] initWithSuiteName:kMSGPTraceSuite]
                   objectForKey:kMSGPTraceKeepKey];
    priming = NO;

    // Two threads racing here compute the same answer, so no lock is needed.
    gMSGPLogsKeep = value ? [value boolValue] : YES;
    gMSGPLogsKeepPrimed = YES;
}

static BOOL MSGPLogsKeepAcrossLaunches(void) {
    return gMSGPLogsKeep;
}

#pragma mark - The file mirror

// Every file call is wrapped: a failure stays silent and the record works on.
static int gMSGPTraceFD = -1;
static os_unfair_lock gMSGPTraceFileLock = OS_UNFAIR_LOCK_INIT;

// YES inside an app extension, whose lines share one file with the app's.
static BOOL MSGPTraceIsExtension(void) {
    static BOOL isExtension;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        isExtension = [NSBundle.mainBundle.bundlePath hasSuffix:@".appex"];
    });
    return isExtension;
}

// The log lives in the shared App-Group container whenever there is one, so the
// app and the notification extension append to one file.
// -containerURLForSecurityApplicationGroupIdentifier: is still the right way to
// ask on a re-signed build that does not hold the real group: SideloadFix.xm
// hooks it and redirects it into the signer's own container. Where the
// group is genuine the call answers with the app's own container. Either way
// the line lands in a writable, stable file.
// Cached only once the shared container answers, never on the fallback.
// dispatch_once here would be a bug: the first line a process writes runs early
// enough that LSBundleProxy may not have answered yet, so caching the Caches
// fallback at that moment would send every later line to a private directory
// and the extension's lines would never reach the app's log. A failed resolve
// returns the fallback for that line and is retried on the next one.
static NSString *gMSGPTraceResolvedPath;
static os_unfair_lock gMSGPTracePathLock = OS_UNFAIR_LOCK_INIT;

// The process's own Caches directory. Always available, never shared.
static NSString *MSGPTraceFallbackPath(void) {
    NSString *caches = NSSearchPathForDirectoriesInDomains(
        NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return caches.length ? [caches stringByAppendingPathComponent:@"messenger-plus-trace.log"]
                         : nil;
}

static NSString *MSGPTracePath(void) {
    os_unfair_lock_lock(&gMSGPTracePathLock);
    NSString *resolved = gMSGPTraceResolvedPath;
    os_unfair_lock_unlock(&gMSGPTracePathLock);
    if (resolved) return resolved;

    // The reentrancy guard is not optional. Asking NSFileManager for the
    // App-Group container runs the tweak's own redirect hook, whose resolver
    // (Paths.mm) logs, which comes straight back here. Unguarded that is
    // unbounded recursion on the first line a process logs. Guarded, the inner
    // call falls back to Caches for that one line.
    static _Thread_local BOOL resolving = NO;
    if (resolving) return MSGPTraceFallbackPath();

    resolving = YES;
    NSURL *shared = [NSFileManager.defaultManager
        containerURLForSecurityApplicationGroupIdentifier:@"group.com.facebook.Messenger"];
    resolving = NO;

    if (!shared.path.length) return MSGPTraceFallbackPath();

    [NSFileManager.defaultManager createDirectoryAtURL:shared
                           withIntermediateDirectories:YES
                                            attributes:nil
                                                 error:nil];
    NSString *path = [shared.path stringByAppendingPathComponent:@"messenger-plus-trace.log"];

    // Only once: the descriptor is keyed off this exact string.
    os_unfair_lock_lock(&gMSGPTracePathLock);
    if (!gMSGPTraceResolvedPath) gMSGPTraceResolvedPath = [path copy];
    NSString *result = gMSGPTraceResolvedPath;
    os_unfair_lock_unlock(&gMSGPTracePathLock);
    return result;
}

// Never resolves, so it cannot run the App-Group redirect hook and cannot log.
// Everything that runs while holding a lock must use this one: logging takes
// both of this file's locks and os_unfair_lock is not recursive, so resolving
// under either one deadlocks the process.
static NSString *MSGPTracePathNoResolve(void) {
    os_unfair_lock_lock(&gMSGPTracePathLock);
    NSString *resolved = gMSGPTraceResolvedPath;
    os_unfair_lock_unlock(&gMSGPTracePathLock);
    return resolved ?: MSGPTraceFallbackPath();
}

NSString *MSGPTraceFilePath(void) {
    return MSGPTracePath() ?: @"(none)";
}

BOOL MSGPTraceFileIsShared(void) {
    // Read under the lock: the resolver publishes this from whichever thread
    // logs first, so an unsynchronised read would be a data race.
    os_unfair_lock_lock(&gMSGPTracePathLock);
    BOOL shared = gMSGPTraceResolvedPath != nil;
    os_unfair_lock_unlock(&gMSGPTracePathLock);
    return shared;
}

static NSString *gMSGPTraceOpenedPath;

// Re-opens once if the path has improved from the private fallback to the
// shared container; without that an early launch line would pin the descriptor
// to the wrong file. Call with gMSGPTraceFileLock held: the descriptor, its path
// and the write have to move together, or one thread closes the file another is
// mid-write on.
static void MSGPTraceOpenFileLocked(NSString *path) {
    if (!path.length) return;
    if (gMSGPTraceFD >= 0 && [gMSGPTraceOpenedPath isEqualToString:path]) return;

    // A re-open always appends, so the lines written before the shared path
    // resolved are not what truncates it.
    BOOL reopening = gMSGPTraceFD >= 0;
    int flags = O_WRONLY | O_CREAT |
                ((MSGPLogsKeepAcrossLaunches() || reopening) ? O_APPEND : O_TRUNC);
    int fd = open(path.fileSystemRepresentation, flags, 0644);
    if (fd < 0) return;

    NSString *previous = gMSGPTraceOpenedPath;
    if (reopening) close(gMSGPTraceFD);
    gMSGPTraceFD = fd;
    gMSGPTraceOpenedPath = [path copy];

    // Move what the fallback already holds into the shared file. The App-Group
    // path resolves lazily, so the first lines a process writes land in the
    // private Caches file, while the export reads the shared one; without this
    // carry the early lines are lost from the record entirely.
    if (reopening && previous.length && [previous isEqualToString:MSGPTraceFallbackPath()]) {
        NSData *carried = [NSData dataWithContentsOfFile:previous];
        if (carried.length) {
            const char *bytes = carried.bytes;
            size_t remaining = carried.length;
            while (remaining > 0) {
                ssize_t written = write(fd, bytes, remaining);
                if (written <= 0) break;
                bytes += written;
                remaining -= (size_t)written;
            }
        }
        // Truncated, not deleted: the path stays valid for a line still
        // racing in, and nothing is carried twice.
        (void)truncate(previous.fileSystemRepresentation, 0);
    }
}

static void MSGPLogMirrorToFile(NSString *line) {
    // Never resolves: this runs under gMSGPLogLock, and resolving there would
    // re-enter MSGPLogRecord through the redirect hook's own logging and
    // deadlock. MSGPLogRecord resolves the path before locking.
    NSString *path = MSGPTracePathNoResolve();
    if (!path.length) return;

    NSString *withNewline = [line stringByAppendingString:@"\n"];
    const char *bytes = withNewline.UTF8String;
    if (!bytes) return;
    size_t remaining = strlen(bytes);

    os_unfair_lock_lock(&gMSGPTraceFileLock);
    MSGPTraceOpenFileLocked(path);
    while (gMSGPTraceFD >= 0 && remaining > 0) {
        ssize_t written = write(gMSGPTraceFD, bytes, remaining);
        if (written <= 0) break;   // A failed mirror must not stall a hook.
        bytes += written;
        remaining -= (size_t)written;
    }
    os_unfair_lock_unlock(&gMSGPTraceFileLock);
}

#pragma mark - The record

// A backstop against a flood. Reaching it empties the record rather than
// dropping the oldest lines: what overruns this ceiling is a flood, and a
// sliding window would hand back the flood with everything that explains it
// already pushed out.
static const NSUInteger kMSGPLogMaxLines = 10000;

/// Measured from the epoch, not from first launch, so every device turns over at
/// 00:00 and 12:00 UTC instead of drifting with each relaunch.
static const time_t kMSGPLogWindow = 12 * 60 * 60;

// Decided without NSUserDefaults: the stamp is a small file beside the log,
// read with POSIX calls. Defaults would mean the suite hook, and the suite hook
// logs; this runs while the record is being created, the one moment logging
// cannot be allowed to re-enter.
static NSString *MSGPLogWindowStampPath(NSString *logPath) {
    return logPath.length ? [logPath stringByAppendingPathExtension:@"window"] : nil;
}

static NSString *MSGPLogWindowStamp(void) {
    long long window = (long long)(time(NULL) / kMSGPLogWindow);
    return [NSString stringWithFormat:@"%lld", window];
}

// Writes this window's stamp as it goes, so it answers YES once per window.
static BOOL MSGPLogWindowRolledOver(NSString *logPath) {
    NSString *stampPath = MSGPLogWindowStampPath(logPath);
    if (!stampPath.length) return NO;

    NSString *current = MSGPLogWindowStamp();

    char buffer[32] = {0};
    int fd = open(stampPath.fileSystemRepresentation, O_RDONLY);
    if (fd >= 0) {
        ssize_t read_bytes = read(fd, buffer, sizeof(buffer) - 1);
        close(fd);
        if (read_bytes > 0 && strcmp(buffer, current.UTF8String) == 0) return NO;
    }

    fd = open(stampPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        const char *bytes = current.UTF8String;
        if (bytes) (void)!write(fd, bytes, strlen(bytes));
        close(fd);
    }

    NSString *retired = logPath.length ? [logPath stringByAppendingPathExtension:@"day"] : nil;
    if (retired.length) (void)unlink(retired.fileSystemRepresentation);

    return YES;
}

static NSMutableArray<NSString *> *MSGPLogLines(void) {
    static NSMutableArray<NSString *> *lines;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lines = [NSMutableArray array];

        NSString *path = MSGPTracePathNoResolve();

        // The twelve-hourly clear happens here, before the first line exists.
        // Driving it from a constructor is not "at launch": constructor order
        // is not a call site's to choose, so the clear would land mid-startup
        // and wipe what earlier constructors recorded.
        if (MSGPLogWindowRolledOver(path)) {
            if (path.length) (void)truncate(path.fileSystemRepresentation, 0);
        } else if (MSGPLogsKeepAcrossLaunches()) {
            NSString *existing = path.length ? [NSString stringWithContentsOfFile:path
                                                                         encoding:NSUTF8StringEncoding
                                                                            error:nil]
                                             : nil;
            for (NSString *line in [existing componentsSeparatedByString:@"\n"]) {
                if (line.length) [lines addObject:line];
            }
            // Inline rather than through MSGPLogClearLocked(), which would
            // call back into this dispatch_once and deadlock.
            if (lines.count >= kMSGPLogMaxLines) {
                [lines removeAllObjects];
                if (path.length) (void)truncate(path.fileSystemRepresentation, 0);
            }
        }
    });
    return lines;
}

static os_unfair_lock gMSGPLogLock = OS_UNFAIR_LOCK_INIT;

// Rebuilds the record from the file before anyone reads it, so a second process
// appending to the shared file (an app extension, were one ever added) is not
// missed: the count and the export come off the file rather than out of memory.
// Gated on the file having grown, because a Logs page would poll the count.
static void MSGPLogFlushPendingLocked(void);
static void MSGPLogClearLocked(void);

// Call with gMSGPLogLock held.
static void MSGPLogReloadIfChangedLocked(void) {
    static off_t lastSize = -1;

    // Send the run in progress to the file FIRST: the pending line is the one
    // line this process has written that is not in the file yet, and the record
    // is about to be rebuilt from the file.
    MSGPLogFlushPendingLocked();

    NSString *path = MSGPTracePathNoResolve();
    if (!path.length) return;

    struct stat info;
    if (stat(path.fileSystemRepresentation, &info) != 0) return;
    if (info.st_size == lastSize) return;
    lastSize = info.st_size;

    NSString *contents = [NSString stringWithContentsOfFile:path
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
    if (!contents) return;   // A torn read mid-append: keep what we have.

    NSMutableArray<NSString *> *fromFile = [NSMutableArray array];
    for (NSString *line in [contents componentsSeparatedByString:@"\n"]) {
        if (line.length) [fromFile addObject:line];
    }

    // A line this process holds but the file does not is KEPT, not dropped: a
    // replace would delete any line that never reached the file. Anything
    // missing is by construction older than what the file holds, so it goes in
    // front.
    NSMutableArray<NSString *> *lines = MSGPLogLines();
    NSSet<NSString *> *known = [NSSet setWithArray:fromFile];
    NSMutableArray<NSString *> *onlyInMemory = [NSMutableArray array];
    for (NSString *line in lines) {
        if (![known containsObject:line]) [onlyInMemory addObject:line];
    }

    [lines setArray:onlyInMemory];
    [lines addObjectsFromArray:fromFile];
    // Two processes writing one file can cross the ceiling here rather than at
    // the call that recorded the last line, so the same rule applies.
    if (lines.count >= kMSGPLogMaxLines) MSGPLogClearLocked();
}

// A run of consecutive identical lines collapses to one entry with a count.
// The in-memory entry is rewritten in place as the count climbs; os_log and the
// file mirror cannot rewrite what they already emitted, so they lag by one run:
// a line goes out when the next different line arrives.
static BOOL gMSGPRunOK = NO;
static NSString *gMSGPRunTag = nil;
static NSString *gMSGPRunMessage = nil;
static NSString *gMSGPPendingLine = nil;   // the run's line, not yet sent downstream
static NSUInteger gMSGPRepeatCount = 0;

static NSString *MSGPLineWithCount(NSString *base, NSUInteger count) {
    return count > 1 ? [NSString stringWithFormat:@"%@ x%lu", base, (unsigned long)count]
                     : base;
}

// Caller holds gMSGPLogLock. Ending the run matters: a repeat arriving after a
// flush must start a fresh line, not keep counting into one already written out.
static void MSGPLogFlushPendingLocked(void) {
    if (!gMSGPPendingLine) return;
    NSString *out = MSGPLineWithCount(gMSGPPendingLine, gMSGPRepeatCount);
    gMSGPPendingLine = nil;
    gMSGPRunTag = nil;
    gMSGPRunMessage = nil;
    gMSGPRepeatCount = 0;

    os_log(MSGPTraceLog(), "%{public}s", out.UTF8String);
    MSGPLogMirrorToFile(out);
}

// A process's LAST line would otherwise never be written anywhere: the run in
// progress only goes out when a different line arrives. For a short-lived
// process that is most of its log.
static void MSGPLogFlushAtExit(void) {
    os_unfair_lock_lock(&gMSGPLogLock);
    MSGPLogFlushPendingLocked();
    os_unfair_lock_unlock(&gMSGPLogLock);
}

void MSGPLogRecord(BOOL ok, NSString *_Nullable tag, NSString *message) {
    if (!message.length) return;

    // Before any lock: resolving runs the App-Group redirect hook and the
    // preference read runs the suite hook, and both log, so they have to happen
    // where re-entering this function is harmless. Everything downstream reads
    // the cached values instead of calling out.
    (void)MSGPTracePath();
    MSGPLogsPrimeKeepPreference();

    static dispatch_once_t exitOnce;
    dispatch_once(&exitOnce, ^{
        atexit(MSGPLogFlushAtExit);
    });

    os_unfair_lock_lock(&gMSGPLogLock);
    NSMutableArray<NSString *> *lines = MSGPLogLines();

    BOOL sameAsRun = gMSGPPendingLine != nil &&
                     ok == gMSGPRunOK &&
                     ((tag == nil && gMSGPRunTag == nil) ||
                      [tag isEqualToString:gMSGPRunTag]) &&
                     [message isEqualToString:gMSGPRunMessage];

    if (sameAsRun && lines.count > 0) {
        gMSGPRepeatCount++;
        // Keeps the timestamp the run started at.
        lines[lines.count - 1] = MSGPLineWithCount(gMSGPPendingLine, gMSGPRepeatCount);
        os_unfair_lock_unlock(&gMSGPLogLock);
        return;
    }

    MSGPLogFlushPendingLocked();

    NSString *line = MSGPLogFormatLine(ok, tag, message);
    gMSGPRunOK = ok;
    gMSGPRunTag = [tag copy];
    gMSGPRunMessage = [message copy];
    gMSGPPendingLine = line;
    gMSGPRepeatCount = 1;

    [lines addObject:line];

    // The record starts again and says so in its first line, because a log that
    // silently went short reads like logging broke.
    if (lines.count >= kMSGPLogMaxLines) {
        MSGPLogClearLocked();
        NSString *reason =
            [NSString stringWithFormat:@"log cleared: reached %lu lines",
                                       (unsigned long)kMSGPLogMaxLines];
        gMSGPRunOK = YES;
        gMSGPRunTag = nil;
        gMSGPRunMessage = [reason copy];
        gMSGPPendingLine = MSGPLogFormatLine(YES, nil, reason);
        gMSGPRepeatCount = 1;
        [lines addObject:gMSGPPendingLine];
    }
    os_unfair_lock_unlock(&gMSGPLogLock);
}

void MSGPTraceEmit(NSString *line) {
    if (!line.length) return;
    MSGPLogRecord(YES, nil, line);
}

NSUInteger MSGPLogLineCount(void) {
    os_unfair_lock_lock(&gMSGPLogLock);
    MSGPLogReloadIfChangedLocked();
    NSUInteger count = MSGPLogLines().count;
    os_unfair_lock_unlock(&gMSGPLogLock);
    return count;
}

// So a kept-across-launches log does not bring the cleared lines back.
static void MSGPLogEmptyFileMirror(void) {
    os_unfair_lock_lock(&gMSGPTraceFileLock);
    if (gMSGPTraceFD >= 0) {
        if (ftruncate(gMSGPTraceFD, 0) == 0) lseek(gMSGPTraceFD, 0, SEEK_SET);
    } else {
        NSString *path = MSGPTracePathNoResolve();
        if (path.length) [[NSData data] writeToFile:path atomically:YES];
    }
    os_unfair_lock_unlock(&gMSGPTraceFileLock);
}

// Call with gMSGPLogLock held. File lock inside record lock is the order the
// rest of this file already uses, so nothing new can deadlock here.
static void MSGPLogClearLocked(void) {
    [MSGPLogLines() removeAllObjects];
    // End any run in progress so a repeat after the clear starts a fresh line.
    gMSGPPendingLine = nil;
    gMSGPRunTag = nil;
    gMSGPRunMessage = nil;
    gMSGPRepeatCount = 0;
    MSGPLogEmptyFileMirror();
}

void MSGPLogClear(void) {
    os_unfair_lock_lock(&gMSGPLogLock);
    MSGPLogClearLocked();
    os_unfair_lock_unlock(&gMSGPLogLock);
}

void MSGPLogClearIfDue(void) {
    // The clear itself happens where the record is created (MSGPLogLines); this
    // only has to touch the record, which is what runs the window check.
    // Priming first keeps the preference read out of the locked path.
    MSGPLogsPrimeKeepPreference();

    os_unfair_lock_lock(&gMSGPLogLock);
    (void)MSGPLogLines();
    os_unfair_lock_unlock(&gMSGPLogLock);
}

#pragma mark - Feature diagnostics

void MSGPDiag(NSString *feature, NSString *format, ...) {
    if (!format) return;
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    MSGPLogRecord(YES, feature, msg);
}

void MSGPDiagFail(NSString *feature, NSString *format, ...) {
    if (!format) return;
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    MSGPLogRecord(NO, feature, msg);
}

#pragma mark - Fire accounting

void MSGPTraceDidFire(const char *name) {
    if (!name) return;
    MSGPLogRecord(YES, @"fire", @(name));
}

#pragma mark - Device information

// On the Simulator sysctl reports the host architecture, so the identifier
// comes from the environment there.
static NSString *MSGPDeviceIdentifier(void) {
    NSString *simulated =
        NSProcessInfo.processInfo.environment[@"SIMULATOR_MODEL_IDENTIFIER"];
    if (simulated.length) return simulated;

    size_t size = 0;
    if (sysctlbyname("hw.machine", NULL, &size, NULL, 0) != 0 || size == 0) return nil;
    char *value = (char *)malloc(size);
    if (!value) return nil;
    NSString *result = nil;
    if (sysctlbyname("hw.machine", value, &size, NULL, 0) == 0) {
        result = [NSString stringWithUTF8String:value];
    }
    free(value);
    return result;
}

static NSString *gMSGPDeviceName = nil;
static os_unfair_lock gMSGPDeviceNameLock = OS_UNFAIR_LOCK_INIT;

// A public device list; the entry whose "identifier" matches this hardware
// carries the marketing "name".
static NSString *const kMSGPDeviceListURL = @"https://api.ipsw.me/v4/devices";

// On-disk cache, so an offline phone keeps the name it learned earlier.
static NSString *_Nullable MSGPDeviceNameCachePath(void) {
    NSString *support = NSSearchPathForDirectoriesInDomains(
        NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    if (!support.length) return nil;
    NSString *dir = [support stringByAppendingPathComponent:@"MessengerPlus"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir
                            withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:@"device-name.txt"];
}

static void MSGPSetResolvedDeviceName(NSString *name) {
    if (!name.length) return;
    os_unfair_lock_lock(&gMSGPDeviceNameLock);
    gMSGPDeviceName = [name copy];
    os_unfair_lock_unlock(&gMSGPDeviceNameLock);
    NSString *path = MSGPDeviceNameCachePath();
    if (path) [name writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

// Looked up by hardware identifier, so a model newer than this build still gets
// its real name and no device table need ship in the binary. Only the hardware
// identifier leaves the device, never UIDevice.name, which usually holds the
// owner's own name. Runs once; the raw identifier stands in until it resolves.
void MSGPResolveDeviceName(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *identifier = MSGPDeviceIdentifier();
        if (!identifier.length) return;

        NSString *path = MSGPDeviceNameCachePath();
        NSString *cached = path ? [[NSString stringWithContentsOfFile:path
                                                             encoding:NSUTF8StringEncoding
                                                                error:nil]
                                      stringByTrimmingCharactersInSet:
                                          NSCharacterSet.whitespaceAndNewlineCharacterSet]
                                : nil;
        if (cached.length) {
            os_unfair_lock_lock(&gMSGPDeviceNameLock);
            gMSGPDeviceName = cached;
            os_unfair_lock_unlock(&gMSGPDeviceNameLock);
            return;
        }

        NSURLSessionConfiguration *cfg =
            NSURLSessionConfiguration.ephemeralSessionConfiguration;
        cfg.timeoutIntervalForRequest = 20;
        NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg];
        [[session dataTaskWithURL:[NSURL URLWithString:kMSGPDeviceListURL]
                completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            (void)response;
            if (error || !data.length) {
                MSGPDiagFail(@"trace", @"device list unreachable (%@) - naming the device by "
                                      @"its identifier",
                            error.localizedDescription ?: @"empty response");
                return;
            }
            id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if (![parsed isKindOfClass:NSArray.class]) {
                MSGPDiagFail(@"trace", @"device list was not the expected array");
                return;
            }
            for (id entry in (NSArray *)parsed) {
                if (![entry isKindOfClass:NSDictionary.class]) continue;
                id entryId = entry[@"identifier"];
                if (![entryId isKindOfClass:NSString.class] ||
                    ![entryId isEqualToString:identifier]) continue;
                id name = entry[@"name"];
                if ([name isKindOfClass:NSString.class] && [name length]) {
                    MSGPSetResolvedDeviceName(name);
                    MSGPDiag(@"trace", @"device resolved %@ -> %@", identifier, name);
                }
                return;
            }
            MSGPDiagFail(@"trace", @"device list has no entry for %@", identifier);
        }] resume];
    });
}

NSString *MSGPDeviceDisplayName(void) {
    MSGPResolveDeviceName();
    os_unfair_lock_lock(&gMSGPDeviceNameLock);
    NSString *resolved = gMSGPDeviceName;
    os_unfair_lock_unlock(&gMSGPDeviceNameLock);
    if (resolved.length) return resolved;
    return MSGPDeviceIdentifier() ?: @"Unknown device";
}

#pragma mark - Export

static NSString *MSGPLogHeader(NSUInteger lineCount) {
    NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;

    NSArray<NSArray<NSString *> *> *rows = @[
        @[ @"exported",      MSGPLogStamp() ],
        @[ @"tweak_version", MSGP_VERSION ],
        @[ @"device_name",   MSGPDeviceDisplayName() ],
        @[ @"ios_version",   [NSString stringWithFormat:@"%ld.%ld.%ld",
                              (long)os.majorVersion, (long)os.minorVersion, (long)os.patchVersion] ],
        @[ @"log_lines",     [NSString stringWithFormat:@"%lu", (unsigned long)lineCount] ],
        // Which file this came from and whether the extension could reach it.
        // Built outside both locks, so asking is safe here and nowhere inside
        // the funnel.
        @[ @"trace_file",    MSGPTraceFilePath() ],
        @[ @"trace_shared",  MSGPTraceFileIsShared() ? @"yes (shared App-Group container)"
                                                     : @"NO (private Caches fallback)" ],
    ];

    NSMutableString *text = [NSMutableString stringWithString:@"Messenger Plus log\n\n"];
    for (NSArray<NSString *> *row in rows) {
        [text appendFormat:@"%-14s ---->  %@\n", row[0].UTF8String, row[1]];
    }
    [text appendString:@"\n"];
    return text;
}

NSString *MSGPLogExportText(void) {
    os_unfair_lock_lock(&gMSGPLogLock);
    MSGPLogReloadIfChangedLocked();
    NSArray<NSString *> *snapshot = [MSGPLogLines() copy];
    os_unfair_lock_unlock(&gMSGPLogLock);

    NSMutableString *text = [NSMutableString stringWithString:MSGPLogHeader(snapshot.count)];
    for (NSString *line in snapshot) {
        [text appendString:line];
        [text appendString:@"\n"];
    }
    return text;
}

NSURL *_Nullable MSGPLogWriteExportFile(void) {
    time_t now = time(NULL);
    struct tm parts;
    localtime_r(&now, &parts);

    // '-' where a log line uses ':' and '/': a colon is legal on device but
    // renders badly in the share sheet and in receiving apps.
    char stamp[32];
    snprintf(stamp, sizeof(stamp), "%02d-%02d_%02d-%02d-%02d",
             parts.tm_hour, parts.tm_min,
             parts.tm_mday, parts.tm_mon + 1, (parts.tm_year + 1900) % 100);

    NSString *name = [NSString stringWithFormat:@"Messenger-Plus-%s.txt", stamp];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:name];

    NSError *error = nil;
    BOOL ok = [MSGPLogExportText() writeToFile:path atomically:YES
                                     encoding:NSUTF8StringEncoding error:&error];
    if (!ok) {
        os_log(MSGPTraceLog(), "log export failed %{public}s",
               error.localizedDescription.UTF8String ?: "(unknown)");
        return nil;
    }
    return [NSURL fileURLWithPath:path];
}
