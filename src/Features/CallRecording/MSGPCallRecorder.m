#import "MSGPCallRecorder.h"

#import "MSGPCallRecordingStore.h"
#import "MSGPlus.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"

#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>
#import <os/lock.h>
#import <stdatomic.h>

#import "../../Core/fishhook/fishhook.h"

NSNotificationName const MSGPCallRecordingStateDidChangeNotification =
    @"MSGPlusCallRecordingStateDidChangeNotification";

// The host renders call audio through a voice-processing audio unit. We learn
// that unit's handle by rebinding AudioOutputUnitStart/Stop, then read its
// output with a render-notify callback. The output element carries the audio
// the user hears (the far side); the near-end mic is a second element.
//
// shortcut: this records the output mix (what plays on the call). Writing the
// near-end mic as a second channel and mixing it in needs tuning against a live
// call's real audio graph, so that is a device-calibration follow-up, not a
// guess made here. The structure below captures one element cleanly; the
// capture bus and channel layout are the only things that change when that
// calibration lands.

static OSStatus (*gOrigAudioOutputUnitStart)(AudioUnit);
static OSStatus (*gOrigAudioOutputUnitStop)(AudioUnit);

static os_unfair_lock gFileLock = OS_UNFAIR_LOCK_INIT;  // guards gFile open/close vs. writes
static ExtAudioFileRef gFile;
static AudioUnit _Atomic gActiveUnit;   // the call's audio unit, once seen
static bool _Atomic gCapturing;         // the render notify should write frames
static const AudioUnitElement kOutputElement = 0;

@interface MSGPCallRecorder ()
@property (nonatomic) BOOL callActive;
@property (nonatomic) BOOL wantRecording;   // asked to record, waiting for the unit if need be
@property (nonatomic, copy, nullable) NSString *peerName;
@property (nonatomic, copy, nullable) NSURL *currentURL;
@property (nonatomic) CFAbsoluteTime startTime;
@end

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
    if (bus != kOutputElement || !data) return noErr;
    if (!atomic_load_explicit(&gCapturing, memory_order_acquire)) return noErr;

    // trylock, never block the audio thread: a stop in progress holds the lock
    // while it disposes the file, and dropping a buffer is better than a stall.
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
    MSGP_GUARD(@"callrec", {
        if (unit == atomic_load(&gActiveUnit)) {
            [MSGPCallRecorder.shared performSelectorOnMainThread:@selector(stopForUnitTeardown)
                                                      withObject:nil waitUntilDone:NO];
        }
    });
    return gOrigAudioOutputUnitStop(unit);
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

- (void)callDidBecomeActiveWithPeerName:(NSString *)peerName {
    self.callActive = YES;
    self.peerName = peerName;
    if (MSGPEnabled(MSGPKeyCallRecAuto)) [self startRecording];
}

- (void)callDidEnd {
    self.callActive = NO;
    if (self.isRecording) [self stopRecording];
    atomic_store(&gActiveUnit, NULL);
    self.peerName = nil;
}

- (void)audioUnitDidStart:(AudioUnit)unit {
    if (!self.callActive) return;
    if (atomic_load(&gActiveUnit) == NULL) atomic_store(&gActiveUnit, unit);
    if (self.wantRecording && !atomic_load(&gCapturing)) [self beginCaptureOnUnit:unit];
}

// AudioOutputUnitStop fired for the unit we tap: finalize on the main thread.
- (void)stopForUnitTeardown {
    if (self.isRecording) [self stopRecording];
}

#pragma mark - Start / stop

- (BOOL)isRecording { return atomic_load(&gCapturing); }

- (NSTimeInterval)currentDuration {
    return self.isRecording ? (CFAbsoluteTimeGetCurrent() - self.startTime) : 0;
}

- (void)toggleRecording {
    if (self.isRecording) [self stopRecording]; else [self startRecording];
}

- (void)startRecording {
    if (!MSGPEnabled(MSGPKeyCallRecEnabled) || self.isRecording) return;
    self.wantRecording = YES;
    AudioUnit unit = atomic_load(&gActiveUnit);
    if (unit) [self beginCaptureOnUnit:unit];
    // Otherwise capture begins when the call's audio unit starts.
}

- (void)beginCaptureOnUnit:(AudioUnit)unit {
    AudioStreamBasicDescription client = {0};
    UInt32 size = sizeof(client);
    OSStatus err = AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat,
                                        kAudioUnitScope_Output, kOutputElement, &client, &size);
    if (err != noErr || client.mSampleRate <= 0) {
        MSGPDiagFail(@"callrec", @"could not read the call's audio format: %d", (int)err);
        return;
    }

    NSURL *url = [self nextRecordingURL];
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

    AudioUnitAddRenderNotify(unit, MSGPRenderNotify, NULL);

    os_unfair_lock_lock(&gFileLock);
    gFile = handle;
    os_unfair_lock_unlock(&gFileLock);

    self.currentURL = url;
    self.startTime = CFAbsoluteTimeGetCurrent();
    atomic_store_explicit(&gCapturing, true, memory_order_release);
    [self postStateChange];
    MSGPDiag(@"callrec", @"started recording -> %@", url.lastPathComponent);
}

- (void)stopRecording {
    if (!atomic_load(&gCapturing)) { self.wantRecording = NO; return; }

    atomic_store_explicit(&gCapturing, false, memory_order_release);
    self.wantRecording = NO;

    AudioUnit unit = atomic_load(&gActiveUnit);
    if (unit) AudioUnitRemoveRenderNotify(unit, MSGPRenderNotify, NULL);

    os_unfair_lock_lock(&gFileLock);
    ExtAudioFileRef handle = gFile;
    gFile = NULL;
    os_unfair_lock_unlock(&gFileLock);
    if (handle) ExtAudioFileDispose(handle);

    NSTimeInterval duration = CFAbsoluteTimeGetCurrent() - self.startTime;
    NSURL *url = self.currentURL;
    self.currentURL = nil;
    [self postStateChange];

    if (url) {
        [MSGPCallRecordingStore.shared registerFinishedRecordingAtURL:url
                                                            duration:duration
                                                            peerName:self.peerName];
        MSGPDiag(@"callrec", @"saved %@ (%.1fs)", url.lastPathComponent, duration);
    }
}

#pragma mark - Helpers

- (NSURL *)nextRecordingURL {
    NSString *name = [NSString stringWithFormat:@"call_%.0f.m4a", CFAbsoluteTimeGetCurrent()];
    return [MSGPCallRecordingStore.shared.recordingsDirectory
        URLByAppendingPathComponent:name];
}

- (void)postStateChange {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:MSGPCallRecordingStateDidChangeNotification object:self];
    });
}

@end
