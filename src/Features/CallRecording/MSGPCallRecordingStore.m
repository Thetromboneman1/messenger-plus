#import "MSGPCallRecordingStore.h"

#import "MSGPlus.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"

#import <AVFoundation/AVFoundation.h>

static NSString *const kMetaName     = @"name";
static NSString *const kMetaPeer     = @"peer";
static NSString *const kMetaPinned   = @"pinned";
static NSString *const kMetaDuration = @"duration";

static NSString *const kRecordingExtension = @"m4a";
static NSString *const kMetaFileName        = @".meta.plist";

#pragma mark - Item

@interface MSGPCallRecordingItem ()
@property (nonatomic, copy) NSString *fileName;
@property (nonatomic, copy) NSURL *fileURL;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSDate *date;
@property (nonatomic) NSTimeInterval duration;
@property (nonatomic) unsigned long long sizeBytes;
@property (nonatomic, copy, nullable) NSString *peerName;
@property (nonatomic) BOOL pinned;
@end

@implementation MSGPCallRecordingItem
@end

#pragma mark - Store

@implementation MSGPCallRecordingStore {
    NSURL *_directory;
    NSMutableDictionary<NSString *, NSDictionary *> *_meta;
}

+ (MSGPCallRecordingStore *)shared {
    static MSGPCallRecordingStore *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[self alloc] init]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSURL *support = [NSFileManager.defaultManager
            URLForDirectory:NSApplicationSupportDirectory
                   inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil];
        _directory = [support URLByAppendingPathComponent:@"MessengerPlusCallRecordings"
                                             isDirectory:YES];
        [NSFileManager.defaultManager createDirectoryAtURL:_directory
                               withIntermediateDirectories:YES attributes:nil error:nil];
        _meta = [[NSDictionary dictionaryWithContentsOfURL:[self metaURL]] mutableCopy]
                    ?: [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSURL *)recordingsDirectory { return _directory; }
- (NSURL *)metaURL { return [_directory URLByAppendingPathComponent:kMetaFileName]; }

- (void)persistMeta {
    [_meta writeToURL:[self metaURL] error:nil];
}

- (MSGPCallRecordingItem *)itemForURL:(NSURL *)url {
    NSString *name = url.lastPathComponent;
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:url.path error:nil];
    if (!attrs) return nil;

    NSDictionary *meta = _meta[name];
    MSGPCallRecordingItem *item = [[MSGPCallRecordingItem alloc] init];
    item.fileName = name;
    item.fileURL = url;
    item.date = attrs[NSFileCreationDate] ?: attrs[NSFileModificationDate] ?: NSDate.date;
    item.sizeBytes = [attrs[NSFileSize] unsignedLongLongValue];
    item.peerName = meta[kMetaPeer];
    item.pinned = [meta[kMetaPinned] boolValue];
    item.duration = [meta[kMetaDuration] doubleValue];
    item.displayName = [self displayNameForItem:item custom:meta[kMetaName]];
    return item;
}

- (NSString *)displayNameForItem:(MSGPCallRecordingItem *)item custom:(NSString *)custom {
    if (custom.length) return custom;
    if (item.peerName.length) return item.peerName;
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.dateStyle = NSDateFormatterMediumStyle;
        formatter.timeStyle = NSDateFormatterShortStyle;
    });
    return [formatter stringFromDate:item.date];
}

- (NSArray<MSGPCallRecordingItem *> *)allRecordings {
    NSArray<NSURL *> *contents = [NSFileManager.defaultManager
        contentsOfDirectoryAtURL:_directory
      includingPropertiesForKeys:@[NSURLCreationDateKey, NSURLFileSizeKey]
                         options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];

    NSMutableArray<MSGPCallRecordingItem *> *items = [NSMutableArray array];
    for (NSURL *url in contents) {
        if (![url.pathExtension.lowercaseString isEqualToString:kRecordingExtension]) continue;
        MSGPCallRecordingItem *item = [self itemForURL:url];
        if (item) [items addObject:item];
    }
    [items sortUsingComparator:^NSComparisonResult(MSGPCallRecordingItem *a, MSGPCallRecordingItem *b) {
        if (a.pinned != b.pinned) return a.pinned ? NSOrderedAscending : NSOrderedDescending;
        return [b.date compare:a.date];
    }];
    return items;
}

- (unsigned long long)totalBytes {
    unsigned long long total = 0;
    for (MSGPCallRecordingItem *item in [self allRecordings]) total += item.sizeBytes;
    return total;
}

- (void)registerFinishedRecordingAtURL:(NSURL *)url
                              duration:(NSTimeInterval)duration
                              peerName:(NSString *)peerName {
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    if (peerName.length) entry[kMetaPeer] = peerName;
    entry[kMetaDuration] = @(duration);
    _meta[url.lastPathComponent] = entry;
    [self persistMeta];
    [self enforceStorageCap];
}

- (NSMutableDictionary *)mutableMetaFor:(NSString *)fileName {
    return [(_meta[fileName] ?: @{}) mutableCopy];
}

- (void)renameRecording:(MSGPCallRecordingItem *)item to:(NSString *)name {
    NSMutableDictionary *entry = [self mutableMetaFor:item.fileName];
    NSString *trimmed = [name stringByTrimmingCharactersInSet:
                            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length) entry[kMetaName] = trimmed; else [entry removeObjectForKey:kMetaName];
    _meta[item.fileName] = entry;
    [self persistMeta];
}

- (void)setPinned:(BOOL)pinned forRecording:(MSGPCallRecordingItem *)item {
    NSMutableDictionary *entry = [self mutableMetaFor:item.fileName];
    entry[kMetaPinned] = @(pinned);
    _meta[item.fileName] = entry;
    [self persistMeta];
}

- (void)deleteRecording:(MSGPCallRecordingItem *)item {
    [NSFileManager.defaultManager removeItemAtURL:item.fileURL error:nil];
    [_meta removeObjectForKey:item.fileName];
    [self persistMeta];
}

- (void)enforceStorageCap {
    double capMB = [MSGPPrefs.shared doubleForKey:MSGPKeyCallRecMaxStorageMB];
    if (capMB <= 0) return;
    unsigned long long cap = (unsigned long long)(capMB * 1024.0 * 1024.0);

    NSArray<MSGPCallRecordingItem *> *all = [self allRecordings];
    unsigned long long total = 0;
    for (MSGPCallRecordingItem *item in all) total += item.sizeBytes;
    if (total <= cap) return;

    // Oldest unpinned first. A pinned recording is never evicted, even when that
    // leaves the library over the cap: the user asked to keep it.
    NSMutableArray<MSGPCallRecordingItem *> *evictable = [NSMutableArray array];
    for (MSGPCallRecordingItem *item in all) if (!item.pinned) [evictable addObject:item];
    [evictable sortUsingComparator:^NSComparisonResult(MSGPCallRecordingItem *a, MSGPCallRecordingItem *b) {
        return [a.date compare:b.date];
    }];

    for (MSGPCallRecordingItem *item in evictable) {
        if (total <= cap) break;
        total -= item.sizeBytes;
        [self deleteRecording:item];
        MSGPDiag(@"callrec", @"evicted %@ to stay under the %.0f MB cap", item.fileName, capMB);
    }
}

@end
