#import "MSGPCallRecordingFiles.h"

#import "MSGPResources.h"

#import <Photos/Photos.h>

static NSString *const kErrorDomain = @"com.shajon.msgplus.callrec";

static NSError *MSGPFilesError(void) {
    NSString *message = MSGPL(@"callrec.save.failed");
    return [NSError errorWithDomain:kErrorDomain code:1
                           userInfo:@{ NSLocalizedDescriptionKey : message ?: @"callrec.save.failed" }];
}

static NSURL *MSGPFilesContainer(void) {
    NSURL *support = [NSFileManager.defaultManager
        URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
      appropriateForURL:nil create:YES error:nil];
    return [support URLByAppendingPathComponent:@"MessengerPlus" isDirectory:YES];
}

NSURL *MSGPRecordingsFolder(NSString *kind) {
    NSURL *dir = [[MSGPFilesContainer() URLByAppendingPathComponent:@"Recordings" isDirectory:YES]
        URLByAppendingPathComponent:kind isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:dir
                                withIntermediateDirectories:YES attributes:nil error:nil]) {
        return nil;
    }
    return dir;
}

static NSURL *MSGPFilesUniqueURL(NSURL *dest) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:dest.path]) return dest;
    NSURL *parent = dest.URLByDeletingLastPathComponent;
    NSString *base = dest.lastPathComponent.stringByDeletingPathExtension;
    NSString *ext = dest.pathExtension;
    for (int i = 1; i < 10000; i++) {
        NSURL *candidate = [parent URLByAppendingPathComponent:
            [NSString stringWithFormat:@"%@ (%d).%@", base, i, ext]];
        if (![fm fileExistsAtPath:candidate.path]) return candidate;
    }
    return nil;
}

void MSGPFilesSave(NSURL *sourceURL, NSString *subpath,
                   void (^completion)(NSURL *, NSError *)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *dest = [MSGPFilesContainer() URLByAppendingPathComponent:subpath];
        NSURL *saved = nil;
        if ([fm createDirectoryAtURL:dest.URLByDeletingLastPathComponent
         withIntermediateDirectories:YES attributes:nil error:nil]) {
            dest = MSGPFilesUniqueURL(dest);
            if (dest && [fm copyItemAtURL:sourceURL toURL:dest error:nil]) saved = dest;
        }
        if (completion) completion(saved, saved ? nil : MSGPFilesError());
    });
}

#pragma mark - Photos

BOOL MSGPPhotosAccessGranted(void) {
    PHAuthorizationStatus status = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
    return status == PHAuthorizationStatusAuthorized || status == PHAuthorizationStatusLimited;
}

static PHAssetCollection *MSGPPhotosAlbum(NSString *name) {
    PHFetchOptions *opts = [[PHFetchOptions alloc] init];
    opts.predicate = [NSPredicate predicateWithFormat:@"title = %@", name];
    return [PHAssetCollection fetchAssetCollectionsWithType:PHAssetCollectionTypeAlbum
                                                    subtype:PHAssetCollectionSubtypeAny
                                                    options:opts].firstObject;
}

static void MSGPPhotosAddVideo(NSURL *fileURL, PHAssetCollection *album,
                               void (^completion)(BOOL, NSError *)) {
    [PHPhotoLibrary.sharedPhotoLibrary performChanges:^{
        PHAssetChangeRequest *asset =
            [PHAssetChangeRequest creationRequestForAssetFromVideoAtFileURL:fileURL];
        if (album) {
            [[PHAssetCollectionChangeRequest changeRequestForAssetCollection:album]
                addAssets:@[asset.placeholderForCreatedAsset]];
        }
    } completionHandler:^(BOOL success, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(success, error); });
    }];
}

void MSGPPhotosSaveVideo(NSURL *fileURL, NSString *albumName,
                         void (^completion)(BOOL, NSError *)) {
    void (^save)(void) = ^{
        PHAssetCollection *album = MSGPPhotosAlbum(albumName);
        if (album) { MSGPPhotosAddVideo(fileURL, album, completion); return; }
        // No album yet: create it, then add into it (or into the library alone if
        // the lookup of the just-created album somehow fails).
        __block NSString *localId = nil;
        [PHPhotoLibrary.sharedPhotoLibrary performChanges:^{
            localId = [PHAssetCollectionChangeRequest creationRequestForAssetCollectionWithTitle:albumName]
                .placeholderForCreatedAssetCollection.localIdentifier;
        } completionHandler:^(BOOL created, NSError *error) {
            PHAssetCollection *made = (created && localId)
                ? [PHAssetCollection fetchAssetCollectionsWithLocalIdentifiers:@[localId] options:nil].firstObject
                : nil;
            MSGPPhotosAddVideo(fileURL, made, completion);
        }];
    };

    // Full (read-write) access: a clean single "Messenger Plus" album needs to
    // find and add to an existing collection, which add-only cannot do.
    PHAuthorizationStatus status = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
    if (status == PHAuthorizationStatusAuthorized || status == PHAuthorizationStatusLimited) {
        save();
        return;
    }
    [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite
                                               handler:^(PHAuthorizationStatus granted) {
        if (granted == PHAuthorizationStatusAuthorized || granted == PHAuthorizationStatusLimited) {
            save();
        } else if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, [NSError errorWithDomain:kErrorDomain code:2
                    userInfo:@{ NSLocalizedDescriptionKey : @"Photos access was not granted" }]);
            });
        }
    }];
}
