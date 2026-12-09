// Call Recording: the screen appearing marks a call active; the end is detected
// from the call's audio unit stopping, because the screen outlives the call (it
// shows the post-call survey). The record button is injected into the control row.

#import "MSGPCallRecordControl.h"
#import "MSGPCallRecorder.h"
#import "MSGPHeaders.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <CoreVideo/CoreVideo.h>
#import <IOSurface/IOSurfaceRef.h>
#import <objc/runtime.h>

// The remote picture the render view just drew: on the CVPixelBuffer path it is
// in _pixelBuffer, but this build renders through an IOSurface, leaving
// _pixelBuffer null and the frame in _ioSurface. Read whichever holds it (ivars
// looked up by name once) and return a +1 CVPixelBuffer the caller must release.
static CVPixelBufferRef MSGPCopyRenderPixelBuffer(UIView *view) {
    static ptrdiff_t pbOff = -2, surfOff = -2;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class c = objc_getClass("LSVideoRenderIOSurfaceView");
        Ivar a = class_getInstanceVariable(c, "_pixelBuffer");
        Ivar b = class_getInstanceVariable(c, "_ioSurface");
        pbOff = a ? ivar_getOffset(a) : -1;
        surfOff = b ? ivar_getOffset(b) : -1;
    });
    uint8_t *base = (uint8_t *)(__bridge void *)view;
    if (pbOff >= 0) {
        CVPixelBufferRef pb = *(CVPixelBufferRef *)(base + pbOff);
        if (pb) return (CVPixelBufferRef)CFRetain(pb);
    }
    if (surfOff >= 0) {
        IOSurfaceRef surface = *(IOSurfaceRef *)(base + surfOff);
        CVPixelBufferRef pb = NULL;
        if (surface && CVPixelBufferCreateWithIOSurface(kCFAllocatorDefault, surface, NULL, &pb) == kCVReturnSuccess) {
            return pb;   // +1
        }
    }
    return NULL;
}

%group MSGPCallRecording

%hook LSRTCCallViewController

// viewWillAppear, not viewDidAppear: the control row lays out between them, and
// a call taken from the background lays out just once, so the gate must open now.
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    MSGP_GUARD(@"callrec", {
        if (!MSGPEnabled(MSGPKeyCallRecEnabled)) return;
        // The call's status view model carries the other side's name as its title.
        __weak id weakVC = self;
        MSGPCallRecorder.shared.nameProvider = ^NSString * {
            @try {
                id title = [[weakVC valueForKey:@"callStatusViewModel"] valueForKey:@"title"];
                return [title isKindOfClass:NSString.class] ? title : nil;
            } @catch (__unused NSException *e) { return nil; }
        };
        [MSGPCallRecorder.shared callDidBecomeActive];
    });
}

%end

// The controls row lays out when the buttons show, and leaves the window when they hide;
// those bracket the control's own fade up and slide down, driven on the stable drawer.
%hook LSRTCDrawerControlsSectionView

- (void)layoutSubviews {
    %orig;
    MSGP_GUARD(@"callrec", {
        [MSGPCallRecordControl installAboveRow:self];
    });
}

- (void)willMoveToWindow:(UIWindow *)newWindow {
    %orig;
    MSGP_GUARD(@"callrec", {
        if (!newWindow) [MSGPCallRecordControl controlsRowDidLeave];
    });
}

%end

// The record control draws above its card but outside its bounds, so a plain hit test
// drops touches that land on it. The drawer is the frontmost view over that spot, so route
// those touches to the control here; everything else falls through to the normal hit test.
%hook LSRTCDrawerView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    MSGP_GUARD(@"callrec", {
        UIView *hit = [MSGPCallRecordControl hitTestControl:point fromView:self];
        if (hit) return hit;
    });
    return %orig;
}

%end

// The remote participant's video renders here; each decoded frame passes through
// renderFrame:cropType:, where it is drawn into the view's own pixel buffer. We
// let it draw, then hand that buffer to the recorder for the video track.
%hook LSVideoRenderIOSurfaceView

// frame is a C++ __RSVideoFrame*, not an NSObject: type it void * so ARC never
// tries to retain it. We read the drawn picture from the view's ivar instead.
- (void)renderFrame:(void *)frame cropType:(NSInteger)cropType {
    %orig;
    MSGP_GUARD(@"callrec", {
        if (!MSGPCallRecorder.shared.isRecording) return;
        CVPixelBufferRef pb = MSGPCopyRenderPixelBuffer(self);
        if (!pb) return;
        static dispatch_once_t oOk;
        dispatch_once(&oOk, ^{ MSGPDiag(@"callrec", @"video capture %zux%zu", CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb)); });
        [MSGPCallRecorder.shared appendVideoPixelBuffer:pb fromSource:(__bridge void *)self];
        CVPixelBufferRelease(pb);
    });
}

%end

%end // MSGPCallRecording

void MSGPInitCallRecordingHooks(void) {
    Class vc = objc_getClass("LSRTCCallViewController");
    if (vc && [vc instancesRespondToSelector:@selector(viewDidAppear:)]) {
        MSGP_ONCE(gCallRecording) {
            %init(MSGPCallRecording);
            // Rebind the audio entry points before any call starts its unit.
            [MSGPCallRecorder.shared installAudioHooksIfNeeded];
            MSGPDiag(@"callrec", @"call screen hooks installed");
        }
    }
}
