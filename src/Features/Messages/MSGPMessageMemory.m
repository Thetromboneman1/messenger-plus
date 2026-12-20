// See MSGPMessageMemory.h.

#import "MSGPMessageMemory.h"
#import "MSGPTrace.h"
#import <os/lock.h>

// Stored as a plist in the shared App-Group container, so the archive survives a
// re-signed reinstall (the private NSUserDefaults suite does not).
static NSString *const kLegacySuite = @"com.shajon.msgplus";
static NSString *const kEditsKey = @"msgpHistoryEdits";          // dict: key -> [ {text,ts} ]
static NSString *const kOriginalsKey = @"msgpHistoryOriginals";  // dict: key -> text
static NSString *const kMetaKey = @"meta";
static NSString *const kAccountUidKey = @"account_uid";
static NSString *const kSchemaKey = @"schema_version";
static NSString *const kSchemaVersion = @"1";
static NSString *const kStoreFilePrefix = @"MSGPMessageHistory-";   // + <uid>.plist, one per account
static NSString *const kLegacyStoreFile = @"MSGPMessageHistory.plist";  // pre-multi-account single file
static const NSUInteger kMaxVersionsPerKey = 12;
static const NSUInteger kMaxKeys = 500;
static const NSUInteger kMaxOriginals = 1500;
static const NSUInteger kMaxPersistOriginals = 1000;

@implementation MSGPEditEntry
@end

@implementation MSGPMessageMemory {
    os_unfair_lock _lock;
    NSMutableDictionary<NSString *, NSString *> *_originalByKey;
    NSMutableArray<NSString *> *_originalOrder;

    NSMutableSet<NSString *> *_deleted;
    NSMutableArray<NSString *> *_deletedOrder;

    NSMutableDictionary<NSString *, NSString *> *_alias;   // otid -> stable messageId
    NSMutableArray<NSString *> *_aliasOrder;

    NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, id> *> *_snap;  // key -> {field -> value}
    NSMutableArray<NSString *> *_snapOrder;

    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *_edits;
    NSMutableArray<NSString *> *_editOrder;

    // Originals persisted so keep-deleted survives an app restart.
    NSMutableDictionary<NSString *, NSString *> *_originalsPersist;
    NSMutableArray<NSString *> *_originalsPersistOrder;

    NSString *_storePath;
    NSString *_currentUid;   // the account the in-memory maps belong to
    dispatch_queue_t _writeQueue;
    BOOL _writePending;
}

+ (MSGPMessageMemory *)shared {
    static MSGPMessageMemory *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[self alloc] init]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _originalByKey = [NSMutableDictionary dictionary];
        _originalOrder = [NSMutableArray array];
        _deleted = [NSMutableSet set];
        _deletedOrder = [NSMutableArray array];
        _alias = [NSMutableDictionary dictionary];
        _aliasOrder = [NSMutableArray array];
        _snap = [NSMutableDictionary dictionary];
        _snapOrder = [NSMutableArray array];
        _edits = [NSMutableDictionary dictionary];
        _editOrder = [NSMutableArray array];
        _originalsPersist = [NSMutableDictionary dictionary];
        _originalsPersistOrder = [NSMutableArray array];
        _writeQueue = dispatch_queue_create("com.shajon.msgplus.editstore", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

+ (NSString *)containerDirectory {
    NSURL *group = [NSFileManager.defaultManager
        containerURLForSecurityApplicationGroupIdentifier:@"group.com.facebook.Messenger"];
    NSString *base = group.path;
    if (!base.length) {
        base = NSSearchPathForDirectoriesInDomains(
            NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    }
    if (!base.length) return nil;
    [NSFileManager.defaultManager createDirectoryAtPath:base
                            withIntermediateDirectories:YES attributes:nil error:nil];
    return base;
}

+ (NSString *)storePathForUid:(NSString *)uid {
    NSString *dir = [self containerDirectory];
    if (!dir.length || !uid.length) return nil;
    return [dir stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@%@.plist", kStoreFilePrefix, uid]];
}

// Switches the in-memory store to the active account's file, so one account's
// history never shows in or merges with another's. Cheap when unchanged.
- (void)setActiveAccountUid:(long long)uid {
    if (uid == 0) return;
    NSString *u = [@(uid) stringValue];
    os_unfair_lock_lock(&_lock);
    if ([u isEqualToString:_currentUid]) { os_unfair_lock_unlock(&_lock); return; }
    if (_currentUid) [self writeStoreLocked];   // flush the account we are leaving
    [self clearMapsLocked];
    _currentUid = u;
    _storePath = [[self class] storePathForUid:u];
    [self loadStoreLocked];
    os_unfair_lock_unlock(&_lock);
    MSGPDiag(@"history", @"active account uid=%@ file=%@", u, _storePath.lastPathComponent ?: @"(none)");
}

- (NSString *)currentAccountUid {
    os_unfair_lock_lock(&_lock);
    NSString *u = _currentUid;
    os_unfair_lock_unlock(&_lock);
    return u;
}

- (void)clearMapsLocked {
    [_originalByKey removeAllObjects]; [_originalOrder removeAllObjects];
    [_deleted removeAllObjects]; [_deletedOrder removeAllObjects];
    [_alias removeAllObjects]; [_aliasOrder removeAllObjects];
    [_snap removeAllObjects]; [_snapOrder removeAllObjects];
    [_edits removeAllObjects]; [_editOrder removeAllObjects];
    [_originalsPersist removeAllObjects]; [_originalsPersistOrder removeAllObjects];
}

// Caller holds _lock. Loads the active account's file, migrating the pre
// multi-account single file into the first account that opens.
- (void)loadStoreLocked {
    NSDictionary *root = _storePath.length ? [NSDictionary dictionaryWithContentsOfFile:_storePath] : nil;
    if (![root[kEditsKey] isKindOfClass:NSDictionary.class] &&
        ![root[kOriginalsKey] isKindOfClass:NSDictionary.class]) {
        NSString *legacy = [[[self class] containerDirectory] stringByAppendingPathComponent:kLegacyStoreFile];
        NSDictionary *old = [NSDictionary dictionaryWithContentsOfFile:legacy];
        if (old) {
            root = old;
            [NSFileManager.defaultManager removeItemAtPath:legacy error:nil];
        }
    }
    [self mergeRoot:root];
    MSGPDiag(@"history", @"store loaded: %lu originals, %lu edit keys from %@",
             (unsigned long)_originalsPersist.count, (unsigned long)_edits.count,
             _storePath.lastPathComponent ?: @"(none)");
}

// Caller holds _lock. Idempotent merge of a plist root into the maps.
- (void)mergeRoot:(NSDictionary *)root {
    NSDictionary *edits = root[kEditsKey];
    NSDictionary *origs = root[kOriginalsKey];
    for (NSString *key in edits) {
        if ([edits[key] isKindOfClass:NSArray.class] && !_edits[key]) {
            _edits[key] = [edits[key] mutableCopy];
            [_editOrder addObject:key];
        }
    }
    for (NSString *key in origs) {
        if ([origs[key] isKindOfClass:NSString.class] && !_originalsPersist[key]) {
            _originalsPersist[key] = origs[key];
            [_originalsPersistOrder addObject:key];
        }
    }
}

// Caller holds _lock. Synchronous write of the active account's file.
- (void)writeStoreLocked {
    if (!_storePath.length) return;
    NSDictionary *root = @{ kMetaKey : @{ kAccountUidKey : _currentUid ?: @"", kSchemaKey : kSchemaVersion },
                            kEditsKey : [_edits copy], kOriginalsKey : [_originalsPersist copy] };
    [root writeToFile:_storePath atomically:YES];
}

#pragma mark - Record

// Caller holds _lock.
- (NSString *)canonicalLocked:(NSString *)key {
    NSString *c = _alias[key];
    return c.length ? c : key;
}

- (void)registerAlias:(NSString *)alias canonical:(NSString *)canonical {
    if (!alias.length || !canonical.length || [alias isEqualToString:canonical]) return;
    os_unfair_lock_lock(&_lock);
    if (![_alias[alias] isEqualToString:canonical]) {
        MSGPDiag(@"history", @"alias otid=%@ -> mid=%@", alias, canonical);
        _alias[alias] = canonical;
        [_aliasOrder addObject:alias];
        while (_aliasOrder.count > 2000) {
            [_alias removeObjectForKey:_aliasOrder.firstObject];
            [_aliasOrder removeObjectAtIndex:0];
        }
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)recordKey:(NSString *)key
             text:(NSString *)text
      nativeEdits:(NSArray<MSGPEditEntry *> *)nativeEdits
      timestampMs:(long long)timestampMs {
    if (!key.length) return;
    os_unfair_lock_lock(&_lock);
    key = [self canonicalLocked:key];

    BOOL dirty = NO, newOriginal = NO;
    if (text.length && !_originalByKey[key]) {
        _originalByKey[key] = text;
        newOriginal = YES;
        [_originalOrder addObject:key];
        while (_originalOrder.count > kMaxOriginals) {
            NSString *old = _originalOrder.firstObject;
            [_originalByKey removeObjectForKey:old];
            [_originalOrder removeObjectAtIndex:0];
        }
        if (!_originalsPersist[key]) {
            _originalsPersist[key] = text;
            [_originalsPersistOrder addObject:key];
            while (_originalsPersistOrder.count > kMaxPersistOriginals) {
                [_originalsPersist removeObjectForKey:_originalsPersistOrder.firstObject];
                [_originalsPersistOrder removeObjectAtIndex:0];
            }
            dirty = YES;
        }
    }
    if (newOriginal) MSGPDiag(@"history", @"archived key=%@ len=%lu", key, (unsigned long)text.length);

    NSMutableArray<NSDictionary *> *versions = [self buildVersionsForKey:key text:text
                                                            nativeEdits:nativeEdits timestampMs:timestampMs];
    if (versions && ![versions isEqualToArray:_edits[key]]) {
        if (!_edits[key]) {
            [_editOrder addObject:key];
            while (_editOrder.count > kMaxKeys) {
                [_edits removeObjectForKey:_editOrder.firstObject];
                [_editOrder removeObjectAtIndex:0];
            }
        }
        _edits[key] = versions;
        dirty = YES;
        MSGPDiag(@"history", @"versions key=%@ n=%lu", key, (unsigned long)versions.count);
    }
    if (dirty) [self scheduleWriteLocked];
    os_unfair_lock_unlock(&_lock);
}

// Coalesces bursts of changes into one write. Caller holds _lock.
- (void)scheduleWriteLocked {
    if (_writePending || !_storePath.length) return;
    _writePending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), _writeQueue, ^{
        os_unfair_lock_lock(&self->_lock);
        NSString *path = self->_storePath;
        NSDictionary *root = @{ kMetaKey : @{ kAccountUidKey : self->_currentUid ?: @"", kSchemaKey : kSchemaVersion },
                                kEditsKey : [self->_edits copy], kOriginalsKey : [self->_originalsPersist copy] };
        self->_writePending = NO;
        os_unfair_lock_unlock(&self->_lock);
        BOOL ok = path.length && [root writeToFile:path atomically:YES];
        MSGPDiag(@"history", @"store saved: %lu originals, %lu edit keys (%@)",
                 (unsigned long)[root[kOriginalsKey] count], (unsigned long)[root[kEditsKey] count],
                 ok ? @"ok" : @"FAILED");
    });
}

// Caller holds _lock. Returns the new version list, or nil when nothing changes.
- (NSMutableArray<NSDictionary *> *)buildVersionsForKey:(NSString *)key text:(NSString *)text
                                             nativeEdits:(NSArray<MSGPEditEntry *> *)nativeEdits
                                             timestampMs:(long long)timestampMs {
    NSMutableArray<NSDictionary *> *versions = [NSMutableArray array];
    if (nativeEdits.count) {
        for (MSGPEditEntry *e in nativeEdits) {
            if (e.text.length) [versions addObject:@{ @"text" : e.text, @"ts" : @(e.timestampMs) }];
        }
        if (text.length && ![[versions.lastObject objectForKey:@"text"] isEqualToString:text]) {
            [versions addObject:@{ @"text" : text, @"ts" : @(timestampMs) }];
        }
    } else {
        versions = [_edits[key] mutableCopy] ?: [NSMutableArray array];
        if (!text.length) return nil;
        NSString *last = [versions.lastObject objectForKey:@"text"];
        if ([last isEqualToString:text]) return nil;
        [versions addObject:@{ @"text" : text, @"ts" : @(timestampMs) }];
    }
    while (versions.count > kMaxVersionsPerKey) [versions removeObjectAtIndex:0];
    return versions.count ? versions : nil;
}

#pragma mark - Read

- (NSString *)originalForKey:(NSString *)key {
    if (!key.length) return nil;
    os_unfair_lock_lock(&_lock);
    key = [self canonicalLocked:key];
    NSString *text = _originalByKey[key];
    if (!text.length) text = _originalsPersist[key];
    if (!text.length) text = [_edits[key].firstObject objectForKey:@"text"];
    os_unfair_lock_unlock(&_lock);
    return text.length ? text : nil;
}

- (void)markDeletedKey:(NSString *)key {
    if (!key.length) return;
    os_unfair_lock_lock(&_lock);
    key = [self canonicalLocked:key];
    if (![_deleted containsObject:key]) {
        [_deleted addObject:key];
        [_deletedOrder addObject:key];
        while (_deletedOrder.count > 2000) {
            [_deleted removeObject:_deletedOrder.firstObject];
            [_deletedOrder removeObjectAtIndex:0];
        }
    }
    os_unfair_lock_unlock(&_lock);
}

- (BOOL)isDeletedKey:(NSString *)key {
    if (!key.length) return NO;
    os_unfair_lock_lock(&_lock);
    BOOL d = [_deleted containsObject:[self canonicalLocked:key]];
    os_unfair_lock_unlock(&_lock);
    return d;
}

- (NSArray<MSGPEditEntry *> *)versionsForKey:(NSString *)key {
    if (!key.length) return @[];
    os_unfair_lock_lock(&_lock);
    NSArray<NSDictionary *> *raw = [_edits[[self canonicalLocked:key]] copy];
    os_unfair_lock_unlock(&_lock);
    NSMutableArray<MSGPEditEntry *> *out = [NSMutableArray array];
    for (NSDictionary *d in raw) {
        MSGPEditEntry *e = [MSGPEditEntry new];
        e.text = d[@"text"];
        e.timestampMs = [d[@"ts"] longLongValue];
        if (e.text.length) [out addObject:e];
    }
    return out;
}

#pragma mark - Content snapshot (session only)

- (void)snapshotValue:(id)value field:(NSString *)field key:(NSString *)key {
    if (!value || !field.length || !key.length) return;
    os_unfair_lock_lock(&_lock);
    key = [self canonicalLocked:key];
    NSMutableDictionary *fields = _snap[key];
    if (!fields) {
        fields = [NSMutableDictionary dictionary];
        _snap[key] = fields;
        [_snapOrder addObject:key];
        while (_snapOrder.count > 800) {
            [_snap removeObjectForKey:_snapOrder.firstObject];
            [_snapOrder removeObjectAtIndex:0];
        }
    }
    if (!fields[field]) fields[field] = value;   // first live value only
    os_unfair_lock_unlock(&_lock);
}

- (id)snapshotValueForField:(NSString *)field key:(NSString *)key {
    if (!field.length || !key.length) return nil;
    os_unfair_lock_lock(&_lock);
    id v = _snap[[self canonicalLocked:key]][field];
    os_unfair_lock_unlock(&_lock);
    return v;
}

- (BOOL)hasSnapshotKey:(NSString *)key {
    if (!key.length) return NO;
    os_unfair_lock_lock(&_lock);
    key = [self canonicalLocked:key];
    BOOL has = _snap[key].count > 0 || _originalByKey[key].length > 0 ||
               _originalsPersist[key].length > 0 || _edits[key].count > 0;
    os_unfair_lock_unlock(&_lock);
    return has;
}

#pragma mark - Export / import

- (NSURL *)exportFileURL {
    os_unfair_lock_lock(&_lock);
    NSString *path = _storePath;
    if (path.length) [self writeStoreLocked];
    os_unfair_lock_unlock(&_lock);
    return path.length ? [NSURL fileURLWithPath:path] : nil;
}

- (BOOL)importFromPath:(NSString *)path error:(NSString **)error {
    NSDictionary *root = path.length ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
    if (![root isKindOfClass:NSDictionary.class]) { if (error) *error = @"unreadable"; return NO; }
    os_unfair_lock_lock(&_lock);
    NSString *uid = _currentUid;
    NSString *importUid = [root[kMetaKey] isKindOfClass:NSDictionary.class] ? root[kMetaKey][kAccountUidKey] : nil;
    if (!uid.length) { os_unfair_lock_unlock(&_lock); if (error) *error = @"no-account"; return NO; }
    if (importUid.length && ![importUid isEqualToString:uid]) {
        os_unfair_lock_unlock(&_lock);
        MSGPDiag(@"history", @"import REFUSED: bundle uid=%@ current=%@", importUid, uid);
        if (error) *error = @"account-mismatch";
        return NO;
    }
    [self mergeRoot:root];
    [self scheduleWriteLocked];
    os_unfair_lock_unlock(&_lock);
    MSGPDiag(@"history", @"import merged into uid=%@: now %lu originals, %lu edit keys",
             uid, (unsigned long)_originalsPersist.count, (unsigned long)_edits.count);
    return YES;
}

@end
