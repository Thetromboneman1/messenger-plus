// Records messages as their rows render so a deleted message can be rebuilt
// (anti-revoke) and an edited one listed. One plist per account in the container.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MSGPEditEntry : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic) long long timestampMs;   // 0 when unknown
@end

@interface MSGPMessageMemory : NSObject

@property (class, readonly) MSGPMessageMemory *shared;

/// Switches to the logged-in account's own file; 0 is ignored (writes stay held).
- (void)setActiveAccountUid:(long long)uid;
- (nullable NSString *)currentAccountUid;

- (nullable NSURL *)exportFileURL;
- (BOOL)importFromPath:(NSString *)path error:(NSString *_Nullable *_Nullable)error;

/// @c nativeEdits is Messenger's own prior versions when exposed, else texts seen.
- (void)recordKey:(NSString *)key
             text:(nullable NSString *)text
      nativeEdits:(nullable NSArray<MSGPEditEntry *> *)nativeEdits
      timestampMs:(long long)timestampMs;

- (void)registerAlias:(NSString *)alias canonical:(NSString *)canonical;

// Session-only snapshot of a message's live content objects, kept once per field.
- (void)snapshotValue:(nullable id)value field:(NSString *)field key:(NSString *)key;
- (nullable id)snapshotValueForField:(NSString *)field key:(NSString *)key;
- (BOOL)hasSnapshotKey:(NSString *)key;

- (nullable NSString *)originalForKey:(NSString *)key;
- (void)markDeletedKey:(NSString *)key;
- (BOOL)isDeletedKey:(NSString *)key;

- (BOOL)hasMediaForKey:(NSString *)key;                   // disk-backed, survives restart
- (nullable NSString *)mediaPathForKey:(NSString *)key;   // absolute file path, nil if gone
- (nullable NSString *)mediaTypeForKey:(NSString *)key;   // "photo" | "video" | "voice"

- (void)archiveMediaForKey:(NSString *)key   // copies/downloads off-thread, deduped
                      type:(NSString *)type
                 extension:(NSString *)extension
                 localPath:(nullable NSString *)localPath
                 remoteURL:(nullable NSString *)remoteURL;

- (void)clearAll;

/// Folds the notification-service extension's background captures into the store.
- (void)ingestPendingCaptures;

/// Every version oldest first (original first, current last); empty when none.
- (NSArray<MSGPEditEntry *> *)versionsForKey:(NSString *)key;

@end

NS_ASSUME_NONNULL_END
