// The capture engine. Taps the app's own voice-processing audio unit through a
// fishhook rebind of AudioOutputUnitStart/Stop and writes the output mix to a
// temporary m4a with ExtAudioFile, which the Files helper then files into the
// chosen folder. The call-screen hooks drive its call-active state; the record
// control reads isRecording and currentDuration.

#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>

NS_ASSUME_NONNULL_BEGIN

/// Posted on start and on stop, so the record control re-reads live.
extern NSNotificationName const MSGPCallRecordingStateDidChangeNotification;

/// Posted once the call's audio ends, so the record control tears itself down.
extern NSNotificationName const MSGPCallDidEndNotification;

@interface MSGPCallRecorder : NSObject

@property (class, readonly) MSGPCallRecorder *shared;

/// YES between the call screen appearing and the call's audio ending.
@property (nonatomic, readonly) BOOL callActive;

@property (nonatomic, readonly, getter=isRecording) BOOL recording;

/// YES while a running recording is paused (frames are not written).
@property (nonatomic, readonly, getter=isPaused) BOOL paused;

/// Recorded seconds so far, not counting paused spans; 0 when idle.
@property (nonatomic, readonly) NSTimeInterval currentDuration;

/// Rebinds the AudioToolbox entry points once; safe to call repeatedly.
- (void)installAudioHooksIfNeeded;

/// The current call's display name, read when a recording starts; nil falls back
/// to a generic file name.
@property (nonatomic, copy, nullable) NSString * _Nullable (^nameProvider)(void);

/// The call screen appeared. Starts capture itself when auto-record is on.
- (void)callDidBecomeActive;

/// The call screen went away. Finalizes any recording in progress.
- (void)callDidEnd;

- (void)startRecording;
- (void)stopRecording;
- (void)toggleRecording;
- (void)togglePause;

/// Feeds one decoded remote-video frame into the running recording, muxed with the
/// audio at the end. @c source locks the recording onto one feed. Render-thread safe.
- (void)appendVideoPixelBuffer:(CVPixelBufferRef)pixelBuffer fromSource:(void *)source;

@end

NS_ASSUME_NONNULL_END
