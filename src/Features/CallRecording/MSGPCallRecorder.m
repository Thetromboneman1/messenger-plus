#import "MSGPCallRecorder.h"

#import "MSGPCallRecordingFiles.h"
#import "MSGPCallVideoWriter.h"
#import "MSGPlus.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <os/lock.h>
#import <stdatomic.h>

#import "../../Core/fishhook/fishhook.h"

NSNotificationName const MSGPCallRecordingStateDidChangeNotification =
    @"MSGPlusCallRecordingStateDidChangeNotification";
NSNotificationName const MSGPCallDidEndNotification =
    @"MSGPlusCallDidEndNotification";

// The host renders call audio through a voice-processing audio unit. We learn
// that unit's handle by rebinding AudioOutputUnitStart/Stop, then read its
// output with a render-notify callback. The output element carries the audio
// the user hears (the far side).
//
// shortcut: this records the output mix. Writing the near-end mic as a second
// channel and mixing it needs tuning against a live call's audio graph, so that
// is a device-calibration follow-up; here one element is captured cleanly.

static OSStatus (*gOrigAudioOutputUnitStart)(AudioUnit);
static OSStatus (*gOrigAudioOutputUnitStop)(AudioUnit);

static os_unfair_lock gFileLock = OS_UNFAIR_LOCK_INIT;  // guards gFile open/close vs. writes
static ExtAudioFileRef gFile;
// The currently running call unit, cleared the moment it stops. Only ever holds
// a live unit, so AudioUnitGetProperty on it cannot land on a freed pointer.
static AudioUnit _Atomic gActiveUnit;
// The unit a render notify is already attached to: compared, never dereferenced,
// so a stale value is harmless. Prevents a second notify on the same unit.
static AudioUnit _Atomic gNotifyUnit;
static bool _Atomic gCapturing;
static bool _Atomic gPaused;
// The render view the current recording took its video from. Only ever compared,
// never dereferenced, so a stale value is harmless: it locks the recording onto
// one feed in a group call.
static _Atomic(void *) gVideoSource;
static const AudioUnitElement kOutputElement = 0;

@interface MSGPCallRecorder ()
@property (nonatomic) BOOL callActive;
@property (nonatomic) BOOL wantRecording;   // asked to record, waiting for the unit if need be
@property (nonatomic, copy, nullable) NSURL *currentURL;       // the temp audio file being written
@property (nonatomic, copy, nullable) NSString *currentSubpath; // where the audio-only save is filed
@property (nonatomic, copy, nullable) NSString *baseName;       // "{name}_{date}_{time}", no extension
@property (nonatomic, strong, nullable) MSGPCallVideoWriter *videoWriter;  // nil until a video frame arrives
@property (nonatomic, copy, nullable) NSURL *videoURL;          // the temp mp4 the writer fills
@property (nonatomic) CFAbsoluteTime startTime;                 // when the current unpaused span began
@property (nonatomic) NSTimeInterval accumulated;              // seconds banked before the current span
@end

// Combines the captured audio m4a and video mp4 into one mp4, without re-encoding
// (passthrough). Runs off the main thread via the export session's own queue.
static void MSGPMuxAudioVideo(NSURL *_Nullable audioURL, NSURL *videoURL, NSURL *outURL,
                              void (^done)(NSURL *_Nullable muxed, NSError *_Nullable error)) {
    AVURLAsset *vAsset = [AVURLAsset URLAssetWithURL:videoURL options:nil];
    AVAssetTrack *vTrack = [vAsset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    if (!vTrack) { done(nil, [NSError errorWithDomain:@"MSGPCallRec" code:1 userInfo:nil]); return; }

    AVMutableComposition *comp = [AVMutableComposition composition];
    AVMutableCompositionTrack *cv = [comp addMutableTrackWithMediaType:AVMediaTypeVideo
                                     preferredTrackID:kCMPersistentTrackID_Invalid];
    [cv insertTimeRange:CMTimeRangeMake(kCMTimeZero, vAsset.duration) ofTrack:vTrack atTime:kCMTimeZero error:nil];

    AVURLAsset *aAsset = audioURL ? [AVURLAsset URLAssetWithURL:audioURL options:nil] : nil;
    AVAssetTrack *aTrack = [aAsset tracksWithMediaType:AVMediaTypeAudio].firstObject;
    if (aTrack) {
        AVMutableCompositionTrack *ca = [comp addMutableTrackWithMediaType:AVMediaTypeAudio
                                         preferredTrackID:kCMPersistentTrackID_Invalid];
        // Clamp audio to the picture's length so it never tails past the video.
        CMTime dur = CMTimeMinimum(aAsset.duration, vAsset.duration);
        [ca insertTimeRange:CMTimeRangeMake(kCMTimeZero, dur) ofTrack:aTrack atTime:kCMTimeZero error:nil];
    }

    AVAssetExportSession *ex = [[AVAssetExportSession alloc] initWithAsset:comp
                                presetName:AVAssetExportPresetPassthrough];
    ex.outputURL = outURL;
    ex.outputFileType = AVFileTypeMPEG4;
    [ex exportAsynchronouslyWithCompletionHandler:^{
        if (ex.status == AVAssetExportSessionStatusCompleted) done(outURL, nil);
        else done(nil, ex.error);
    }];
}

@implementation MSGPCallRecorder

+ (MSGPCallRecorder *)shared {
    static MSGPCallRecorder *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[self alloc] init]; });
    return shared;
}

#pragma mark - The render notify

static OSStatus MSGPRenderNotify(void *refCon, AudioUnitRenderActionFlags *flags,
                                 const AudioTimeStamp *ts, UInt32 bus, UInt32 frames,
                                 AudioBufferList *data) {
    if (!(*flags & kAudioUnitRenderAction_PostRender)) return noErr;
    if (bus != kOutputElement || !data || data->mNumberBuffers == 0) return noErr;
    if (!atomic_load_explicit(&gCapturing, memory_order_acquire)) return noErr;
    if (atomic_load_explicit(&gPaused, memory_order_acquire)) return noErr;
    if (frames == 0) return noErr;

    // On some hardware the output element's post-render buffer list arrives with
    // no backing memory (the HAL pulls it elsewhere); handing that to ExtAudioFile
    // dereferences NULL and takes the app down. Skip any such buffer.
    for (UInt32 i = 0; i < data->mNumberBuffers; i++) {
        if (!data->mBuffers[i].mData || data->mBuffers[i].mDataByteSize == 0) return noErr;
    }

    // trylock, never block the audio thread: a stop in progress holds the lock
    // while it disposes the file, and dropping a buffer beats a stall.
    if (os_unfair_lock_trylock(&gFileLock)) {
        if (gFile) ExtAudioFileWriteAsync(gFile, frames, data);
        os_unfair_lock_unlock(&gFileLock);
    }
    return noErr;
}

#pragma mark - The rebound entry points

static OSStatus MSGPAudioOutputUnitStart(AudioUnit unit) {
    OSStatus err = gOrigAudioOutputUnitStart(unit);
    MSGP_GUARD(@"callrec", {
        [MSGPCallRecorder.shared audioUnitDidStart:unit];
    });
    return err;
}

static OSStatus MSGPAudioOutputUnitStop(AudioUnit unit) {
    // The call screen outlives the call (it shows post-call survey and rating),
    // so its viewDidDisappear never marks the end. The call's own audio unit
    // stopping is the reliable end signal: drop the handle so no later record tap
    // queries a torn-down unit, and end the recording.
    // shortcut: a mid-call stop/restart of this unit (a rare interruption) would
    // end the recording early; revisit if interruptions prove common.
    BOOL wasCallUnit = (unit == atomic_load(&gActiveUnit));
    if (wasCallUnit) atomic_store(&gActiveUnit, NULL);
    OSStatus err = gOrigAudioOutputUnitStop(unit);
    if (wasCallUnit) {
        MSGP_GUARD(@"callrec", {
            dispatch_async(dispatch_get_main_queue(), ^{
                [MSGPCallRecorder.shared callDidEnd];
            });
        });
    }
    return err;
}

- (void)installAudioHooksIfNeeded {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        struct rebinding binds[] = {
            {"AudioOutputUnitStart", (void *)MSGPAudioOutputUnitStart, (void **)&gOrigAudioOutputUnitStart},
            {"AudioOutputUnitStop",  (void *)MSGPAudioOutputUnitStop,  (void **)&gOrigAudioOutputUnitStop},
        };
        rebind_symbols(binds, sizeof(binds) / sizeof(binds[0]));
    });
}

#pragma mark - Call lifecycle, from the screen hooks

- (void)callDidBecomeActive {
    self.callActive = YES;
    if (MSGPEnabled(MSGPKeyCallRecAuto)) [self startRecording];
}

- (void)callDidEnd {
    self.callActive = NO;
    if (self.isRecording) [self stopRecording];
    atomic_store(&gActiveUnit, NULL);
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:MSGPCallDidEndNotification object:self];
    });
}

// The call's own voice-processing IO unit, which is the only one we tap. Checked
// so a call answered from the locked CallKit screen, whose unit starts before the
// in-app call screen ever appears, is still latched and can be recorded on unlock.
static BOOL MSGPIsVoiceUnit(AudioUnit unit) {
    AudioComponent comp = AudioComponentInstanceGetComponent(unit);
    AudioComponentDescription desc = {0};
    if (!comp || AudioComponentGetDescription(comp, &desc) != noErr) return NO;
    return desc.componentType == kAudioUnitType_Output &&
           desc.componentSubType == kAudioUnitSubType_VoiceProcessingIO;
}

- (void)audioUnitDidStart:(AudioUnit)unit {
    if (unit == NULL || !MSGPIsVoiceUnit(unit)) return;
    if (atomic_load(&gActiveUnit) == NULL) atomic_store(&gActiveUnit, unit);
    if (self.wantRecording && !atomic_load(&gCapturing)) [self beginCaptureOnUnit:unit];
}

#pragma mark - Start / stop

- (BOOL)isRecording { return atomic_load(&gCapturing); }
- (BOOL)isPaused { return atomic_load(&gPaused); }

- (NSTimeInterval)currentDuration {
    if (!self.isRecording) return 0;
    return self.accumulated + (self.isPaused ? 0 : CFAbsoluteTimeGetCurrent() - self.startTime);
}

- (void)toggleRecording {
    if (self.isRecording) [self stopRecording]; else [self startRecording];
}

- (void)togglePause {
    if (!self.isRecording) return;
    if (self.isPaused) {
        self.startTime = CFAbsoluteTimeGetCurrent();
        atomic_store(&gPaused, false);
    } else {
        self.accumulated += CFAbsoluteTimeGetCurrent() - self.startTime;
        atomic_store(&gPaused, true);
    }
}

- (void)appendVideoPixelBuffer:(CVPixelBufferRef)pixelBuffer fromSource:(void *)source {
    if (!pixelBuffer || !atomic_load(&gCapturing) || atomic_load(&gPaused)) return;

    // Lock onto the first feed we see; ignore any other render view's frames.
    void *locked = atomic_load(&gVideoSource);
    if (locked == NULL) { atomic_store(&gVideoSource, source); locked = source; }
    if (source != locked) return;

    MSGPCallVideoWriter *writer = self.videoWriter;
    if (!writer) {
        @synchronized (self) {
            if (!self.videoWriter && self.baseName) {
                NSString *name = [self.baseName stringByAppendingPathExtension:@"mp4"];
                NSURL *vurl = [NSURL fileURLWithPath:
                    [NSTemporaryDirectory() stringByAppendingPathComponent:name]];
                [NSFileManager.defaultManager removeItemAtURL:vurl error:nil];
                self.videoWriter = [[MSGPCallVideoWriter alloc] initWithURL:vurl];
                self.videoURL = vurl;
            }
            writer = self.videoWriter;
        }
    }
    [writer appendPixelBuffer:pixelBuffer atSeconds:self.currentDuration];
}

- (void)startRecording {
    if (!MSGPEnabled(MSGPKeyCallRecEnabled) || self.isRecording) return;
    self.wantRecording = YES;
    AudioUnit unit = atomic_load(&gActiveUnit);
    if (unit) [self beginCaptureOnUnit:unit];
    // Otherwise capture begins when the call's audio unit starts.
}

- (void)beginCaptureOnUnit:(AudioUnit)unit {
    if (unit == NULL) return;   // never query a handle we do not have

    AudioStreamBasicDescription client = {0};
    UInt32 size = sizeof(client);
    OSStatus err = AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat,
                                        kAudioUnitScope_Output, kOutputElement, &client, &size);
    if (err != noErr || client.mSampleRate <= 0) {
        MSGPDiagFail(@"callrec", @"could not read the call's audio format: %d", (int)err);
        return;
    }

    // {chat name}_{dd-MM-yyyy}_{HH-mm-ss}, no spaces. The name is read now so it
    // reflects whoever the call settled on; audio keeps .m4a, a video call becomes
    // {base}.mp4 once frames arrive. A fresh recording starts with no video yet.
    NSString *who = self.nameProvider ? [self sanitizedName:self.nameProvider()] : @"Call";
    self.baseName = [NSString stringWithFormat:@"%@_%@", who, [self timestamp]];
    self.videoWriter = nil;
    self.videoURL = nil;
    atomic_store(&gVideoSource, NULL);
    NSString *name = [self.baseName stringByAppendingPathExtension:@"m4a"];
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
    self.currentSubpath = [@"Recordings/audio" stringByAppendingPathComponent:name];
    AudioStreamBasicDescription file = {0};
    file.mSampleRate = client.mSampleRate;
    file.mFormatID = kAudioFormatMPEG4AAC;
    file.mChannelsPerFrame = client.mChannelsPerFrame ?: 1;
    file.mFramesPerPacket = 1024;

    ExtAudioFileRef handle = NULL;
    err = ExtAudioFileCreateWithURL((__bridge CFURLRef)url, kAudioFileM4AType, &file, NULL,
                                    kAudioFileFlags_EraseFile, &handle);
    if (err != noErr || !handle) {
        MSGPDiagFail(@"callrec", @"ExtAudioFileCreateWithURL failed: %d", (int)err);
        return;
    }
    err = ExtAudioFileSetProperty(handle, kExtAudioFileProperty_ClientDataFormat,
                                  sizeof(client), &client);
    if (err != noErr) {
        MSGPDiagFail(@"callrec", @"client format failed: %d", (int)err);
        ExtAudioFileDispose(handle);
        return;
    }
    ExtAudioFileWriteAsync(handle, 0, NULL);   // primes the async writer off the render thread

    // Attach the notify once per unit; it is never removed (removal would touch a
    // unit that may already be torn down), and it is inert while not capturing.
    if (atomic_load(&gNotifyUnit) != unit) {
        AudioUnitAddRenderNotify(unit, MSGPRenderNotify, NULL);
        atomic_store(&gNotifyUnit, unit);
    }

    os_unfair_lock_lock(&gFileLock);
    gFile = handle;
    os_unfair_lock_unlock(&gFileLock);

    self.currentURL = url;
    self.startTime = CFAbsoluteTimeGetCurrent();
    self.accumulated = 0;
    atomic_store(&gPaused, false);
    atomic_store_explicit(&gCapturing, true, memory_order_release);
    [self postStateChange];
    MSGPDiag(@"callrec", @"started recording -> %@", url.lastPathComponent);
}

- (void)stopRecording {
    if (!atomic_load(&gCapturing)) { self.wantRecording = NO; return; }

    NSTimeInterval duration = self.currentDuration;   // before the flags reset below
    atomic_store_explicit(&gCapturing, false, memory_order_release);
    atomic_store(&gPaused, false);
    self.wantRecording = NO;

    os_unfair_lock_lock(&gFileLock);
    ExtAudioFileRef handle = gFile;
    gFile = NULL;
    os_unfair_lock_unlock(&gFileLock);
    if (handle) ExtAudioFileDispose(handle);   // flushes and closes the m4a in place

    NSURL *audioTemp = self.currentURL;
    NSString *audioSubpath = self.currentSubpath;
    MSGPCallVideoWriter *video = self.videoWriter;
    NSURL *videoTemp = self.videoURL;
    NSString *base = self.baseName;
    self.currentURL = nil;
    self.currentSubpath = nil;
    self.videoWriter = nil;
    self.videoURL = nil;
    self.baseName = nil;
    atomic_store(&gVideoSource, NULL);
    [self postStateChange];

    // A video call that saw frames: mux the picture with the audio into one mp4.
    if (video.hasFrames && videoTemp && base) {
        [self finishVideo:video videoTemp:videoTemp audioTemp:audioTemp
                     base:base duration:duration];
        return;
    }

    // Audio-only (voice call, or no frames arrived): save the m4a as before. Hand
    // the finished temp to the save helper, then drop it once it has landed.
    if (audioTemp && audioSubpath) {
        MSGPFilesSave(audioTemp, audioSubpath, ^(NSURL *saved, NSError *error) {
            [NSFileManager.defaultManager removeItemAtURL:audioTemp error:nil];
            if (saved) MSGPDiag(@"callrec", @"saved %@ (%.1fs)", saved.lastPathComponent, duration);
            else MSGPDiagFail(@"callrec", @"save failed: %@", error.localizedDescription);
        });
    }
}

// Finalize the video mp4, mux it with the audio, and save the clip to Photos in
// the "Messenger Plus" album (like a camera recording). If Photos is refused or
// fails, a copy is kept in the container so a recording is never lost. All temps
// are dropped once the save lands.
- (void)finishVideo:(MSGPCallVideoWriter *)video videoTemp:(NSURL *)videoTemp
          audioTemp:(nullable NSURL *)audioTemp base:(NSString *)base
           duration:(NSTimeInterval)duration {
    NSString *name = [base stringByAppendingPathExtension:@"mp4"];
    NSString *subpath = [@"Recordings/video" stringByAppendingPathComponent:name];
    NSURL *outURL = [NSURL fileURLWithPath:
        [NSTemporaryDirectory() stringByAppendingPathComponent:[@"mux_" stringByAppendingString:name]]];

    void (^dropTemps)(void) = ^{
        [NSFileManager.defaultManager removeItemAtURL:videoTemp error:nil];
        [NSFileManager.defaultManager removeItemAtURL:outURL error:nil];
        if (audioTemp) [NSFileManager.defaultManager removeItemAtURL:audioTemp error:nil];
    };

    [video finishWithHandler:^(BOOL ok) {
        if (!ok) { MSGPDiagFail(@"callrec", @"video finish failed"); dropTemps(); return; }

        [NSFileManager.defaultManager removeItemAtURL:outURL error:nil];
        MSGPMuxAudioVideo(audioTemp, videoTemp, outURL, ^(NSURL *muxed, NSError *error) {
            if (!muxed) MSGPDiagFail(@"callrec", @"mux failed: %@", error.localizedDescription);
            NSURL *final = muxed ?: videoTemp;   // at worst, the picture without audio

            MSGPPhotosSaveVideo(final, @"Messenger Plus", ^(BOOL saved, NSError *perr) {
                if (saved) {
                    MSGPDiag(@"callrec", @"saved to Photos: Messenger Plus (%.1fs)", duration);
                    dropTemps();
                } else {
                    MSGPDiagFail(@"callrec", @"Photos save failed: %@; keeping a local copy",
                                 perr.localizedDescription);
                    MSGPFilesSave(final, subpath, ^(NSURL *s, NSError *e) { dropTemps(); });
                }
            });
        });
    }];
}

#pragma mark - Naming

- (NSString *)timestamp {
    static NSDateFormatter *stamp;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        stamp = [[NSDateFormatter alloc] init];
        // POSIX locale so a fixed format is never reshaped by the device's
        // 12-hour clock or region (which was injecting " PM" into the name).
        stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        stamp.dateFormat = @"dd-MM-yyyy_HH-mm-ss";
    });
    return [stamp stringFromDate:NSDate.date];
}

// A filename-safe chat name: no spaces, none of the reserved path characters,
// capped so one long group title cannot run the filename away. Falls back to a
// generic name when there is nothing usable.
- (NSString *)sanitizedName:(nullable NSString *)name {
    NSCharacterSet *reserved = [NSCharacterSet characterSetWithCharactersInString:@"/\\:*?\"<>|"];
    NSString *s = [[name componentsSeparatedByCharactersInSet:reserved] componentsJoinedByString:@""];
    s = [[s componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
         componentsJoinedByString:@""];
    if (s.length == 0) return @"Call";
    return s.length > 40 ? [s substringToIndex:40] : s;
}

- (void)postStateChange {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:MSGPCallRecordingStateDidChangeNotification object:self];
    });
}

@end
