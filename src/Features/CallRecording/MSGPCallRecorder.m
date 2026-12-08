#import "MSGPCallRecorder.h"

#import "MSGPCallRecordingFiles.h"
#import "MSGPlus.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"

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
static const AudioUnitElement kOutputElement = 0;

@interface MSGPCallRecorder ()
@property (nonatomic) BOOL callActive;
@property (nonatomic) BOOL wantRecording;   // asked to record, waiting for the unit if need be
@property (nonatomic, copy, nullable) NSURL *currentURL;       // the temp file being written
@property (nonatomic, copy, nullable) NSString *currentSubpath; // where it is filed on save
@property (nonatomic) CFAbsoluteTime startTime;                 // when the current unpaused span began
@property (nonatomic) NSTimeInterval accumulated;              // seconds banked before the current span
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
    if (atomic_load_explicit(&gPaused, memory_order_acquire)) return noErr;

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

- (void)audioUnitDidStart:(AudioUnit)unit {
    if (!self.callActive || unit == NULL) return;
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

    // {chat name}_{dd-MM-yyyy}_{HH-mm-ss}.m4a, no spaces. The name is read now so
    // it reflects whoever the call settled on.
    NSString *who = self.nameProvider ? [self sanitizedName:self.nameProvider()] : @"Call";
    NSString *name = [NSString stringWithFormat:@"%@_%@.m4a", who, [self timestamp]];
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

    NSURL *temp = self.currentURL;
    NSString *subpath = self.currentSubpath;
    self.currentURL = nil;
    self.currentSubpath = nil;
    [self postStateChange];

    // Hand the finished temp file to the save helper (chosen folder, or the app
    // container as a fallback), then drop the temp once it has landed.
    if (temp && subpath) {
        MSGPFilesSave(temp, subpath, ^(NSURL *saved, NSError *error) {
            [NSFileManager.defaultManager removeItemAtURL:temp error:nil];
            if (saved) MSGPDiag(@"callrec", @"saved %@ (%.1fs)", saved.lastPathComponent, duration);
            else MSGPDiagFail(@"callrec", @"save failed: %@", error.localizedDescription);
        });
    }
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
