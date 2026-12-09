#import "MSGPCallRecordControl.h"

#import "MSGPCallRecorder.h"
#import "MSGPResources.h"
#import "MSGPPrefs.h"
#import "MSGPlus.h"

static const CGFloat kHeight = 48.0;   // pill height, and the idle circle
static const CGFloat kStop = 40.0;     // red stop button
static const CGFloat kPause = 38.0;    // secondary pause button
static const CGFloat kDot = 7.0;       // live recording dot
static const CGFloat kPad = 5.0;       // inset at each end of the pill
static const CGFloat kGap = 8.0;       // between items
static const CGFloat kDrop = 90.0;     // how far the control slides down as it fades out

static UIColor *MSGPRecRed(void) { return [UIColor colorWithRed:1.0 green:0.26 blue:0.21 alpha:1.0]; }

@interface MSGPCallRecordControl ()
@property (nonatomic, strong, nullable) UIVisualEffectView *glass;   // Liquid Glass pill, iOS 26+
@property (nonatomic) BOOL usesGlass;
@property (nonatomic, strong) UIButton *recordButton;      // idle: record icon; recording: red stop
@property (nonatomic, strong) UIView *dot;
@property (nonatomic, strong) UILabel *timeLabel;
@property (nonatomic, strong) UIButton *pauseButton;
@property (nonatomic, strong, nullable) NSTimer *ticker;
@property (nonatomic, copy) NSArray<NSLayoutConstraint *> *idleConstraints;
@property (nonatomic, copy) NSArray<NSLayoutConstraint *> *recordingConstraints;
@property (nonatomic, strong, nullable) NSLayoutConstraint *bottomPin;   // control.bottom == drawer.top + rest
@property (nonatomic) BOOL shown;
@end

// The one live control for the current call. Weak: it is owned by its superview,
// and goes nil on its own when the call screen tears down.
static __weak MSGPCallRecordControl *gControl;

@implementation MSGPCallRecordControl

// The control is parented on LSRTCDrawerView, which stays in the window for the whole call,
// rather than on the card that holds the five native buttons. The card's hide animation
// slides it down while widening it about its centre, and a child of the card inherits that
// sideways motion. Pinned to the drawer instead, the control keeps a fixed horizontal x; its
// resting height is captured from the card (refined upward as the card slides up into place),
// and its own show and hide are driven straight up and down here (see controlsRowDidLeave),
// so it fades in and drops out vertically in step with the buttons, never canting sideways.
+ (void)installAboveRow:(UIView *)row {
    if (!MSGPEnabled(MSGPKeyCallRecEnabled) || !MSGPEnabled(MSGPKeyCallRecFloatingButton)) return;
    if (!MSGPCallRecorder.shared.callActive || !row.window) return;

    Class drawerCls = NSClassFromString(@"LSRTCDrawerView");
    UIView *anchor = row;
    while (anchor && drawerCls && ![anchor isKindOfClass:drawerCls]) anchor = anchor.superview;
    Class cardCls = NSClassFromString(@"LSRTCDrawerCardView");
    UIView *card = row;
    while (card && cardCls && ![card isKindOfClass:cardCls]) card = card.superview;
    if (!anchor || !card) return;

    CGRect cardInAnchor = [card convertRect:card.bounds toView:anchor];
    CGFloat wantBottom = CGRectGetMinY(cardInAnchor) - 12;   // rest: control.bottom == card.top - 12

    // Skip until the card is positioned in its resting region near the bottom. Its first
    // layout sits at the origin, which would pin the control to the top-left corner.
    if (CGRectGetMinY(cardInAnchor) < CGRectGetHeight(anchor.bounds) * 0.5) return;

    MSGPCallRecordControl *control = gControl;
    BOOL created = NO;
    if (!control || control.window != anchor.window) {
        control = [[self alloc] init];
        control.translatesAutoresizingMaskIntoConstraints = NO;
        control.alpha = 0.0;
        control.transform = CGAffineTransformMakeTranslation(0, kDrop);
        [anchor addSubview:control];
        gControl = control;
        control.bottomPin = [control.bottomAnchor constraintEqualToAnchor:anchor.topAnchor constant:wantBottom];
        [NSLayoutConstraint activateConstraints:@[
            [control.heightAnchor constraintEqualToConstant:kHeight],
            [control.leadingAnchor constraintEqualToAnchor:anchor.leadingAnchor constant:CGRectGetMinX(cardInAnchor)],
            control.bottomPin,
        ]];
        created = YES;
    }

    // The card slides up into place, so only ever refine the pin upward, and fade the control
    // in once the card has settled fully on screen and the pin has stopped moving: a frame read
    // mid-slide would otherwise pin it too low and show it before it reached rest.
    BOOL refined = NO;
    if (!created && wantBottom < control.bottomPin.constant - 0.5) { control.bottomPin.constant = wantBottom; refined = YES; }
    BOOL settled = CGRectGetMaxY(cardInAnchor) <= CGRectGetHeight(anchor.bounds) + 0.5;
    if (!control.shown && !refined && settled) {
        control.shown = YES;
        [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            control.alpha = 1.0;
            control.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
}

// The controls row left the window: the native controls are hiding. Slide the control
// straight down and fade it out in place, matching the five buttons without inheriting
// their sideways motion, and leave it parked for installAboveRow to bring back on the
// next show.
+ (void)controlsRowDidLeave {
    MSGPCallRecordControl *control = gControl;
    if (!control || !control.shown) return;
    control.shown = NO;
    [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        control.alpha = 0.0;
        control.transform = CGAffineTransformMakeTranslation(0, kDrop);
    } completion:nil];
}

// The control sits above the card, outside its bounds, so a plain hit test drops touches on
// it. The drawer hook routes them here. Ignore them while it is faded out of the way.
+ (nullable __kindof UIView *)hitTestControl:(CGPoint)point fromView:(UIView *)view {
    MSGPCallRecordControl *control = gControl;
    if (!control || control.window != view.window || control.alpha < 0.5) return nil;
    CGPoint p = [view convertPoint:point toView:control];
    return [control hitTest:p withEvent:nil];
}

- (instancetype)init {
    if ((self = [super initWithFrame:CGRectZero])) {
        self.backgroundColor = UIColor.clearColor;
        self.layer.cornerRadius = kHeight / 2;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.14].CGColor;
        self.clipsToBounds = YES;

        // iOS 26 gets real Liquid Glass; older systems (the SE included) fall back
        // to a solid dark pill the colour of the native call buttons.
        Class glassCls = NSClassFromString(@"UIGlassEffect");
        UIVisualEffect *glassEffect = glassCls ? [[glassCls alloc] init] : nil;
        _usesGlass = (glassEffect != nil);
        if (_usesGlass) {
            _glass = [[UIVisualEffectView alloc] initWithEffect:glassEffect];
            _glass.userInteractionEnabled = NO;
            _glass.translatesAutoresizingMaskIntoConstraints = NO;
            [self addSubview:_glass];
            [NSLayoutConstraint activateConstraints:@[
                [_glass.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
                [_glass.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
                [_glass.topAnchor constraintEqualToAnchor:self.topAnchor],
                [_glass.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            ]];
        }

        _recordButton = [self roundButton:@selector(toggleRecord)];
        _pauseButton = [self roundButton:@selector(togglePause)];
        _pauseButton.backgroundColor = [UIColor colorWithWhite:0.26 alpha:1.0];
        _pauseButton.layer.cornerRadius = kPause / 2;

        _dot = [[UIView alloc] init];
        _dot.backgroundColor = MSGPRecRed();
        _dot.layer.cornerRadius = kDot / 2;
        _dot.translatesAutoresizingMaskIntoConstraints = NO;

        _timeLabel = [[UILabel alloc] init];
        _timeLabel.font = MSGPFont(14, UIFontWeightSemibold);
        _timeLabel.textColor = UIColor.whiteColor;
        _timeLabel.translatesAutoresizingMaskIntoConstraints = NO;

        [self addSubview:_dot];
        [self addSubview:_timeLabel];
        [self addSubview:_recordButton];
        [self addSubview:_pauseButton];

        [NSLayoutConstraint activateConstraints:@[
            [_recordButton.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_pauseButton.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_pauseButton.widthAnchor constraintEqualToConstant:kPause],
            [_pauseButton.heightAnchor constraintEqualToConstant:kPause],
            [_dot.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_dot.widthAnchor constraintEqualToConstant:kDot],
            [_dot.heightAnchor constraintEqualToConstant:kDot],
            [_timeLabel.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];

        // Idle: a 48 circle like the other call buttons, holding the record icon.
        _idleConstraints = @[
            [self.widthAnchor constraintEqualToConstant:kHeight],
            [_recordButton.widthAnchor constraintEqualToConstant:kHeight],
            [_recordButton.heightAnchor constraintEqualToConstant:kHeight],
            [_recordButton.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        ];
        // Recording: stop stays above the video button; dot, timer and pause flow
        // to the right, and the pill hugs them.
        _recordingConstraints = @[
            [_recordButton.widthAnchor constraintEqualToConstant:kStop],
            [_recordButton.heightAnchor constraintEqualToConstant:kStop],
            [_recordButton.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:kPad],
            [_dot.leadingAnchor constraintEqualToAnchor:_recordButton.trailingAnchor constant:kGap],
            [_timeLabel.leadingAnchor constraintEqualToAnchor:_dot.trailingAnchor constant:kGap],
            [_pauseButton.leadingAnchor constraintEqualToAnchor:_timeLabel.trailingAnchor constant:kGap],
            [self.trailingAnchor constraintEqualToAnchor:_pauseButton.trailingAnchor constant:kPad],
        ];

        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh)
            name:MSGPCallRecordingStateDidChangeNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(callEnded)
            name:MSGPCallDidEndNotification object:nil];
        [self refresh];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_ticker invalidate];
}

- (UIButton *)roundButton:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.tintColor = UIColor.whiteColor;
    button.clipsToBounds = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (UIImage *)symbol:(NSString *)name {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:15
                                                                                     weight:UIImageSymbolWeightBold];
    return [[UIImage systemImageNamed:name withConfiguration:cfg]
            imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

// The idle record glyph, drawn in code: a thick dark ring around a red core, in
// the proportions of a 24pt grid (ring radius 9.5 stroke 3.5, red radius 6).
- (UIImage *)recordIcon {
    CGFloat s = kHeight;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(s, s)];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGPoint c = CGPointMake(s / 2, s / 2);
        UIBezierPath *ring = [UIBezierPath bezierPathWithArcCenter:c radius:s * (9.5 / 24.0)
                                                        startAngle:0 endAngle:2 * M_PI clockwise:YES];
        ring.lineWidth = s * (3.5 / 24.0);
        [[UIColor colorWithWhite:0.17 alpha:1.0] setStroke];
        [ring stroke];
        [MSGPRecRed() setFill];
        [[UIBezierPath bezierPathWithArcCenter:c radius:s * (6.0 / 24.0)
                                    startAngle:0 endAngle:2 * M_PI clockwise:YES] fill];
    }];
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

    if (self.usesGlass) {
        self.glass.hidden = !recording;
        self.backgroundColor = UIColor.clearColor;
        self.layer.borderWidth = recording ? 1 : 0;
    } else {
        // No Liquid Glass: a solid dark pill, the colour of the native buttons.
        self.backgroundColor = recording ? [UIColor colorWithWhite:0.14 alpha:1.0] : UIColor.clearColor;
        self.layer.borderWidth = 0;
    }

    if (recording) {
        self.recordButton.backgroundColor = MSGPRecRed();
        self.recordButton.layer.cornerRadius = kStop / 2;
        [self.recordButton setImage:[self symbol:@"stop.fill"] forState:UIControlStateNormal];
    } else {
        self.recordButton.backgroundColor = UIColor.clearColor;
        self.recordButton.layer.cornerRadius = 0;
        [self.recordButton setImage:[[self recordIcon] imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal]
                           forState:UIControlStateNormal];
    }
    self.recordButton.accessibilityLabel = recording ? @"Stop recording" : @"Record call";

    self.dot.hidden = !recording;
    self.timeLabel.hidden = !recording;
    self.pauseButton.hidden = !recording;
    [self.pauseButton setImage:[self symbol:(paused ? @"play.fill" : @"pause.fill")] forState:UIControlStateNormal];
    self.pauseButton.accessibilityLabel = paused ? @"Resume recording" : @"Pause recording";

    if (recording && !self.ticker) {
        self.ticker = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self
            selector:@selector(tick) userInfo:nil repeats:YES];
        [self tick];
    } else if (!recording && self.ticker) {
        [self.ticker invalidate];
        self.ticker = nil;
    }
}

// The call ended: the recorder has already saved, so the control just retires.
- (void)callEnded {
    [self.ticker invalidate];
    self.ticker = nil;
    [self removeFromSuperview];
}

- (void)tick {
    long s = (long)MSGPCallRecorder.shared.currentDuration;
    self.timeLabel.text = [NSString stringWithFormat:@"%02ld:%02ld:%02ld",
                           s / 3600, (s % 3600) / 60, s % 60];
}

@end
