#import "MSGPCallRecordControl.h"

#import "MSGPCallRecorder.h"
#import "MSGPResources.h"
#import "MSGPPrefs.h"
#import "MSGPlus.h"

static const CGFloat kSide = 48.0;

@interface MSGPCallRecordControl ()
@property (nonatomic, strong) UILabel *timeLabel;
@property (nonatomic, strong, nullable) NSTimer *ticker;
@end

@implementation MSGPCallRecordControl

+ (void)installAboveRow:(UIView *)row {
    if (!MSGPEnabled(MSGPKeyCallRecEnabled) || !MSGPEnabled(MSGPKeyCallRecFloatingButton)) return;
    UIView *host = row.superview;
    if (!host) return;
    for (UIView *view in host.subviews) if ([view isKindOfClass:self]) return;

    MSGPCallRecordControl *control = [[self alloc] init];
    control.translatesAutoresizingMaskIntoConstraints = NO;
    [host addSubview:control];
    [NSLayoutConstraint activateConstraints:@[
        [control.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [control.bottomAnchor constraintEqualToAnchor:row.topAnchor constant:-12],
        [control.widthAnchor constraintEqualToConstant:kSide],
        [control.heightAnchor constraintEqualToConstant:kSide],
    ]];
}

- (instancetype)init {
    if ((self = [super initWithFrame:CGRectMake(0, 0, kSide, kSide)])) {
        self.clipsToBounds = NO;   // the time label rides above the button
        self.tintColor = UIColor.systemRedColor;
        self.imageView.contentMode = UIViewContentModeScaleAspectFit;
        [self addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];

        // A dark capsule keeps the time legible over bright video.
        _timeLabel = [[UILabel alloc] init];
        _timeLabel.font = MSGPFont(12, UIFontWeightSemibold);
        _timeLabel.textColor = UIColor.whiteColor;
        _timeLabel.textAlignment = NSTextAlignmentCenter;
        _timeLabel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
        _timeLabel.layer.cornerRadius = 8;
        _timeLabel.clipsToBounds = YES;
        _timeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_timeLabel];
        [NSLayoutConstraint activateConstraints:@[
            [_timeLabel.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_timeLabel.bottomAnchor constraintEqualToAnchor:self.topAnchor constant:-4],
            [_timeLabel.heightAnchor constraintEqualToConstant:16],
            [_timeLabel.widthAnchor constraintGreaterThanOrEqualToConstant:40],
        ]];

        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh)
            name:MSGPCallRecordingStateDidChangeNotification object:nil];
        [self refresh];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_ticker invalidate];
}

- (void)tapped {
    [MSGPCallRecorder.shared toggleRecording];
}

- (void)refresh {
    BOOL recording = MSGPCallRecorder.shared.isRecording;
    NSString *symbol = recording ? @"stop.circle.fill" : @"record.circle.fill";
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:44 weight:UIImageSymbolWeightRegular];
    [self setImage:[[UIImage systemImageNamed:symbol withConfiguration:config]
                       imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]
          forState:UIControlStateNormal];

    self.timeLabel.hidden = !recording;
    if (recording && !self.ticker) {
        self.ticker = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self
            selector:@selector(tick) userInfo:nil repeats:YES];
        [self tick];
        [self pulse];
    } else if (!recording && self.ticker) {
        [self.ticker invalidate];
        self.ticker = nil;
        [self.layer removeAnimationForKey:@"msgp.pulse"];
    }
}

- (void)tick {
    NSTimeInterval d = MSGPCallRecorder.shared.currentDuration;
    self.timeLabel.text = [NSString stringWithFormat:@"  %ld:%02ld  ", (long)d / 60, (long)d % 60];
}

- (void)pulse {
    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @1.0;
    pulse.toValue = @0.35;
    pulse.duration = 0.7;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    [self.layer addAnimation:pulse forKey:@"msgp.pulse"];
}

@end
