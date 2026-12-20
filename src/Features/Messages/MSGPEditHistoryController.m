// See MSGPEditHistoryController.h.

#import "MSGPEditHistoryController.h"
#import "MSGPResources.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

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
    NSDictionary *removed = @{ NSFontAttributeName : font, NSForegroundColorAttributeName : UIColor.tertiaryLabelColor,
                             NSStrikethroughStyleAttributeName : @(NSUnderlineStyleSingle),
                             NSStrikethroughColorAttributeName : UIColor.tertiaryLabelColor };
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

static NSString *MSGPHistoryDate(long long ms) {
    if (ms <= 0) return nil;
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:ms / 1000.0];
    NSDateFormatter *f = [NSDateFormatter new];
    f.timeStyle = NSDateFormatterShortStyle;
    f.dateStyle = [NSCalendar.currentCalendar isDateInToday:date] ? NSDateFormatterNoStyle : NSDateFormatterMediumStyle;
    f.doesRelativeDateFormatting = YES;
    return [f stringFromDate:date];
}

@interface MSGPEditHistoryController ()
@property (nonatomic, copy) NSArray<MSGPEditEntry *> *versions;
@end

@implementation MSGPEditHistoryController

+ (void)presentForVersions:(NSArray<MSGPEditEntry *> *)versions {
    if (versions.count < 1) return;
    MSGPEditHistoryController *vc = [MSGPEditHistoryController new];
    vc.versions = versions;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = nav.sheetPresentationController;
        sheet.detents = versions.count > 2 ? @[ UISheetPresentationControllerDetent.largeDetent ]
            : @[ UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent ];
        sheet.prefersGrabberVisible = YES;
        sheet.preferredCornerRadius = 24;
    }
    UIViewController *top = [self topViewController];
    MSGPDiag(@"history", @"edit sheet present: %lu versions from %@", (unsigned long)versions.count,
             top ? NSStringFromClass(top.class) : @"(no VC)");
    [top presentViewController:nav animated:YES completion:nil];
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
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = MSGPPanelColor();
    self.view.tintColor = MSGPIconColor();
    self.title = MSGPL(@"history.edits.title");
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(close)];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"doc.on.doc"]
                                         style:UIBarButtonItemStylePlain target:self action:@selector(copyAll)];
    UINavigationBarAppearance *a = [[UINavigationBarAppearance alloc] init];
    [a configureWithOpaqueBackground];
    a.backgroundColor = MSGPPanelColor();
    a.shadowColor = UIColor.clearColor;
    a.titleTextAttributes = @{ NSForegroundColorAttributeName : MSGPIconColor(),
                               NSFontAttributeName : MSGPFont(17.0, UIFontWeightSemibold) };
    self.navigationController.navigationBar.standardAppearance = a;
    self.navigationController.navigationBar.scrollEdgeAppearance = a;

    UIScrollView *scroll = [UIScrollView new];
    scroll.alwaysBounceVertical = YES;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];
    UIStackView *stack = [UIStackView new];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:8],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-20],
    ]];

    UILabel *count = [UILabel new];
    count.text = [NSString stringWithFormat:MSGPL(@"history.edits.count"), (long)self.versions.count];
    count.font = MSGPFont(13, UIFontWeightMedium);
    count.textColor = UIColor.secondaryLabelColor;
    [stack addArrangedSubview:count];
    [stack setCustomSpacing:14 afterView:count];

    UIFont *font = MSGPFont(16, UIFontWeightRegular);
    for (NSUInteger idx = 0; idx < self.versions.count; idx++) {
        NSString *text = self.versions[idx].text ?: @"";
        NSString *previous = idx > 0 ? self.versions[idx - 1].text : nil;
        BOOL isLast = idx + 1 == self.versions.count;
        NSString *label = idx == 0 ? MSGPL(@"history.edits.original")
            : isLast ? MSGPL(@"history.edits.current")
            : [NSString stringWithFormat:MSGPL(@"history.edits.version"), (long)idx];
        NSString *date = idx > 0 ? MSGPHistoryDate(self.versions[idx].timestampMs) : nil;
        NSAttributedString *body = MSGPDiffText(previous, text, font);
        [stack addArrangedSubview:[self rowWithLabel:label date:date body:body current:isLast last:isLast]];
    }
}

- (UIView *)rowWithLabel:(NSString *)label date:(NSString *)date body:(NSAttributedString *)body
                 current:(BOOL)current last:(BOOL)last {
    UIView *row = [UIView new];
    UIView *dot = [UIView new];
    dot.translatesAutoresizingMaskIntoConstraints = NO;
    dot.layer.cornerRadius = 5;
    dot.layer.borderWidth = 1.5;
    dot.layer.borderColor = (current ? UIColor.labelColor : UIColor.tertiaryLabelColor).CGColor;
    dot.backgroundColor = current ? UIColor.labelColor : MSGPPanelColor();
    UIView *line = [UIView new];
    line.translatesAutoresizingMaskIntoConstraints = NO;
    line.backgroundColor = UIColor.separatorColor;
    line.hidden = last;
    [row addSubview:line];
    [row addSubview:dot];

    UILabel *title = [UILabel new];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    NSMutableAttributedString *heading = [[NSMutableAttributedString alloc] initWithString:label attributes:@{
        NSFontAttributeName : MSGPFont(13, UIFontWeightSemibold),
        NSForegroundColorAttributeName : current ? UIColor.labelColor : UIColor.secondaryLabelColor }];
    if (date.length) {
        [heading appendAttributedString:[[NSAttributedString alloc] initWithString:[@"  " stringByAppendingString:date] attributes:@{
            NSFontAttributeName : MSGPFont(13, UIFontWeightRegular),
            NSForegroundColorAttributeName : UIColor.tertiaryLabelColor }]];
    }
    title.attributedText = heading;
    [row addSubview:title];

    UIView *card = [UIView new];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = MSGPCardColor();
    card.layer.cornerRadius = 16;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    [row addSubview:card];

    UITextView *textView = [UITextView new];
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    textView.editable = NO;
    textView.scrollEnabled = NO;
    textView.backgroundColor = UIColor.clearColor;
    textView.textContainerInset = UIEdgeInsetsZero;
    textView.textContainer.lineFragmentPadding = 0;
    textView.attributedText = body;
    [card addSubview:textView];

    [NSLayoutConstraint activateConstraints:@[
        [dot.widthAnchor constraintEqualToConstant:10],
        [dot.heightAnchor constraintEqualToConstant:10],
        [dot.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [dot.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
        [line.widthAnchor constraintEqualToConstant:1.5],
        [line.centerXAnchor constraintEqualToAnchor:dot.centerXAnchor],
        [line.topAnchor constraintEqualToAnchor:dot.bottomAnchor constant:4],
        [line.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:4],
        [title.leadingAnchor constraintEqualToAnchor:dot.trailingAnchor constant:12],
        [title.trailingAnchor constraintLessThanOrEqualToAnchor:row.trailingAnchor],
        [title.topAnchor constraintEqualToAnchor:row.topAnchor],
        [card.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [card.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [card.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:6],
        [card.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:last ? 0 : -18],
        [textView.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [textView.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
        [textView.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [textView.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
    ]];
    return row;
}

- (void)copyAll {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSUInteger idx = 0; idx < self.versions.count; idx++) {
        BOOL isLast = idx + 1 == self.versions.count;
        NSString *label = idx == 0 ? MSGPL(@"history.edits.original")
            : isLast ? MSGPL(@"history.edits.current")
            : [NSString stringWithFormat:MSGPL(@"history.edits.version"), (long)idx];
        [parts addObject:[NSString stringWithFormat:@"%@\n%@", label, self.versions[idx].text ?: @""]];
    }
    UIPasteboard.generalPasteboard.string = [parts componentsJoinedByString:@"\n\n"];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end
