// Message history, inline. As each text row renders, its text and any native
// edit history are recorded. A message that has more than one version gets a
// clock mark beside the bubble that opens the edit-history sheet. Host symbols
// verified against Messenger 589.

#import "MSGPEditHistoryController.h"
#import "MSGPMessageMemory.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <objc/runtime.h>

@protocol MBUIEditHistory <NSObject>
- (id)messageContent;
- (id)editTsMs;
@end

@interface MSGTempMessageListItemModel : NSObject
- (id)messageId;
- (id)offlineThreadingId;
- (id)text;
- (long long)timestampMs;
- (long long)viewerId;
- (id)editHistories;
@end

@interface MSGMessageRowComponentInput : NSObject
@property (readonly, nonatomic) MSGTempMessageListItemModel *message;
@property (readonly, nonatomic) NSAttributedString *messageBody;
@end

@interface MSGMessageRowTextViewModel : NSObject
@property (readonly, nonatomic) NSString *offlineThreadingId;
@end

static char kMSGPVersionsKey;
static const NSInteger kMSGPMarkTag = 0x6567910;

#pragma mark - Value helpers

static NSString *MSGPStr(id v) {
    if ([v isKindOfClass:NSString.class]) return v;
    if ([v isKindOfClass:NSNumber.class]) return [v stringValue];
    return nil;
}

static NSString *MSGPPlain(id v) {
    if ([v isKindOfClass:NSString.class]) return v;
    if ([v isKindOfClass:NSAttributedString.class]) return [(NSAttributedString *)v string];
    return nil;
}

#pragma mark - Capture

// Records each text row's current text and its native edit history as it renders,
// so a later tap can list every version.
static void MSGPCapture(MSGMessageRowComponentInput *input) {
    MSGTempMessageListItemModel *m = input.message;
    if (!m) return;
    [MSGPMessageMemory.shared setActiveAccountUid:[m viewerId]];
    NSString *mid = MSGPStr([m messageId]);
    NSString *otid = MSGPStr([m offlineThreadingId]);
    if (mid.length && otid.length) [MSGPMessageMemory.shared registerAlias:otid canonical:mid];
    NSString *key = mid.length ? mid : otid;
    if (!key.length) return;

    NSString *text = MSGPStr([m text]);
    if (!text.length) text = input.messageBody.string;

    NSMutableArray<MSGPEditEntry *> *edits = nil;
    id native = [m respondsToSelector:@selector(editHistories)] ? [m editHistories] : nil;
    if ([native isKindOfClass:NSArray.class] && [native count]) {
        edits = [NSMutableArray array];
        for (id<MBUIEditHistory> it in (NSArray *)native) {
            if (![it respondsToSelector:@selector(messageContent)]) continue;
            MSGPEditEntry *e = [MSGPEditEntry new];
            e.text = MSGPPlain([it messageContent]);
            e.timestampMs = [MSGPStr([it editTsMs]) longLongValue];
            if (e.text.length) [edits addObject:e];
        }
    }
    [MSGPMessageMemory.shared recordKey:key text:text
                            nativeEdits:edits timestampMs:[m timestampMs]];
}

#pragma mark - Edit mark

@interface MSGPMarkerTarget : NSObject
+ (instancetype)shared;
- (void)editTapped:(UIButton *)sender;
@end
@implementation MSGPMarkerTarget
+ (instancetype)shared {
    static MSGPMarkerTarget *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[self alloc] init]; });
    return shared;
}
- (void)editTapped:(UIButton *)sender {
    NSArray<MSGPEditEntry *> *versions = objc_getAssociatedObject(sender, &kMSGPVersionsKey);
    MSGPDiag(@"history", @"edit mark tapped, %lu versions", (unsigned long)versions.count);
    if (versions.count) [MSGPEditHistoryController presentForVersions:versions];
}
@end

// The mark sits beside the bubble, OUTSIDE it. A subview outside its superview's
// bounds does not receive touches, so it is hosted on the row cell's full-width
// content view (and only positioned relative to the bubble), which keeps it tappable.
static UIView *MSGPMarkHost(UIView *view) {
    UIView *host = view, *widest = view;
    while (host.superview) {
        host = host.superview;
        if ([host isKindOfClass:UITableViewCell.class]) return ((UITableViewCell *)host).contentView;
        if ([host isKindOfClass:UICollectionViewCell.class]) return ((UICollectionViewCell *)host).contentView;
        if ([NSStringFromClass(host.class) hasSuffix:@"Cell"]) return host;
        if (host.bounds.size.width > widest.bounds.size.width) widest = host;
    }
    return widest;
}

// The component view we are handed reserves the full available bubble width, so
// its trailing edge sits far from the visible, content-sized bubble. The real
// bubble is this named subview; anchoring to it keeps the mark against the bubble.
static UIView *MSGPFindBubble(UIView *root) {
    for (UIView *sub in root.subviews) {
        if ([NSStringFromClass(sub.class) isEqualToString:@"MSGMessageBubbleView"]) return sub;
        UIView *found = MSGPFindBubble(sub);
        if (found) return found;
    }
    return nil;
}

static const CGFloat kMSGPMarkSize = 24;
static const CGFloat kMSGPMarkGap = 8;

static void MSGPApplyMark(UIView *view, id viewModel) {
    if (![view isKindOfClass:UIView.class]) return;
    NSString *otid = [viewModel respondsToSelector:@selector(offlineThreadingId)]
        ? [(MSGMessageRowTextViewModel *)viewModel offlineThreadingId] : nil;
    NSArray<MSGPEditEntry *> *versions = MSGPEnabled(MSGPKeyHistoryKeepEdits)
        ? [MSGPMessageMemory.shared versionsForKey:otid] : @[];
    BOOL edited = versions.count > 1;

    UIView *host = MSGPMarkHost(view);
    UIView *bubble = MSGPFindBubble(host);
    UIButton *mark = (UIButton *)[host viewWithTag:kMSGPMarkTag];
    if (!edited || !bubble) { [mark removeFromSuperview]; return; }
    if (!mark) {
        UIImageSymbolConfiguration *cfg =
            [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold];
        mark = [UIButton buttonWithType:UIButtonTypeSystem];
        mark.tag = kMSGPMarkTag;
        mark.tintColor = UIColor.secondaryLabelColor;
        [mark setImage:[UIImage systemImageNamed:@"clock.arrow.circlepath" withConfiguration:cfg]
              forState:UIControlStateNormal];
        [mark addTarget:MSGPMarkerTarget.shared action:@selector(editTapped:)
         forControlEvents:UIControlEventTouchUpInside];
        [host addSubview:mark];
    }
    [host bringSubviewToFront:mark];
    objc_setAssociatedObject(mark, &kMSGPVersionsKey, versions, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // Position with an explicit frame rather than Auto Layout: Messenger's bubble
    // sits inside passthrough views that shift their bounds, which throws off a
    // constraint anchored to the bubble (it lands ~100pt out), but convertRect
    // still gives the true frame. An outgoing bubble is on the right, so the mark
    // goes on its left; an incoming bubble is on the left, so the mark on its right.
    CGRect pill = [bubble convertRect:bubble.bounds toView:host];
    CGFloat w = CGRectGetWidth(host.bounds);
    BOOL outgoing = CGRectGetMidX(pill) > w * 0.5;
    CGFloat x = outgoing ? CGRectGetMinX(pill) - kMSGPMarkGap - kMSGPMarkSize
                         : CGRectGetMaxX(pill) + kMSGPMarkGap;
    x = MAX(4, MIN(x, w - kMSGPMarkSize - 4));
    mark.frame = CGRectMake(x, CGRectGetMidY(pill) - kMSGPMarkSize / 2, kMSGPMarkSize, kMSGPMarkSize);
}

#pragma mark - Hooks

%group MSGPMessages

%hook MSGMessageRowTextComponentProvider
- (id)viewModelForInput:(id)input listLevelData:(id)data {
    id vm = %orig;
    MSGP_GUARD(@"history", { if (MSGPEnabled(MSGPKeyHistoryEnabled)) MSGPCapture(input); });
    return vm;
}
- (void)updateView:(id)view viewModel:(id)viewModel bindingParams:(id)params {
    %orig;
    MSGP_GUARD(@"history", { if (MSGPEnabled(MSGPKeyHistoryEnabled)) MSGPApplyMark(view, viewModel); });
}
%end

%end  // MSGPMessages

void MSGPInitMessagesHooks(void) {
    if (!objc_getClass("MSGMessageRowTextComponentProvider")) return;
    MSGP_ONCE(gMessages) {
        %init(MSGPMessages);
        MSGPDiag(@"history", @"message history hooks installed");
    }
}
