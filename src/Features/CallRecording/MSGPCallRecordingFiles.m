#import "MSGPCallRecordingFiles.h"

#import "MSGPResources.h"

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
