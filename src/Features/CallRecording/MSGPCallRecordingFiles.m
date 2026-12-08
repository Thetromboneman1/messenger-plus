#import "MSGPCallRecordingFiles.h"

#import "MSGPlus.h"
#import "MSGPPrefs.h"
#import "MSGPResources.h"
#import "MSGPTrace.h"

#import <objc/runtime.h>

static NSString *const kErrorDomain = @"com.shajon.msgplus.callrec";
static const void *kDelegateKey = &kDelegateKey;

static NSError *MSGPFilesError(void) {
    NSString *message = MSGPL(@"callrec.save.failed");
    return [NSError errorWithDomain:kErrorDomain code:1
                           userInfo:@{ NSLocalizedDescriptionKey : message ?: @"callrec.save.failed" }];
}

#pragma mark - The chosen folder

// Resolves the stored bookmark, begins access (the caller must end it), and
// refreshes the bookmark when iOS reports it stale.
static NSURL *MSGPFilesResolveFolder(BOOL *started) {
    *started = NO;
    NSData *bookmark = [MSGPPrefs.shared dataForKey:MSGPKeyCallRecBookmark];
    if (!bookmark) return nil;

    BOOL stale = NO;
    NSURL *url = [NSURL URLByResolvingBookmarkData:bookmark
                                          options:NSURLBookmarkResolutionWithoutUI
                                    relativeToURL:nil
                              bookmarkDataIsStale:&stale
                                            error:nil];
    if (!url) return nil;
    *started = [url startAccessingSecurityScopedResource];
    if (stale) {
        NSData *fresh = [url bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil
                                       relativeToURL:nil error:nil];
        if (fresh) [MSGPPrefs.shared setData:fresh forKey:MSGPKeyCallRecBookmark];
    }
    return url;
}

NSString *MSGPFilesDestinationName(void) {
    NSData *bookmark = [MSGPPrefs.shared dataForKey:MSGPKeyCallRecBookmark];
    if (!bookmark) return nil;
    BOOL stale = NO;
    NSURL *url = [NSURL URLByResolvingBookmarkData:bookmark
                                          options:NSURLBookmarkResolutionWithoutUI
                                    relativeToURL:nil
                              bookmarkDataIsStale:&stale
                                            error:nil];
    return url.lastPathComponent;   // the name needs no scoped access
}

static NSURL *MSGPFilesContainerFolder(void) {
    NSURL *support = [NSFileManager.defaultManager
        URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
      appropriateForURL:nil create:YES error:nil];
    return [support URLByAppendingPathComponent:@"MessengerPlus" isDirectory:YES];
}

#pragma mark - Copying

static NSURL *MSGPFilesUniqueURL(NSURL *dest) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:dest.path]) return dest;
    NSURL *parent = dest.URLByDeletingLastPathComponent;
    NSString *base = dest.lastPathComponent.stringByDeletingPathExtension;
    NSString *ext = dest.pathExtension;
    for (int i = 1; i < 10000; i++) {
        NSString *name = [NSString stringWithFormat:@"%@ (%d).%@", base, i, ext];
        NSURL *candidate = [parent URLByAppendingPathComponent:name];
        if (![fm fileExistsAtPath:candidate.path]) return candidate;
    }
    return nil;
}

static NSURL *MSGPFilesCopyInto(NSURL *base, NSURL *source, NSString *subpath) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *dest = [base URLByAppendingPathComponent:subpath];
    if (![fm createDirectoryAtURL:dest.URLByDeletingLastPathComponent
      withIntermediateDirectories:YES attributes:nil error:nil]) {
        return nil;
    }
    dest = MSGPFilesUniqueURL(dest);
    if (!dest) return nil;
    return [fm copyItemAtURL:source toURL:dest error:nil] ? dest : nil;
}

void MSGPFilesSave(NSURL *sourceURL, NSString *subpath,
                   void (^completion)(NSURL *, NSError *)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSURL *saved = nil;

        BOOL started = NO;
        NSURL *folder = MSGPFilesResolveFolder(&started);
        if (folder) {
            saved = MSGPFilesCopyInto(folder, sourceURL, subpath);
            if (started) [folder stopAccessingSecurityScopedResource];
        }
        // No folder, or the copy into it failed: keep the recording in the app
        // container rather than lose it.
        if (!saved) saved = MSGPFilesCopyInto(MSGPFilesContainerFolder(), sourceURL, subpath);

        if (completion) completion(saved, saved ? nil : MSGPFilesError());
    });
}

#pragma mark - The folder picker

@interface MSGPFilesPickerDelegate : NSObject <UIDocumentPickerDelegate>
@property (nonatomic, copy) void (^completion)(NSURL *, NSError *);
@end

@implementation MSGPFilesPickerDelegate

- (void)finishWithFolder:(NSURL *)folder error:(NSError *)error picker:(UIViewController *)picker {
    void (^block)(NSURL *, NSError *) = self.completion;
    self.completion = nil;
    objc_setAssociatedObject(picker, kDelegateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (block) block(folder, error);
}

- (void)documentPicker:(UIDocumentPickerViewController *)picker
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *folder = urls.firstObject;
    NSError *error = nil;
    if (folder) {
        BOOL access = [folder startAccessingSecurityScopedResource];
        NSData *bookmark = [folder bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil
                                             relativeToURL:nil error:&error];
        if (access) [folder stopAccessingSecurityScopedResource];
        if (bookmark) [MSGPPrefs.shared setData:bookmark forKey:MSGPKeyCallRecBookmark];
        else folder = nil;
    }
    [self finishWithFolder:folder error:(folder ? nil : MSGPFilesError()) picker:picker];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)picker {
    [self finishWithFolder:nil error:nil picker:picker];
}

@end

void MSGPFilesRequestDestination(UIViewController *presenter,
                                 void (^completion)(NSURL *, NSError *)) {
    if (!presenter) { if (completion) completion(nil, MSGPFilesError()); return; }

    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.folder"]
                                                              inMode:UIDocumentPickerModeOpen];
    picker.allowsMultipleSelection = NO;

    MSGPFilesPickerDelegate *delegate = [[MSGPFilesPickerDelegate alloc] init];
    delegate.completion = completion;
    picker.delegate = delegate;   // the picker's delegate is weak, so keep it alive
    objc_setAssociatedObject(picker, kDelegateKey, delegate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    [presenter presentViewController:picker animated:YES completion:nil];
}
