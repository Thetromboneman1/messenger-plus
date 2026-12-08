// Where recordings land. The user picks a folder once in Settings; a
// security-scoped bookmark to it is kept, and each finished recording is copied
// there. With no folder set, or if the folder has gone, the recording is kept
// in the app container instead, so one is never lost.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// Presents the folder picker from @c presenter and stores a bookmark to the
/// chosen folder. @c completion runs on the main queue with the folder, or with
/// nil and nil when the user cancels, or nil and an error when it could not be
/// bookmarked. The picker is only ever raised from Settings, never during a call.
void MSGPFilesRequestDestination(UIViewController *presenter,
                                 void (^_Nullable completion)(NSURL *_Nullable folder,
                                                              NSError *_Nullable error));

/// Copies @c sourceURL into the chosen folder at @c subpath (e.g.
/// @c "Recordings/audio/Call ....m4a"), falling back to the app container when no
/// folder is set or it cannot be reached. @c completion runs on an arbitrary
/// queue with the saved URL, or with nil and an error only when even the
/// fallback failed. Collisions are resolved by numbering, so nothing overwrites.
void MSGPFilesSave(NSURL *sourceURL, NSString *subpath,
                   void (^_Nullable completion)(NSURL *_Nullable saved,
                                                NSError *_Nullable error));

/// The chosen folder's display name, or nil when none is set or it has gone.
NSString *_Nullable MSGPFilesDestinationName(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
