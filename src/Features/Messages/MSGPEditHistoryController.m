// See MSGPEditHistoryController.h.

#import "MSGPEditHistoryController.h"
#import "MSGPResources.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <objc/message.h>

static NSString *const kMSGPRepoURL = @"https://github.com/shajon-dev/Messenger-Plus";

// Words with the whitespace that follows them, so spacing travels with its word.
static NSArray<NSString *> *MSGPDiffTokens(NSString *text) {
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"^\\s+|\\S+\\s*" options:0 error:nil];
    });
    [regex enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length)
                         usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) {
        [tokens addObject:[text substringWithRange:m.range]];
    }];
    return tokens;
}

static NSString *MSGPDiffWord(NSString *token) {
    return [token stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

// Word-level LCS diff of @c text against @c previous.
static NSAttributedString *MSGPDiffText(NSString *previous, NSString *text, UIFont *font) {
    NSDictionary *plain = @{ NSFontAttributeName : font, NSForegroundColorAttributeName : UIColor.labelColor };
    if (!previous.length) return [[NSAttributedString alloc] initWithString:text attributes:plain];
    NSArray<NSString *> *a = MSGPDiffTokens(previous);
    NSArray<NSString *> *b = MSGPDiffTokens(text);
    NSUInteger n = a.count, m = b.count;
    if (n * m > 1500000) return [[NSAttributedString alloc] initWithString:text attributes:plain];
    NSMutableArray<NSString *> *wa = [NSMutableArray arrayWithCapacity:n];
    NSMutableArray<NSString *> *wb = [NSMutableArray arrayWithCapacity:m];
    for (NSString *t in a) [wa addObject:MSGPDiffWord(t)];
    for (NSString *t in b) [wb addObject:MSGPDiffWord(t)];

    uint16_t *table = calloc((n + 1) * (m + 1), sizeof(uint16_t));
    if (!table) return [[NSAttributedString alloc] initWithString:text attributes:plain];
#define MSGP_LCS(i, j) table[(i) * (m + 1) + (j)]
    for (NSInteger i = (NSInteger)n - 1; i >= 0; i--) {
        for (NSInteger j = (NSInteger)m - 1; j >= 0; j--) {
            MSGP_LCS(i, j) = [wa[i] isEqualToString:wb[j]]
                ? MSGP_LCS(i + 1, j + 1) + 1 : MAX(MSGP_LCS(i + 1, j), MSGP_LCS(i, j + 1));
        }
    }

    NSDictionary *added = @{ NSFontAttributeName : font, NSForegroundColorAttributeName : UIColor.labelColor,
                            NSBackgroundColorAttributeName : [UIColor.systemGreenColor colorWithAlphaComponent:0.22] };
    NSDictionary *removed = @{ NSFontAttributeName : font, NSForegroundColorAttributeName : UIColor.systemRedColor,
                             NSBackgroundColorAttributeName : [UIColor.systemRedColor colorWithAlphaComponent:0.20],
                             NSStrikethroughStyleAttributeName : @(NSUnderlineStyleSingle),
                             NSStrikethroughColorAttributeName : UIColor.systemRedColor };
    NSMutableAttributedString *result = [NSMutableAttributedString new];
    __block BOOL lastWasRemoved = NO;
    void (^append)(NSString *, NSDictionary *) = ^(NSString *token, NSDictionary *attrs) {
        NSString *word = MSGPDiffWord(token);
        NSUInteger start = [token rangeOfString:word].location;
        if (!word.length || start == NSNotFound) {
            [result appendAttributedString:[[NSAttributedString alloc] initWithString:token attributes:plain]];
            return;
        }
        if (lastWasRemoved && attrs != removed && result.length &&
            ![NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[result.string characterAtIndex:result.length - 1]]) {
            [result appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:plain]];
        }
        NSString *leading = [token substringToIndex:start];
        NSString *trail = [token substringFromIndex:start + word.length];
        if (attrs == removed && !trail.length) trail = @" ";
        if (leading.length) [result appendAttributedString:[[NSAttributedString alloc] initWithString:leading attributes:plain]];
        [result appendAttributedString:[[NSAttributedString alloc] initWithString:word attributes:attrs]];
        if (trail.length) [result appendAttributedString:[[NSAttributedString alloc] initWithString:trail attributes:plain]];
        lastWasRemoved = attrs == removed;
    };
    NSUInteger i = 0, j = 0;
    while (i < n && j < m) {
        if ([wa[i] isEqualToString:wb[j]]) { append(b[j], plain); i++, j++; }
        else if (MSGP_LCS(i + 1, j) >= MSGP_LCS(i, j + 1)) append(a[i++], removed);
        else append(b[j++], added);
    }
    while (i < n) append(a[i++], removed);
    while (j < m) append(b[j++], added);
#undef MSGP_LCS
    free(table);
    return result;
}

// 12-hour clock, e.g. 4:00 PM. A message from another day carries its date too.
static NSString *MSGPHistoryDate(long long ms) {
    if (ms <= 0) return nil;
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:ms / 1000.0];
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = [NSCalendar.currentCalendar isDateInToday:date] ? @"h:mm a" : @"MMM d, h:mm a";
    return [f stringFromDate:date];
}

// Position label for a version: the first is the Original, the rest ordinals.
static NSString *MSGPOrdinal(NSUInteger position) {
    if (position <= 1) return MSGPL(@"history.edits.original");
    if (position == 2) return @"2nd";
    if (position == 3) return @"3rd";
    return [NSString stringWithFormat:@"%luth", (unsigned long)position];
}

// Redraw a glyph at a point size, keeping template rendering so a tint paints it.
static UIImage *MSGPScaledImage(UIImage *image, CGFloat side) {
    if (!image) return nil;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    UIImage *out = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [image drawInRect:CGRectMake(0, 0, side, side)];
    }];
    return [out imageWithRenderingMode:image.renderingMode];
}

@interface MSGPEditHistoryController ()
@property (nonatomic, copy) NSArray<MSGPEditEntry *> *versions;
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UIView *divider;
@property (nonatomic) CGFloat fitHeight;
@end

@implementation MSGPEditHistoryController

+ (void)presentForVersions:(NSArray<MSGPEditEntry *> *)versions {
    if (versions.count < 1) return;
    MSGPEditHistoryController *vc = [MSGPEditHistoryController new];
    vc.versions = versions;
    vc.fitHeight = 320;
    vc.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 16.0, *)) {
        // Auto-size to the edit count: a custom detent that fits the content,
        // capped at the full height (then it scrolls / the user drags up).
        UISheetPresentationController *sheet = vc.sheetPresentationController;
        __weak MSGPEditHistoryController *weakVC = vc;
        UISheetPresentationControllerDetent *fit =
            [UISheetPresentationControllerDetent customDetentWithIdentifier:@"fit"
                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) {
                    return MIN(weakVC.fitHeight, ctx.maximumDetentValue);
                }];
        sheet.detents = @[ fit, UISheetPresentationControllerDetent.largeDetent ];
        sheet.selectedDetentIdentifier = @"fit";
        sheet.prefersGrabberVisible = YES;
        sheet.preferredCornerRadius = 24;
    } else if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = vc.sheetPresentationController;
        sheet.detents = @[ UISheetPresentationControllerDetent.mediumDetent,
                           UISheetPresentationControllerDetent.largeDetent ];
        sheet.prefersGrabberVisible = YES;
        sheet.preferredCornerRadius = 24;
    }
    UIViewController *top = [self topViewController];
    MSGPDiag(@"history", @"edit sheet present: %lu versions from %@", (unsigned long)versions.count,
             top ? NSStringFromClass(top.class) : @"(no VC)");
    [top presentViewController:vc animated:YES completion:nil];
}

+ (UIViewController *)topViewController {
    UIWindow *key = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class] &&
            scene.activationState == UISceneActivationStateForegroundActive) {
            for (UIWindow *w in ((UIWindowScene *)scene).windows) if (w.isKeyWindow) { key = w; break; }
        }
    }
    UIViewController *vc = key.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Follows the host app's light and dark mode: semantic colours, no pinned style.
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    // Top bar: close (left), title (centre), GitHub (right), then a hairline.
    UIView *bar = [UIView new];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:bar];

    UIButton *close = [self makeCloseButton];
    [bar addSubview:close];

    UILabel *title = [UILabel new];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.text = MSGPL(@"history.edits.title");
    title.font = MSGPFont(17, UIFontWeightBold);
    title.textColor = UIColor.labelColor;
    [bar addSubview:title];

    UIButton *github = [self makeGitHubButton];
    [bar addSubview:github];

    self.divider = [UIView new];
    self.divider.translatesAutoresizingMaskIntoConstraints = NO;
    self.divider.backgroundColor = UIColor.separatorColor;
    [self.view addSubview:self.divider];

    self.scroll = [UIScrollView new];
    self.scroll.alwaysBounceVertical = YES;
    self.scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.scroll];

    UIView *tree = [UIView new];
    tree.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scroll addSubview:tree];

    NSLayoutYAxisAnchor *prevTop = tree.topAnchor;
    for (NSUInteger idx = 0; idx < self.versions.count; idx++) {
        BOOL isLast = idx + 1 == self.versions.count;
        UIView *node = [self nodeForIndex:idx first:(idx == 0) last:isLast];
        [tree addSubview:node];
        [NSLayoutConstraint activateConstraints:@[
            [node.topAnchor constraintEqualToAnchor:prevTop],
            [node.leadingAnchor constraintEqualToAnchor:tree.leadingAnchor],
            [node.trailingAnchor constraintEqualToAnchor:tree.trailingAnchor],
        ]];
        prevTop = node.bottomAnchor;
        if (isLast) [node.bottomAnchor constraintEqualToAnchor:tree.bottomAnchor].active = YES;
    }

    [NSLayoutConstraint activateConstraints:@[
        [bar.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:14],
        [bar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [bar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [bar.heightAnchor constraintEqualToConstant:44],

        [close.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:14],
        [close.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [title.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor],
        [title.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [github.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-14],
        [github.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],

        [self.divider.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:8],
        [self.divider.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.divider.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.divider.heightAnchor constraintEqualToConstant:0.5],

        [self.scroll.topAnchor constraintEqualToAnchor:self.divider.bottomAnchor],
        [self.scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [tree.topAnchor constraintEqualToAnchor:self.scroll.contentLayoutGuide.topAnchor constant:20],
        [tree.bottomAnchor constraintEqualToAnchor:self.scroll.contentLayoutGuide.bottomAnchor constant:-16],
        [tree.leadingAnchor constraintEqualToAnchor:self.scroll.frameLayoutGuide.leadingAnchor constant:20],
        [tree.trailingAnchor constraintEqualToAnchor:self.scroll.frameLayoutGuide.trailingAnchor constant:-20],
    ]];
}

// Size the sheet to its content, then re-resolve the custom detent.
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat needed = CGRectGetMaxY(self.divider.frame) + self.scroll.contentSize.height + 6;
    if (needed > 0 && fabs(needed - self.fitHeight) > 1) {
        self.fitHeight = needed;
        if (@available(iOS 16.0, *)) {
            UISheetPresentationController *sheet = self.sheetPresentationController;
            [sheet animateChanges:^{ [sheet invalidateDetents]; }];
        }
    }
}

// Liquid glass on iOS 26, a plain grey capsule before it.
- (UIButton *)makeCloseButton {
    UIImage *x = [UIImage systemImageNamed:@"xmark"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold]];
    UIButtonConfiguration *cfg;
    SEL glassSel = NSSelectorFromString(@"glassButtonConfiguration");
    if ([UIButtonConfiguration respondsToSelector:glassSel]) {
        cfg = ((UIButtonConfiguration *(*)(id, SEL))objc_msgSend)(UIButtonConfiguration.class, glassSel);
    } else {
        cfg = [UIButtonConfiguration grayButtonConfiguration];
    }
    cfg.image = x;
    cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    cfg.baseForegroundColor = UIColor.labelColor;
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(9, 9, 9, 9);
    UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [b.widthAnchor constraintEqualToConstant:40].active = YES;
    [b.heightAnchor constraintEqualToConstant:40].active = YES;
    return b;
}

// The repository mark, the same glyph the settings pages use, tinted to adapt.
- (UIButton *)makeGitHubButton {
    UIImage *gh = MSGPScaledImage([[UIImage msgp_imageNamed:@"github"]
        imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate], 24);
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b setImage:gh forState:UIControlStateNormal];
    b.tintColor = UIColor.labelColor;
    [b addTarget:self action:@selector(openRepository) forControlEvents:UIControlEventTouchUpInside];
    [b.widthAnchor constraintEqualToConstant:28].active = YES;
    [b.heightAnchor constraintEqualToConstant:28].active = YES;
    return b;
}

// A node on the tree: trunk + dot + branch on the left, label with its time and
// the diffed text to the right.
- (UIView *)nodeForIndex:(NSUInteger)idx first:(BOOL)isFirst last:(BOOL)isLast {
    MSGPEditEntry *v = self.versions[idx];
    NSString *previous = idx > 0 ? self.versions[idx - 1].text : nil;
    NSString *date = MSGPHistoryDate(v.timestampMs);

    UIView *node = [UIView new];
    node.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *trunk = [UIView new];
    trunk.translatesAutoresizingMaskIntoConstraints = NO;
    trunk.backgroundColor = UIColor.separatorColor;
    [node addSubview:trunk];

    UIView *dot = [UIView new];
    dot.translatesAutoresizingMaskIntoConstraints = NO;
    dot.layer.cornerRadius = 5.5;
    dot.layer.borderWidth = 2;
    dot.layer.borderColor = (isLast ? UIColor.systemBlueColor : UIColor.separatorColor).CGColor;
    dot.backgroundColor = isLast ? UIColor.systemBlueColor : UIColor.systemBackgroundColor;
    [node addSubview:dot];

    UIView *branch = [UIView new];
    branch.translatesAutoresizingMaskIntoConstraints = NO;
    branch.backgroundColor = UIColor.separatorColor;
    [node addSubview:branch];

    UILabel *head = [UILabel new];
    head.translatesAutoresizingMaskIntoConstraints = NO;
    NSMutableAttributedString *heading = [[NSMutableAttributedString alloc]
        initWithString:MSGPOrdinal(idx + 1) attributes:@{
            NSFontAttributeName : MSGPFont(14, UIFontWeightSemibold),
            NSForegroundColorAttributeName : isLast ? UIColor.labelColor : UIColor.secondaryLabelColor }];
    if (date.length) {
        [heading appendAttributedString:[[NSAttributedString alloc]
            initWithString:[@"   " stringByAppendingString:date] attributes:@{
                NSFontAttributeName : MSGPFont(13, UIFontWeightRegular),
                NSForegroundColorAttributeName : UIColor.secondaryLabelColor }]];
    }
    head.attributedText = heading;
    [node addSubview:head];

    UIView *card = [UIView new];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = UIColor.secondarySystemBackgroundColor;
    card.layer.cornerRadius = 14;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    [node addSubview:card];

    UILabel *body = [UILabel new];
    body.translatesAutoresizingMaskIntoConstraints = NO;
    body.numberOfLines = 0;
    body.attributedText = MSGPDiffText(previous, v.text ?: @"", MSGPFont(16, UIFontWeightRegular));
    [card addSubview:body];

    [NSLayoutConstraint activateConstraints:@[
        [dot.widthAnchor constraintEqualToConstant:11],
        [dot.heightAnchor constraintEqualToConstant:11],
        [dot.centerXAnchor constraintEqualToAnchor:node.leadingAnchor constant:7],
        [dot.centerYAnchor constraintEqualToAnchor:head.centerYAnchor],

        [trunk.widthAnchor constraintEqualToConstant:2],
        [trunk.centerXAnchor constraintEqualToAnchor:node.leadingAnchor constant:7],
        [trunk.topAnchor constraintEqualToAnchor:(isFirst ? dot.centerYAnchor : node.topAnchor)],
        [trunk.bottomAnchor constraintEqualToAnchor:(isLast ? dot.centerYAnchor : node.bottomAnchor)],

        [branch.heightAnchor constraintEqualToConstant:2],
        [branch.leadingAnchor constraintEqualToAnchor:dot.trailingAnchor constant:-1],
        [branch.trailingAnchor constraintEqualToAnchor:node.leadingAnchor constant:32],
        [branch.centerYAnchor constraintEqualToAnchor:dot.centerYAnchor],

        [head.topAnchor constraintEqualToAnchor:node.topAnchor],
        [head.leadingAnchor constraintEqualToAnchor:node.leadingAnchor constant:34],
        [head.trailingAnchor constraintLessThanOrEqualToAnchor:node.trailingAnchor],

        [card.topAnchor constraintEqualToAnchor:head.bottomAnchor constant:7],
        [card.leadingAnchor constraintEqualToAnchor:node.leadingAnchor constant:34],
        [card.trailingAnchor constraintEqualToAnchor:node.trailingAnchor],
        [card.bottomAnchor constraintEqualToAnchor:node.bottomAnchor constant:isLast ? 0 : -18],

        [body.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [body.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
        [body.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [body.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
    ]];
    return node;
}

- (void)openRepository {
    NSURL *url = [NSURL URLWithString:kMSGPRepoURL];
    if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end
