#import "MSGPCallVideoWriter.h"
#import "MSGPTrace.h"

#import <AVFoundation/AVFoundation.h>

@interface MSGPCallVideoWriter ()
@property (nonatomic, copy) NSURL *url;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong, nullable) AVAssetWriter *writer;
@property (nonatomic, strong, nullable) AVAssetWriterInput *input;
@property (nonatomic, strong, nullable) AVAssetWriterInputPixelBufferAdaptor *adaptor;
@property (nonatomic) BOOL started;      // writer created and session begun
@property (nonatomic) BOOL failed;       // a setup/append error: stop trying
@property (nonatomic) BOOL frames;        // any frame written
@property (nonatomic) CMTime lastTime;   // last presentation time, to keep them increasing
@end

@implementation MSGPCallVideoWriter

- (instancetype)initWithURL:(NSURL *)url {
    if ((self = [super init])) {
        _url = url;
        _queue = dispatch_queue_create("dev.shajon.msgp.callvideo", DISPATCH_QUEUE_SERIAL);
        _lastTime = kCMTimeNegativeInfinity;
    }
    return self;
}

- (BOOL)hasFrames { return self.frames; }

- (void)appendPixelBuffer:(CVPixelBufferRef)pixelBuffer atSeconds:(NSTimeInterval)seconds {
    if (!pixelBuffer || self.failed) return;
    CVPixelBufferRetain(pixelBuffer);   // released on the queue after the append
    dispatch_async(self.queue, ^{
        [self appendOnQueue:pixelBuffer atSeconds:seconds];
        CVPixelBufferRelease(pixelBuffer);
    });
}

- (void)appendOnQueue:(CVPixelBufferRef)pixelBuffer atSeconds:(NSTimeInterval)seconds {
    if (self.failed) return;
    if (!self.started && ![self startWithFrame:pixelBuffer]) return;
    if (!self.input.isReadyForMoreMediaData) return;   // encoder busy: drop this frame

    CMTime t = CMTimeMakeWithSeconds(MAX(seconds, 0.0), 600);
    // Presentation times must strictly increase; nudge past the last if needed.
    if (CMTIME_IS_VALID(self.lastTime) && CMTimeCompare(t, self.lastTime) <= 0) {
        t = CMTimeAdd(self.lastTime, CMTimeMake(1, 600));
    }
    if ([self.adaptor appendPixelBuffer:pixelBuffer withPresentationTime:t]) {
        self.lastTime = t;
        self.frames = YES;
    } else {
        MSGPDiagFail(@"callrec", @"video append failed: %@", self.writer.error.localizedDescription);
    }
}

- (BOOL)startWithFrame:(CVPixelBufferRef)pixelBuffer {
    size_t w = CVPixelBufferGetWidth(pixelBuffer);
    size_t h = CVPixelBufferGetHeight(pixelBuffer);
    if (w == 0 || h == 0) return NO;

    NSError *error = nil;
    self.writer = [AVAssetWriter assetWriterWithURL:self.url fileType:AVFileTypeMPEG4 error:&error];
    if (!self.writer) {
        MSGPDiagFail(@"callrec", @"video writer create failed: %@", error.localizedDescription);
        self.failed = YES;
        return NO;
    }
    self.input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
        outputSettings:@{ AVVideoCodecKey: AVVideoCodecTypeH264,
                          AVVideoWidthKey: @(w), AVVideoHeightKey: @(h) }];
    self.input.expectsMediaDataInRealTime = YES;
    self.adaptor = [AVAssetWriterInputPixelBufferAdaptor
        assetWriterInputPixelBufferAdaptorWithAssetWriterInput:self.input sourcePixelBufferAttributes:nil];
    if (![self.writer canAddInput:self.input]) { self.failed = YES; return NO; }
    [self.writer addInput:self.input];

    if (![self.writer startWriting]) {
        MSGPDiagFail(@"callrec", @"video startWriting failed: %@", self.writer.error.localizedDescription);
        self.failed = YES;
        return NO;
    }
    [self.writer startSessionAtSourceTime:kCMTimeZero];
    self.started = YES;
    MSGPDiag(@"callrec", @"video writer started %zux%zu", w, h);
    return YES;
}

- (void)finishWithHandler:(void (^)(BOOL ok))handler {
    dispatch_async(self.queue, ^{
        if (!self.started || self.failed || self.writer.status != AVAssetWriterStatusWriting) {
            handler(NO);
            return;
        }
        [self.input markAsFinished];
        [self.writer finishWritingWithCompletionHandler:^{
            handler(self.writer.status == AVAssetWriterStatusCompleted);
        }];
    });
}

@end
