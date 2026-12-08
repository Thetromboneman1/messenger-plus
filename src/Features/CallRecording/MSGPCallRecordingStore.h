// On-disk library of recorded calls: the files, their metadata sidecar, and the
// storage cap that evicts the oldest unpinned recordings.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One recorded call. Immutable snapshot; the store is the source of truth.
@interface MSGPCallRecordingItem : NSObject
@property (nonatomic, copy, readonly) NSString *fileName;
@property (nonatomic, copy, readonly) NSURL *fileURL;
@property (nonatomic, copy, readonly) NSString *displayName;
@property (nonatomic, copy, readonly) NSDate *date;
@property (nonatomic, readonly) NSTimeInterval duration;
@property (nonatomic, readonly) unsigned long long sizeBytes;
@property (nonatomic, copy, readonly, nullable) NSString *peerName;
@property (nonatomic, readonly) BOOL pinned;
@end

@interface MSGPCallRecordingStore : NSObject

@property (class, readonly) MSGPCallRecordingStore *shared;

/// Created on first access. New recordings are written here.
@property (nonatomic, readonly) NSURL *recordingsDirectory;

/// Pinned first, then newest first.
- (NSArray<MSGPCallRecordingItem *> *)allRecordings;

- (unsigned long long)totalBytes;

/// Records a just-finished file's metadata, then enforces the storage cap.
- (void)registerFinishedRecordingAtURL:(NSURL *)url
                              duration:(NSTimeInterval)duration
                              peerName:(nullable NSString *)peerName;

- (void)renameRecording:(MSGPCallRecordingItem *)item to:(NSString *)name;
- (void)setPinned:(BOOL)pinned forRecording:(MSGPCallRecordingItem *)item;
- (void)deleteRecording:(MSGPCallRecordingItem *)item;

/// Deletes the oldest unpinned recordings until the library is under the cap.
- (void)enforceStorageCap;

@end

NS_ASSUME_NONNULL_END
