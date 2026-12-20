// Records messages as their rows render so a deleted message of any content type
// can be rebuilt (anti-revoke) and an edited one can list its versions. One plist
// per account (keyed by the logged-in viewerId) in the shared App-Group container.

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

// Session-only snapshot of a message's live content objects (attachments,
// reactions, edit-history array, routing type), kept once per field.
- (void)snapshotValue:(nullable id)value field:(NSString *)field key:(NSString *)key;
- (nullable id)snapshotValueForField:(NSString *)field key:(NSString *)key;
- (BOOL)hasSnapshotKey:(NSString *)key;

- (nullable NSString *)originalForKey:(NSString *)key;
- (void)markDeletedKey:(NSString *)key;
- (BOOL)isDeletedKey:(NSString *)key;

/// Every version oldest first (original first, current last); empty when none.
- (NSArray<MSGPEditEntry *> *)versionsForKey:(NSString *)key;

@end

NS_ASSUME_NONNULL_END
