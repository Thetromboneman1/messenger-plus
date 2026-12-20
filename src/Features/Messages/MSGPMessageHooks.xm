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
static char kMSGPTargetKey;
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

static void MSGPApplyMark(UIView *view, id viewModel) {
    if (![view isKindOfClass:UIView.class]) return;
    NSString *otid = [viewModel respondsToSelector:@selector(offlineThreadingId)]
        ? [(MSGMessageRowTextViewModel *)viewModel offlineThreadingId] : nil;
    NSArray<MSGPEditEntry *> *versions = MSGPEnabled(MSGPKeyHistoryKeepEdits)
        ? [MSGPMessageMemory.shared versionsForKey:otid] : @[];
    BOOL edited = versions.count > 1;

    UIView *host = MSGPMarkHost(view);
    UIButton *mark = (UIButton *)[host viewWithTag:kMSGPMarkTag];
    if (!edited) { [mark removeFromSuperview]; return; }
    // Rebuild if the cell was reused for a different bubble (stale anchor).
    if (mark && objc_getAssociatedObject(mark, &kMSGPTargetKey) != view) { [mark removeFromSuperview]; mark = nil; }
    if (!mark) {
        UIImageSymbolConfiguration *cfg =
            [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold];
        mark = [UIButton buttonWithType:UIButtonTypeSystem];
        mark.tag = kMSGPMarkTag;
        mark.tintColor = UIColor.secondaryLabelColor;
        mark.translatesAutoresizingMaskIntoConstraints = NO;
        [mark setImage:[UIImage systemImageNamed:@"clock.arrow.circlepath" withConfiguration:cfg]
              forState:UIControlStateNormal];
        [mark addTarget:MSGPMarkerTarget.shared action:@selector(editTapped:)
         forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(mark, &kMSGPTargetKey, view, OBJC_ASSOCIATION_ASSIGN);
        [host addSubview:mark];
        [NSLayoutConstraint activateConstraints:@[
            [mark.widthAnchor constraintEqualToConstant:24],
            [mark.heightAnchor constraintEqualToConstant:24],
            [mark.leadingAnchor constraintEqualToAnchor:view.trailingAnchor constant:8],
            [mark.centerYAnchor constraintEqualToAnchor:view.centerYAnchor],
            [mark.trailingAnchor constraintLessThanOrEqualToAnchor:host.trailingAnchor constant:-4],
        ]];
    }
    [host bringSubviewToFront:mark];
    objc_setAssociatedObject(mark, &kMSGPVersionsKey, versions, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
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
