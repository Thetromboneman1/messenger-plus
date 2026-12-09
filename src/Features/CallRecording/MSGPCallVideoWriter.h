// A video-only H.264 writer for call recording. Frames are the remote party's
// decoded picture, grabbed from the render view's pixel buffer; the recorder
// drives it, then muxes its mp4 with the separately captured audio m4a at the
// end of the call. Everything here runs on one private serial queue, so it is
// safe to feed from the video render thread.

#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>

NS_ASSUME_NONNULL_BEGIN

@interface MSGPCallVideoWriter : NSObject

- (instancetype)initWithURL:(NSURL *)url;

/// Appends one frame. The writer starts itself on the first frame, locking the
/// video size to that frame. @c seconds is the recording's unpaused elapsed time,
/// so the track lines up with the audio (which also drops paused spans). The
/// pixel buffer is retained for the duration of the append.
- (void)appendPixelBuffer:(CVPixelBufferRef)pixelBuffer atSeconds:(NSTimeInterval)seconds;

/// YES once at least one frame has been written.
@property (nonatomic, readonly) BOOL hasFrames;

/// Finalizes the mp4. @c handler runs on an arbitrary queue; @c ok is NO if the
/// writer never started or failed to finish.
- (void)finishWithHandler:(void (^)(BOOL ok))handler;

@end

NS_ASSUME_NONNULL_END
