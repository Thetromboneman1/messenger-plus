#import "MSGPCallRecordControl.h"

#import "MSGPCallRecorder.h"
#import "MSGPResources.h"
#import "MSGPPrefs.h"
#import "MSGPlus.h"

static const CGFloat kHeight = 48.0;

@interface MSGPCallRecordControl ()
@property (nonatomic, strong) UIStackView *stack;
@property (nonatomic, strong) UIButton *recordButton;
@property (nonatomic, strong) UIButton *pauseButton;
@property (nonatomic, strong) UILabel *timeLabel;
@property (nonatomic, strong, nullable) NSTimer *ticker;
@property (nonatomic, copy) NSArray<NSLayoutConstraint *> *idleConstraints;      // exact 48 circle
@property (nonatomic, copy) NSArray<NSLayoutConstraint *> *recordingConstraints; // hugs the pill
@end

@implementation MSGPCallRecordControl

// The control row sits in an 80pt card, so a button anchored above the row falls
// outside that card's bounds and iOS stops delivering touches to it. Anchoring
// is kept to the row, but the view is parented on a full-screen ancestor so the
// touch lands.
+ (void)installAboveRow:(UIView *)row {
    if (!MSGPEnabled(MSGPKeyCallRecEnabled) || !MSGPEnabled(MSGPKeyCallRecFloatingButton)) return;

    UIView *host = row.superview;
    while (host.superview && ![host.superview isKindOfClass:UIWindow.class] &&
           host.bounds.size.height < 240) {
        host = host.superview;
    }
    if (!host) return;
    for (UIView *view in host.subviews) if ([view isKindOfClass:self]) return;

    MSGPCallRecordControl *control = [[self alloc] init];
    control.translatesAutoresizingMaskIntoConstraints = NO;
    [host addSubview:control];
    [NSLayoutConstraint activateConstraints:@[
        [control.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [control.bottomAnchor constraintEqualToAnchor:row.topAnchor constant:-12],
        [control.heightAnchor constraintEqualToConstant:kHeight],
    ]];
}

- (instancetype)init {
    if ((self = [super initWithFrame:CGRectZero])) {
        // The dark capsule shows only while recording; idle is just the record
        // icon, which already carries its own ring.
        self.backgroundColor = UIColor.clearColor;
        self.layer.cornerRadius = kHeight / 2;
        self.layer.cornerCurve = kCACornerCurveContinuous;

        _recordButton = [self iconButton:@selector(toggleRecord)];
        _pauseButton = [self iconButton:@selector(togglePause)];
        _timeLabel = [[UILabel alloc] init];
        _timeLabel.font = MSGPFont(15, UIFontWeightSemibold);
        _timeLabel.textColor = UIColor.whiteColor;

        _stack = [[UIStackView alloc] initWithArrangedSubviews:@[_recordButton, _pauseButton, _timeLabel]];
        _stack.axis = UILayoutConstraintAxisHorizontal;
        _stack.alignment = UIStackViewAlignmentCenter;
        _stack.spacing = 10;
        _stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_stack];
        [_stack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor].active = YES;

        // Idle is an exact 48 circle like the other call buttons; recording lets
        // the stack drive the width so the pill grows to the right only.
        _idleConstraints = @[
            [self.widthAnchor constraintEqualToConstant:kHeight],
            [_stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        ];
        _recordingConstraints = @[
            [_stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14],
            [_stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        ];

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

- (UIButton *)iconButton:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.tintColor = UIColor.whiteColor;   // applies to the template glyphs only
    button.imageView.contentMode = UIViewContentModeScaleAspectFit;
    button.contentEdgeInsets = UIEdgeInsetsZero;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [button.widthAnchor constraintEqualToConstant:44].active = YES;
    [button.heightAnchor constraintEqualToConstant:44].active = YES;
    return button;
}

// The record icon is multicolor and rendered as-is; the control glyphs are a
// single dark color, drawn as templates so the white tint shows on the capsule.
- (UIImage *)icon:(NSString *)name multicolor:(BOOL)multicolor {
    if (!multicolor) return [UIImage msgp_imageNamed:name];
    UIImage *image = [UIImage imageNamed:name inBundle:NSBundle.msgp_resourceBundle
                compatibleWithTraitCollection:nil];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

- (void)toggleRecord { [MSGPCallRecorder.shared toggleRecording]; }

- (void)togglePause {
    [MSGPCallRecorder.shared togglePause];
    [self refresh];
}

- (void)refresh {
    BOOL recording = MSGPCallRecorder.shared.isRecording;
    BOOL paused = MSGPCallRecorder.shared.isPaused;

    [NSLayoutConstraint deactivateConstraints:(recording ? self.idleConstraints : self.recordingConstraints)];
    [NSLayoutConstraint activateConstraints:(recording ? self.recordingConstraints : self.idleConstraints)];
    self.backgroundColor = recording ? [UIColor colorWithWhite:0 alpha:0.55] : UIColor.clearColor;

    [self.recordButton setImage:(recording ? [self icon:@"stop" multicolor:NO]
                                           : [self icon:@"recording" multicolor:YES])
                       forState:UIControlStateNormal];
    self.recordButton.accessibilityLabel = recording ? @"Stop recording" : @"Record call";

    self.pauseButton.hidden = !recording;
    [self.pauseButton setImage:[self icon:(paused ? @"play" : @"pause") multicolor:NO]
                      forState:UIControlStateNormal];
    self.pauseButton.accessibilityLabel = paused ? @"Resume recording" : @"Pause recording";

    self.timeLabel.hidden = !recording;

    if (recording && !self.ticker) {
        self.ticker = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self
            selector:@selector(tick) userInfo:nil repeats:YES];
        [self tick];
    } else if (!recording && self.ticker) {
        [self.ticker invalidate];
        self.ticker = nil;
    }
    [self updatePulse:recording && !paused];
}

- (void)tick {
    NSTimeInterval d = MSGPCallRecorder.shared.currentDuration;
    self.timeLabel.text = [NSString stringWithFormat:@"%ld:%02ld", (long)d / 60, (long)d % 60];
}

- (void)updatePulse:(BOOL)on {
    if (on && ![self.layer animationForKey:@"msgp.pulse"]) {
        CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
        pulse.fromValue = @1.0;
        pulse.toValue = @0.55;
        pulse.duration = 0.7;
        pulse.autoreverses = YES;
        pulse.repeatCount = HUGE_VALF;
        [self.layer addAnimation:pulse forKey:@"msgp.pulse"];
    } else if (!on) {
        [self.layer removeAnimationForKey:@"msgp.pulse"];
    }
}

@end
