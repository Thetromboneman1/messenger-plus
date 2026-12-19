// Where recordings land: always the app container, under
// Library/Application Support/MessengerPlus/Recordings/<kind>. The library
// screen lists them and offers a Save to Files export; nothing here asks for a
// folder or a permission.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// The container folder for one kind ("audio", "video"), created on demand.
NSURL *_Nullable MSGPRecordingsFolder(NSString *kind);

/// Saves a video file into the Photos library, in the named album (created if it
/// does not exist), using full access. @c completion runs on the main queue;
/// @c ok is NO if access was refused or the save failed.
void MSGPPhotosSaveVideo(NSURL *fileURL, NSString *albumName,
                         void (^_Nullable completion)(BOOL ok, NSError *_Nullable error));

/// YES when the app has read-write Photos access (so the album can be made and
/// written). The permission row reads this to show its state.
BOOL MSGPPhotosAccessGranted(void);

/// Copies @c sourceURL into the container at @c subpath (e.g.
/// @c "Recordings/audio/Call ....m4a"), numbering around any name collision.
/// @c completion runs on an arbitrary queue with the saved URL, or nil and an
/// error on failure.
void MSGPFilesSave(NSURL *sourceURL, NSString *subpath,
                   void (^_Nullable completion)(NSURL *_Nullable saved,
                                                NSError *_Nullable error));

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
