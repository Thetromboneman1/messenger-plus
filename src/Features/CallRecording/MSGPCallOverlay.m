#import "MSGPCallOverlay.h"

#import "MSGPCallRecorder.h"
#import "MSGPResources.h"
#import "MSGPPrefs.h"
#import "MSGPlus.h"

#pragma mark - Pass-through window

// Only the pill takes touches; everything else falls through to the call screen.
@interface MSGPCallOverlayWindow : UIWindow
@property (nonatomic, weak) UIView *interactiveView;
@end

@implementation MSGPCallOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    UIView *view = hit;
    while (view) {
        if (view == self.interactiveView) return hit;
        view = view.superview;
    }
    return nil;
}
@end

#pragma mark - Overlay

@interface MSGPCallOverlay ()
@property (nonatomic, strong) MSGPCallOverlayWindow *window;
@property (nonatomic, strong) UIView *pill;
@property (nonatomic, strong) UIButton *button;
@property (nonatomic, strong) UIView *dot;
@property (nonatomic, strong) UILabel *timeLabel;
@property (nonatomic, strong) NSTimer *ticker;
@end

@implementation MSGPCallOverlay

+ (MSGPCallOverlay *)shared {
    static MSGPCallOverlay *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[self alloc] init]; });
    return shared;
}

+ (void)show { [[self shared] show]; }
+ (void)hide { [[self shared] hide]; }

- (UIWindowScene *)activeScene {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:UIWindowScene.class]) {
            return (UIWindowScene *)scene;
        }
    }
    return nil;
}

- (void)show {
    if (!MSGPEnabled(MSGPKeyCallRecEnabled)) return;
    if (self.window) { [self refresh]; return; }

    UIWindowScene *scene = [self activeScene];
    if (!scene) return;

    MSGPCallOverlayWindow *window = [[MSGPCallOverlayWindow alloc] initWithWindowScene:scene];
    window.windowLevel = UIWindowLevelAlert + 1;
    window.backgroundColor = UIColor.clearColor;
    window.rootViewController = [[UIViewController alloc] init];
    window.rootViewController.view.backgroundColor = UIColor.clearColor;
    self.window = window;

    [self buildPillInView:window.rootViewController.view];
    window.interactiveView = self.pill;
    window.hidden = NO;

    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh)
        name:MSGPCallRecordingStateDidChangeNotification object:nil];
    [self refresh];
}

- (void)hide {
    [self.ticker invalidate];
    self.ticker = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    self.window.hidden = YES;
    self.window = nil;
    self.pill = nil;
}

- (void)buildPillInView:(UIView *)host {
    UIView *pill = [[UIView alloc] init];
    pill.backgroundColor = [MSGPCardColor() colorWithAlphaComponent:0.92];
    pill.layer.cornerRadius = 22;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    pill.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    pill.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.15].CGColor;
    pill.translatesAutoresizingMaskIntoConstraints = NO;
    [host addSubview:pill];

    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.tintColor = UIColor.systemRedColor;
    [button addTarget:self action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];
    button.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *dot = [[UIView alloc] init];
    dot.backgroundColor = UIColor.systemRedColor;
    dot.layer.cornerRadius = 4;
    dot.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *time = [[UILabel alloc] init];
    time.font = MSGPFont(14, UIFontWeightSemibold);
    time.textColor = UIColor.whiteColor;
    time.translatesAutoresizingMaskIntoConstraints = NO;

    [pill addSubview:button];
    [pill addSubview:dot];
    [pill addSubview:time];

    [NSLayoutConstraint activateConstraints:@[
        [pill.heightAnchor constraintEqualToConstant:44],
        [pill.topAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.topAnchor constant:12],
        [pill.trailingAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.trailingAnchor constant:-12],

        [button.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:8],
        [button.centerYAnchor constraintEqualToAnchor:pill.centerYAnchor],
        [button.widthAnchor constraintEqualToConstant:30],
        [button.heightAnchor constraintEqualToConstant:30],

        [dot.leadingAnchor constraintEqualToAnchor:button.trailingAnchor constant:8],
        [dot.centerYAnchor constraintEqualToAnchor:pill.centerYAnchor],
        [dot.widthAnchor constraintEqualToConstant:8],
        [dot.heightAnchor constraintEqualToConstant:8],

        [time.leadingAnchor constraintEqualToAnchor:dot.trailingAnchor constant:6],
        [time.centerYAnchor constraintEqualToAnchor:pill.centerYAnchor],
        [time.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-14],
    ]];

    UIPanGestureRecognizer *pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)];
    [pill addGestureRecognizer:pan];

    self.pill = pill;
    self.button = button;
    self.dot = dot;
    self.timeLabel = time;
}

- (void)toggle { [MSGPCallRecorder.shared toggleRecording]; }

- (void)drag:(UIPanGestureRecognizer *)pan {
    UIView *host = self.pill.superview;
    CGPoint t = [pan translationInView:host];
    CGPoint center = CGPointMake(self.pill.center.x + t.x, self.pill.center.y + t.y);
    UIEdgeInsets safe = host.safeAreaInsets;
    CGFloat halfW = self.pill.bounds.size.width / 2, halfH = self.pill.bounds.size.height / 2;
    center.x = MAX(safe.left + halfW, MIN(host.bounds.size.width - safe.right - halfW, center.x));
    center.y = MAX(safe.top + halfH, MIN(host.bounds.size.height - safe.bottom - halfH, center.y));
    self.pill.center = center;
    [pan setTranslation:CGPointZero inView:host];
}

#pragma mark - State

- (void)refresh {
    BOOL recording = MSGPCallRecorder.shared.isRecording;
    BOOL showButton = MSGPEnabled(MSGPKeyCallRecFloatingButton);

    // With the button hidden and nothing recording there is nothing to show; the
    // indicator still appears whenever a recording is running.
    self.pill.hidden = (!showButton && !recording);
    self.button.hidden = !showButton;

    NSString *symbol = recording ? @"stop.circle.fill" : @"record.circle.fill";
    [self.button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];

    self.dot.hidden = !recording;
    self.timeLabel.hidden = !recording;

    if (recording && !self.ticker) {
        [self pulseDot];
        self.ticker = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self
            selector:@selector(tick) userInfo:nil repeats:YES];
        [self tick];
    } else if (!recording && self.ticker) {
        [self.ticker invalidate];
        self.ticker = nil;
        [self.dot.layer removeAllAnimations];
    }
}

- (void)tick {
    NSTimeInterval d = MSGPCallRecorder.shared.currentDuration;
    self.timeLabel.text = [NSString stringWithFormat:@"%ld:%02ld",
                           (long)d / 60, (long)d % 60];
}

- (void)pulseDot {
    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @1.0;
    pulse.toValue = @0.25;
    pulse.duration = 0.7;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    [self.dot.layer addAnimation:pulse forKey:@"msgp.pulse"];
}

@end
