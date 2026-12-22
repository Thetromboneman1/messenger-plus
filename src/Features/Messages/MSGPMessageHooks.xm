// Message history, inline. As each text row renders, its text, live styled bubble
// and any native edit history are recorded. Anti-revoke: when a message we have
// captured is unsent, the model and input report it as NOT tombstoned so the row
// keeps rendering as its normal bubble instead of switching to the tombstone
// provider; the original text is re-injected if the host blanked it, and a red
// trash mark is added beside the bubble. An edited message gets a pencil mark that
// opens the edit-history sheet. A message deleted before we saw it keeps
// Messenger's own tombstone. Host symbols verified against Messenger 591.

#import "MSGPEditHistoryController.h"
#import "MSGPMessageMemory.h"
#import "MSGPPrefs.h"
#import "MSGPResources.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <ImageIO/ImageIO.h>
#import <QuickLook/QuickLook.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>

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
- (BOOL)isUnsent;
- (BOOL)isTombstoned;
- (BOOL)isNoteTombstoned;
- (BOOL)isMediaGapTombstoned;
- (BOOL)isSpectraTombstoned;
- (id)attachments;
- (BOOL)hasAttachment;
- (BOOL)hasXmaAttachment;
- (id)reactions;
- (BOOL)hasReactions;
- (id)editHistories;
- (int)messageRenderingType;
- (int)messageType;
@end

// Attachment element of -[MSGTempMessageListItemModel attachments]. Getters
// verified against Messenger 591 (LightSpeedCore). All URL getters return an
// NSString (the DB column), so each is read through MSGPAttrStr.
@interface MSGTempMessageAttachmentListItemModel : NSObject
- (id)imageUrl;
- (id)imageUrlFallback;
- (id)previewUrl;
- (id)previewUrlFallback;
- (id)playableUrl;
- (id)playableUrlFallback;
- (id)localPlayableUrl;
- (id)playableUrlMimeType;
- (id)mimeType;
- (id)waveformData;
@end

@interface MSGMessageRowComponentInput : NSObject
@property (readonly, nonatomic) MSGTempMessageListItemModel *message;
@property (readonly, nonatomic) NSAttributedString *messageBody;
@property (readonly, nonatomic) BOOL isTombstonedMessage;
@end

@interface MSGMessageRowTextViewModel : NSObject
@property (readonly, nonatomic) NSString *offlineThreadingId;
@end

// Return of -[MSGMessageRowTextComponentProvider measureForViewModel:...]; an
// MSGModel whose fields are read/written by index (preferredSize is field 0,
// verified live in 591). The row height derives from preferredSize + margins.
@interface MSGMessageRowBodyComponentSizeResult : NSObject <NSCopying>
- (CGSize)preferredSize;
- (CGSize)minSize;
- (CGSize)CGSizeValueAtFieldIndex:(NSUInteger)index;
- (void)setCGSizeValue:(CGSize)value forFieldIndex:(NSUInteger)index;
@end

@interface MSGMessageRowCell : UICollectionViewCell
@end

static char kMSGPVersionsKey;
static char kMSGPTargetKey;
static char kMSGPRowKey;                        // message key stashed on a view model
static const NSInteger kMSGPMarksTag = 0x6567910;
static const NSInteger kMSGPMediaTapTag = 0x6567911;

// Re-entrancy guard. Our getter hooks and MSGPCaptureRouting read other hooked
// getters on self (and the host getters read each other internally), which would
// recurse forever. While any of our model getters is running on this thread, a
// nested hooked getter returns the real value (%orig) and skips our logic, so only
// the top-level read the host uses for routing and measure is substituted.
static __thread int gMSGPGetterDepth = 0;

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

// The stable message id is preferred so a lookup survives otid changes and restart.
static NSString *MSGPKeyFor(MSGTempMessageListItemModel *m) {
    NSString *mid = MSGPStr([m messageId]);
    return mid.length ? mid : MSGPStr([m offlineThreadingId]);
}

// An NSString-returning, no-argument getter on an attachment, or nil.
static NSString *MSGPAttrStr(id a, SEL sel) {
    if (![a respondsToSelector:sel]) return nil;
    id v = ((id (*)(id, SEL))objc_msgSend)(a, sel);
    return [v isKindOfClass:NSString.class] ? v : nil;
}

// Bubble text for a media message restored after a restart, where the live
// attachment is gone and only the saved file remains.
static NSString *MSGPMediaPlaceholder(NSString *type) {
    if ([type isEqualToString:@"video"]) return MSGPL(@"media.deleted.video");
    if ([type isEqualToString:@"voice"]) return MSGPL(@"media.deleted.voice");
    return MSGPL(@"media.deleted.photo");
}

// Anti-delete stands on its own: edit history and anti-delete share one capture
// and store, so either being on means messages must be recorded.
static BOOL MSGPArchiveOn(void) {
    return MSGPEnabled(MSGPKeyHistoryEnabled) || MSGPEnabled(MSGPKeyKeepUnsent);
}

static BOOL MSGPKeepDeletedOn(void) {
    return MSGPEnabled(MSGPKeyKeepUnsent);
}

// A deleted message is kept (not shown as a tombstone) only when we actually hold
// its content: the original text, or a real media snapshot. A routing-only
// snapshot is NOT content; keeping on that alone would suppress the native "X
// deleted a message" tombstone and leave an empty, invisible row in its place.
static BOOL MSGPShouldKeepDeleted(MSGTempMessageListItemModel *m) {
    if (!MSGPKeepDeletedOn() || !m) return NO;
    [MSGPMessageMemory.shared setActiveAccountUid:[m viewerId]];
    NSString *key = MSGPKeyFor(m);
    if (!key.length) return NO;
    BOOL hasContent = [MSGPMessageMemory.shared originalForKey:key].length > 0
        || [[MSGPMessageMemory.shared snapshotValueForField:@"attachments" key:key] count] > 0
        || [MSGPMessageMemory.shared hasMediaForKey:key];
    if (!hasContent) {
        MSGPDiag(@"history", @"deleted but no content held key=%@ (native tombstone)", key);
        return NO;
    }
    [MSGPMessageMemory.shared markDeletedKey:key];
    MSGPDiag(@"history", @"keep-deleted key=%@", key);
    return YES;
}

// The host's raw tombstone/unsent state. Only valid from inside one of our getter
// hooks (gMSGPGetterDepth > 0), where every flag getter returns %orig instead of
// our override, so this reads the message as the app sees it.
static BOOL MSGPAlive(MSGTempMessageListItemModel *m) {
    return ![m isUnsent] && ![m isTombstoned] && ![m isSpectraTombstoned]
        && ![m isNoteTombstoned] && ![m isMediaGapTombstoned];
}

// Snapshot a live content object once while the message is alive. Once it is
// deleted the host hands back a fallback placeholder (e.g. a "deleted media"
// attachment that is non-empty but holds nothing), so never snapshot that, and
// prefer our real snapshot over it. With no snapshot the host value stands, so an
// uncaptured deletion keeps the native tombstone. Content-type agnostic:
// attachments, reactions, the edit-history array.
static id MSGPRestoreObject(MSGTempMessageListItemModel *m, id orig, NSString *field) {
    if (!MSGPArchiveOn()) return orig;
    NSString *key = MSGPKeyFor(m);
    if (MSGPAlive(m)) {
        if ([orig count]) [MSGPMessageMemory.shared snapshotValue:orig field:field key:key];
        return orig;
    }
    if (MSGPKeepDeletedOn()) {
        id snap = [MSGPMessageMemory.shared snapshotValueForField:field key:key];
        if ([snap count]) return snap;
    }
    return orig;
}

// Routing fields are captured at a known-alive moment (MSGPCaptureRouting) rather
// than inside these getters, so a tombstoned value is never snapshotted whatever
// order the getters are read in. These only restore.
static BOOL MSGPRestoreHas(MSGTempMessageListItemModel *m, BOOL real, NSString *field) {
    if (!MSGPArchiveOn()) return real;
    NSString *key = MSGPKeyFor(m);
    if (MSGPKeepDeletedOn() && [MSGPMessageMemory.shared isDeletedKey:key]) {
        return [[MSGPMessageMemory.shared snapshotValueForField:field key:key] boolValue];
    }
    return real;
}

// Once deleted, return the captured routing type, or 0 (text) when we kept only
// persisted text, so the spec builder picks the text body (content-sized) rather
// than a fixed-width attachment/XMA one.
static int MSGPRestoreType(MSGTempMessageListItemModel *m, int real, NSString *field) {
    if (!MSGPArchiveOn()) return real;
    NSString *key = MSGPKeyFor(m);
    if (MSGPKeepDeletedOn() && [MSGPMessageMemory.shared isDeletedKey:key]) {
        NSNumber *s = [MSGPMessageMemory.shared snapshotValueForField:field key:key];
        return s ? s.intValue : 0;
    }
    return real;
}

// Snapshots the live routing type and attachment flags while the message still has
// content, so the restore above can rebuild the original body component.
static void MSGPCaptureRouting(MSGTempMessageListItemModel *m, NSString *key) {
    if (!key.length) return;
    [MSGPMessageMemory.shared snapshotValue:@([m messageRenderingType]) field:@"rtype" key:key];
    [MSGPMessageMemory.shared snapshotValue:@([m messageType]) field:@"mtype" key:key];
    [MSGPMessageMemory.shared snapshotValue:@((BOOL)[m hasAttachment]) field:@"hasAttachment" key:key];
    [MSGPMessageMemory.shared snapshotValue:@((BOOL)[m hasXmaAttachment]) field:@"hasXma" key:key];
}

// While a media message is alive, copy or download its bytes to disk so a later
// deletion survives a restart (the object snapshot above is lost on restart).
// Classify by mime and which URL is present; prefer a local file (cheap copy)
// over a network fetch. Remote-only video would be a heavy download, so only its
// still preview is kept. The store dedups, so calling on every render is cheap.
static void MSGPCaptureMedia(id attachments, NSString *key) {
    if (!MSGPKeepDeletedOn() || !key.length) return;
    if (![attachments isKindOfClass:NSArray.class]) return;
    if ([MSGPMessageMemory.shared hasMediaForKey:key]) return;
    for (id a in (NSArray *)attachments) {
        NSString *localPlayable = MSGPAttrStr(a, @selector(localPlayableUrl));
        NSString *playable = MSGPAttrStr(a, @selector(playableUrl)) ?: MSGPAttrStr(a, @selector(playableUrlFallback));
        NSString *playMime = MSGPAttrStr(a, @selector(playableUrlMimeType)) ?: MSGPAttrStr(a, @selector(mimeType));
        NSString *image = MSGPAttrStr(a, @selector(imageUrl)) ?: MSGPAttrStr(a, @selector(imageUrlFallback));
        NSString *preview = MSGPAttrStr(a, @selector(previewUrl)) ?: MSGPAttrStr(a, @selector(previewUrlFallback));
        BOOL hasWaveform = [a respondsToSelector:@selector(waveformData)]
            && ((id (*)(id, SEL))objc_msgSend)(a, @selector(waveformData));
        BOOL playableExists = localPlayable.length || playable.length;

        if (playableExists && (hasWaveform || [playMime hasPrefix:@"audio"])) {
            [MSGPMessageMemory.shared archiveMediaForKey:key type:@"voice" extension:@"m4a"
                localPath:localPlayable remoteURL:playable];
            return;
        }
        if (playableExists) {   // video
            if (localPlayable.length) {
                [MSGPMessageMemory.shared archiveMediaForKey:key type:@"video" extension:@"mp4"
                    localPath:localPlayable remoteURL:nil];
                return;
            }
            NSString *still = preview ?: image;
            if (still.length) {
                [MSGPMessageMemory.shared archiveMediaForKey:key type:@"video" extension:@"jpg"
                    localPath:nil remoteURL:still];
                return;
            }
        }
        NSString *photo = image ?: preview;
        if (photo.length) {
            [MSGPMessageMemory.shared archiveMediaForKey:key type:@"photo" extension:@"jpg"
                localPath:nil remoteURL:photo];
            return;
        }
    }
}

#pragma mark - Capture

static void MSGPCapture(MSGMessageRowComponentInput *input) {
    MSGTempMessageListItemModel *m = input.message;
    if (!m) return;
    [MSGPMessageMemory.shared setActiveAccountUid:[m viewerId]];
    NSString *mid = MSGPStr([m messageId]);
    NSString *otid = MSGPStr([m offlineThreadingId]);
    if (mid.length && otid.length) [MSGPMessageMemory.shared registerAlias:otid canonical:mid];
    NSString *key = mid.length ? mid : otid;
    if (!key.length) return;
    // Once a message is known deleted its original and versions are already stored;
    // recording again (now that -text returns our injected original) would wrongly
    // append a version.
    if ([MSGPMessageMemory.shared isDeletedKey:key]) return;

    MSGPCaptureRouting(m, key);   // alive: record the routing type + attachment flags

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

#pragma mark - Marks (trash for deleted, pencil for edited)

// One QuickLook item: previews photo, video and voice from a local file.
@interface MSGPMediaViewer : NSObject <QLPreviewControllerDataSource>
@property (nonatomic, copy) NSString *path;
@end
@implementation MSGPMediaViewer
- (NSInteger)numberOfPreviewItemsInPreviewController:(QLPreviewController *)c { return self.path.length ? 1 : 0; }
- (id<QLPreviewItem>)previewController:(QLPreviewController *)c previewItemAtIndex:(NSInteger)i {
    return [NSURL fileURLWithPath:self.path];
}
@end

static UIViewController *MSGPTopVC(void) {
    UIWindow *key = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) { key = w; break; }
        }
        if (key) break;
    }
    UIViewController *vc = key.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

@interface MSGPMarkerTarget : NSObject
+ (instancetype)shared;
- (void)editTapped:(UIButton *)sender;
- (void)mediaTapped:(UIButton *)sender;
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
    MSGPDiag(@"history", @"pencil tapped, %lu versions", (unsigned long)versions.count);
    if (versions.count) [MSGPEditHistoryController presentForVersions:versions];
}
- (void)mediaTapped:(UIButton *)sender {
    NSString *path = [MSGPMessageMemory.shared mediaPathForKey:objc_getAssociatedObject(sender, &kMSGPRowKey)];
    if (!path.length) return;
    static MSGPMediaViewer *viewer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ viewer = [MSGPMediaViewer new]; });
    viewer.path = path;
    QLPreviewController *ql = [QLPreviewController new];
    ql.dataSource = viewer;
    [MSGPTopVC() presentViewController:ql animated:YES completion:nil];
}
@end

static const CGFloat kMSGPMarkGap = 8;

// The marks sit beside the bubble, OUTSIDE it. A subview outside its superview's
// bounds does not receive touches, so they are hosted on the row cell's full-width
// content view (and only positioned relative to the bubble), which keeps them
// tappable.
static UIView *MSGPMarksHost(UIView *view) {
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

// The real, content-sized bubble inside the component view. The component view
// reserves the whole row width, so its trailing edge sits far from a short bubble;
// the mark must track this named subview to stay against the bubble.
static UIView *MSGPFindBubble(UIView *root) {
    for (UIView *sub in root.subviews) {
        if ([NSStringFromClass(sub.class) isEqualToString:@"MSGMessageBubbleView"]) return sub;
        UIView *found = MSGPFindBubble(sub);
        if (found) return found;
    }
    return nil;
}

// The message key for a row: the one stashed on the view model when it was built
// (works for any row type), falling back to the text view model's otid.
static NSString *MSGPRowKey(id viewModel) {
    NSString *key = objc_getAssociatedObject(viewModel, &kMSGPRowKey);
    if (key.length) return key;
    return [viewModel respondsToSelector:@selector(offlineThreadingId)]
        ? [(MSGMessageRowTextViewModel *)viewModel offlineThreadingId] : nil;
}

static void MSGPApplyMarks(UIView *view, id viewModel) {
    if (![view isKindOfClass:UIView.class]) return;
    NSString *otid = MSGPRowKey(viewModel);
    BOOL deleted = MSGPKeepDeletedOn() && [MSGPMessageMemory.shared isDeletedKey:otid];
    NSArray<MSGPEditEntry *> *versions = (MSGPEnabled(MSGPKeyHistoryEnabled) && MSGPEnabled(MSGPKeyHistoryKeepEdits))
        ? [MSGPMessageMemory.shared versionsForKey:otid] : @[];
    BOOL edited = versions.count > 1;

    UIView *host = MSGPMarksHost(view);
    UIView *bubble = MSGPFindBubble(host);
    UIStackView *stack = (UIStackView *)[host viewWithTag:kMSGPMarksTag];
    if ((!deleted && !edited) || !bubble) { [stack removeFromSuperview]; return; }
    // Rebuild if the cell was reused for a different bubble (stale anchor).
    if (stack && objc_getAssociatedObject(stack, &kMSGPTargetKey) != view) { [stack removeFromSuperview]; stack = nil; }
    if (!stack) {
        UIImageSymbolConfiguration *cfg =
            [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold];
        UIImageView *trash = [[UIImageView alloc] initWithImage:
            [UIImage systemImageNamed:@"trash.fill" withConfiguration:cfg]];
        trash.tintColor = UIColor.systemRedColor;
        trash.contentMode = UIViewContentModeScaleAspectFit;
        trash.tag = 1;
        [trash.widthAnchor constraintEqualToConstant:20].active = YES;
        [trash.heightAnchor constraintEqualToConstant:20].active = YES;

        UIButton *pencil = [UIButton buttonWithType:UIButtonTypeSystem];
        pencil.tag = 2;
        pencil.tintColor = UIColor.secondaryLabelColor;
        [pencil setImage:[UIImage systemImageNamed:@"clock.arrow.circlepath" withConfiguration:cfg]
                forState:UIControlStateNormal];
        [pencil addTarget:MSGPMarkerTarget.shared action:@selector(editTapped:)
         forControlEvents:UIControlEventTouchUpInside];
        [pencil.widthAnchor constraintEqualToConstant:24].active = YES;
        [pencil.heightAnchor constraintEqualToConstant:24].active = YES;

        stack = [[UIStackView alloc] initWithArrangedSubviews:@[ trash, pencil ]];
        stack.tag = kMSGPMarksTag;
        stack.axis = UILayoutConstraintAxisHorizontal;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 8;
        stack.translatesAutoresizingMaskIntoConstraints = YES;
        objc_setAssociatedObject(stack, &kMSGPTargetKey, view, OBJC_ASSOCIATION_ASSIGN);
        [host addSubview:stack];
    }
    [host bringSubviewToFront:stack];
    ((UIView *)[stack viewWithTag:1]).hidden = !deleted;
    UIButton *pencil = (UIButton *)[stack viewWithTag:2];
    pencil.hidden = !edited;
    objc_setAssociatedObject(pencil, &kMSGPVersionsKey, versions, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // Position with an explicit frame from the bubble's real rect, not Auto Layout
    // to the component view (whose trailing edge is the full row width). An incoming
    // bubble sits on the left, so the mark goes on its right; an outgoing one on the
    // right, so the mark on its left.
    CGSize size = [stack systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    CGRect pill = [bubble convertRect:bubble.bounds toView:host];
    CGFloat w = CGRectGetWidth(host.bounds);
    BOOL outgoing = CGRectGetMidX(pill) > w * 0.5;
    CGFloat x = outgoing ? CGRectGetMinX(pill) - kMSGPMarkGap - size.width
                         : CGRectGetMaxX(pill) + kMSGPMarkGap;
    x = MAX(4, MIN(x, w - size.width - 4));
    stack.frame = CGRectMake(x, CGRectGetMidY(pill) - size.height / 2, size.width, size.height);
}

// Stashes the row's message key on the view model so MSGPApplyMarks and the media
// tap can find it without depending on the (per-row-type) view model class.
static void MSGPStashKey(id viewModel, MSGMessageRowComponentInput *input) {
    if (!viewModel || ![input respondsToSelector:@selector(message)]) return;
    NSString *key = MSGPKeyFor(input.message);
    if (key.length) objc_setAssociatedObject(viewModel, &kMSGPRowKey, key, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Pixel dimensions of a saved image, read from its header (no decode), cached by
// path. measure can run on a background layout thread, so the cache is locked.
static CGSize MSGPImagePixelSize(NSString *path) {
    static NSMutableDictionary<NSString *, NSValue *> *cache;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });
    os_unfair_lock_lock(&lock);
    NSValue *hit = cache[path];
    os_unfair_lock_unlock(&lock);
    if (hit) return hit.CGSizeValue;

    CGSize size = CGSizeZero;
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (src) {
        NSDictionary *p = (__bridge_transfer NSDictionary *)CGImageSourceCopyPropertiesAtIndex(src, 0, NULL);
        CFRelease(src);
        size = CGSizeMake([p[(id)kCGImagePropertyPixelWidth] doubleValue],
                          [p[(id)kCGImagePropertyPixelHeight] doubleValue]);
    }
    os_unfair_lock_lock(&lock);
    cache[path] = [NSValue valueWithCGSize:size];
    os_unfair_lock_unlock(&lock);
    return size;
}

// The chat-photo size a restored photo/video row should take: the saved image's
// aspect, capped to a sensible box. CGSizeZero means "not a restored media row",
// so the host's own text measure stands.
static const CGFloat kMSGPMediaMaxW = 220;
static const CGFloat kMSGPMediaMaxH = 280;
static CGSize MSGPRestoredMediaSize(id viewModel) {
    if (!MSGPKeepDeletedOn()) return CGSizeZero;
    NSString *key = MSGPRowKey(viewModel);
    if (!key.length || ![MSGPMessageMemory.shared isDeletedKey:key]) return CGSizeZero;
    NSString *type = [MSGPMessageMemory.shared mediaTypeForKey:key];
    if (!([type isEqualToString:@"photo"] || [type isEqualToString:@"video"])) return CGSizeZero;
    if ([[MSGPMessageMemory.shared snapshotValueForField:@"attachments" key:key] count]) return CGSizeZero;
    NSString *path = [MSGPMessageMemory.shared mediaPathForKey:key];
    if (!path.length) return CGSizeZero;
    CGSize px = MSGPImagePixelSize(path);
    if (px.width < 1 || px.height < 1) return CGSizeZero;
    CGFloat w = kMSGPMediaMaxW, h = w * px.height / px.width;
    if (h > kMSGPMediaMaxH) { h = kMSGPMediaMaxH; w = h * px.width / px.height; }
    return CGSizeMake(round(w), round(h));
}

// Loads the saved photo/still into the preview once per key, off the main thread
// (the saved file can be full size, so never decode it on every render).
static void MSGPLoadPreview(UIImageView *iv, NSString *key) {
    if ([objc_getAssociatedObject(iv, &kMSGPRowKey) isEqualToString:key] && iv.image) return;
    objc_setAssociatedObject(iv, &kMSGPRowKey, key, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    iv.image = nil;
    NSString *path = [MSGPMessageMemory.shared mediaPathForKey:key];
    if (!path.length) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        UIImage *img = [UIImage imageWithContentsOfFile:path];
        if (!img) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([objc_getAssociatedObject(iv, &kMSGPRowKey) isEqualToString:key]) iv.image = img;
        });
    });
}

// A media deletion kept across a restart renders as a plain text placeholder
// bubble (the live attachment is gone); overlay a button across the bubble that
// shows the saved photo/still inline and opens the full file on a tap. Voice has
// no image, so the overlay stays transparent over its text placeholder. Added only
// when there is no live attachment snapshot (in-session media renders natively).
static void MSGPApplyMediaTap(UIView *view, id viewModel) {
    if (![view isKindOfClass:UIView.class]) return;
    NSString *key = MSGPRowKey(viewModel);
    BOOL show = MSGPKeepDeletedOn() && key.length
        && [MSGPMessageMemory.shared isDeletedKey:key]
        && [MSGPMessageMemory.shared hasMediaForKey:key]
        && ![[MSGPMessageMemory.shared snapshotValueForField:@"attachments" key:key] count];

    UIView *host = MSGPMarksHost(view);
    UIView *bubble = MSGPFindBubble(host);
    UIButton *tap = (UIButton *)[host viewWithTag:kMSGPMediaTapTag];
    if (!show || !bubble) { [tap removeFromSuperview]; return; }
    if (tap && objc_getAssociatedObject(tap, &kMSGPTargetKey) != view) { [tap removeFromSuperview]; tap = nil; }
    if (!tap) {
        tap = [UIButton buttonWithType:UIButtonTypeCustom];
        tap.tag = kMSGPMediaTapTag;
        tap.translatesAutoresizingMaskIntoConstraints = YES;
        tap.clipsToBounds = YES;
        tap.layer.cornerRadius = 14;
        [tap addTarget:MSGPMarkerTarget.shared action:@selector(mediaTapped:)
         forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(tap, &kMSGPTargetKey, view, OBJC_ASSOCIATION_ASSIGN);
        UIImageView *iv = [UIImageView new];
        iv.tag = 1;
        iv.contentMode = UIViewContentModeScaleAspectFill;
        iv.clipsToBounds = YES;
        [tap addSubview:iv];
        [host addSubview:tap];
    }
    objc_setAssociatedObject(tap, &kMSGPRowKey, key, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [host bringSubviewToFront:tap];
    tap.frame = [bubble convertRect:bubble.bounds toView:host];
    UIImageView *iv = (UIImageView *)[tap viewWithTag:1];
    iv.frame = tap.bounds;
    NSString *type = [MSGPMessageMemory.shared mediaTypeForKey:key];
    BOOL hasImage = [type isEqualToString:@"photo"] || [type isEqualToString:@"video"];
    iv.hidden = !hasImage;
    if (hasImage) MSGPLoadPreview(iv, key);
}

#pragma mark - Hooks

%group MSGPMessages

// Anti-revoke, content-type agnostic: a kept message reports itself as not deleted
// and returns its captured content from every content getter, so the row is BUILT
// from scratch as a normal bubble (correct routing and content-sized width) rather
// than patched after the fact.
%hook MSGTempMessageListItemModel
- (BOOL)isUnsent {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    BOOL result = %orig;
    if (result) { MSGP_GUARD(@"history", { if (MSGPShouldKeepDeleted(self)) result = NO; }); }
    gMSGPGetterDepth--;
    return result;
}
- (BOOL)isTombstoned {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    BOOL result = %orig;
    if (result) { MSGP_GUARD(@"history", { if (MSGPShouldKeepDeleted(self)) result = NO; }); }
    gMSGPGetterDepth--;
    return result;
}
- (BOOL)isNoteTombstoned {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    BOOL result = %orig;
    if (result) { MSGP_GUARD(@"history", { if (MSGPShouldKeepDeleted(self)) result = NO; }); }
    gMSGPGetterDepth--;
    return result;
}
- (BOOL)isMediaGapTombstoned {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    BOOL result = %orig;
    if (result) { MSGP_GUARD(@"history", { if (MSGPShouldKeepDeleted(self)) result = NO; }); }
    gMSGPGetterDepth--;
    return result;
}
- (BOOL)isSpectraTombstoned {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    BOOL result = %orig;
    if (result) { MSGP_GUARD(@"history", { if (MSGPShouldKeepDeleted(self)) result = NO; }); }
    gMSGPGetterDepth--;
    return result;
}
// The rendered bubble is built from this text. When an unsend blanked it and we
// hold the original, return the original so the kept row fills instead of empty.
// Only for a deleted message: a live message with empty text (e.g. media) must
// keep its own empty text, or a background-captured original would wrongly fill it.
- (id)text {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    id result = %orig;
    MSGP_GUARD(@"history", {
        if (![result length] && MSGPKeepDeletedOn() && !MSGPAlive(self)) {
            [MSGPMessageMemory.shared setActiveAccountUid:[self viewerId]];
            NSString *key = MSGPKeyFor(self);
            // Skip when we hold the real media: a captured text ("Sent a photo." from
            // a media push) must not stand in for it. The snapshot exists only for
            // media we saw alive, so a deleted text message still restores here.
            BOOL haveMedia = [[MSGPMessageMemory.shared snapshotValueForField:@"attachments" key:key] count] > 0;
            NSString *o = haveMedia ? nil : [MSGPMessageMemory.shared originalForKey:key];
            if (o.length) {
                [MSGPMessageMemory.shared markDeletedKey:key];
                MSGPDiag(@"history", @"text-fill key=%@ len=%lu", key, (unsigned long)o.length);
                result = o;
            } else if (!haveMedia && [MSGPMessageMemory.shared hasMediaForKey:key]) {
                // Media deleted and kept, but no live attachment snapshot (restart):
                // the row can only render as a small text bubble, so stand in with the
                // media type. A tap overlay (added on updateView) opens the saved file.
                [MSGPMessageMemory.shared markDeletedKey:key];
                result = MSGPMediaPlaceholder([MSGPMessageMemory.shared mediaTypeForKey:key]);
                MSGPDiag(@"history", @"media-placeholder key=%@", key);
            }
        }
    });
    gMSGPGetterDepth--;
    return result;
}
- (id)attachments {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    id result = %orig;
    MSGP_GUARD(@"history", {
        if (MSGPArchiveOn() && MSGPAlive(self) && [result count]) {
            NSString *key = MSGPKeyFor(self);
            MSGPCaptureRouting(self, key);
            MSGPCaptureMedia(result, key);
        }
        result = MSGPRestoreObject(self, result, @"attachments");
    });
    gMSGPGetterDepth--;
    return result;
}
- (id)reactions {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    id result = %orig;
    MSGP_GUARD(@"history", { result = MSGPRestoreObject(self, result, @"reactions"); });
    gMSGPGetterDepth--;
    return result;
}
- (id)editHistories {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    id result = %orig;
    MSGP_GUARD(@"history", { result = MSGPRestoreObject(self, result, @"editHistories"); });
    gMSGPGetterDepth--;
    return result;
}
- (BOOL)hasAttachment {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    BOOL result = %orig;
    MSGP_GUARD(@"history", { result = MSGPRestoreHas(self, result, @"hasAttachment"); });
    gMSGPGetterDepth--;
    return result;
}
- (BOOL)hasXmaAttachment {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    BOOL result = %orig;
    MSGP_GUARD(@"history", { result = MSGPRestoreHas(self, result, @"hasXma"); });
    gMSGPGetterDepth--;
    return result;
}
- (BOOL)hasReactions {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    BOOL result = %orig;
    MSGP_GUARD(@"history", { result = MSGPRestoreHas(self, result, @"hasReactions"); });
    gMSGPGetterDepth--;
    return result;
}
- (int)messageRenderingType {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    int result = %orig;
    MSGP_GUARD(@"history", { result = MSGPRestoreType(self, result, @"rtype"); });
    gMSGPGetterDepth--;
    return result;
}
- (int)messageType {
    if (gMSGPGetterDepth) return %orig;
    gMSGPGetterDepth++;
    int result = %orig;
    MSGP_GUARD(@"history", { result = MSGPRestoreType(self, result, @"mtype"); });
    gMSGPGetterDepth--;
    return result;
}
%end

%hook MSGMessageRowComponentInput
- (BOOL)isTombstonedMessage {
    BOOL real = %orig;
    if (real) { MSGP_GUARD(@"history", { if (MSGPShouldKeepDeleted(self.message)) return NO; }); }
    return real;
}
%end

%hook MSGMessageRowTextComponentProvider
- (id)viewModelForInput:(id)input listLevelData:(id)data {
    id vm = %orig;
    MSGP_GUARD(@"history", { if (MSGPArchiveOn()) { MSGPCapture(input); MSGPStashKey(vm, input); } });
    return vm;
}
// Size a restored photo/video row to the saved image so it renders at chat-photo
// size, not the one-line text box. Only that row changes: text and every other
// row return %orig untouched. Copy the result (verified to be independent) and
// overwrite preferredSize/minSize by field index, guarding the index against a
// future field-order change so a mismatch simply keeps the host's size.
- (id)measureForViewModel:(id)viewModel constrainedSizeProperties:(id)props {
    id result = %orig;
    MSGP_GUARD(@"history", {
        CGSize target = MSGPArchiveOn() ? MSGPRestoredMediaSize(viewModel) : CGSizeZero;
        if ((target.width > 0)
            && [result isKindOfClass:objc_getClass("MSGMessageRowBodyComponentSizeResult")]
            && [result respondsToSelector:@selector(setCGSizeValue:forFieldIndex:)]) {
            MSGMessageRowBodyComponentSizeResult *r = [result copy];
            if (CGSizeEqualToSize([r CGSizeValueAtFieldIndex:0], [r preferredSize])) {
                [r setCGSizeValue:target forFieldIndex:0];
                if (CGSizeEqualToSize([r CGSizeValueAtFieldIndex:2], [r minSize]))
                    [r setCGSizeValue:target forFieldIndex:2];
                result = r;
            }
        }
    });
    return result;
}
- (void)updateView:(id)view viewModel:(id)viewModel bindingParams:(id)params {
    %orig;
    MSGP_GUARD(@"history", {
        if (MSGPArchiveOn()) { MSGPApplyMarks(view, viewModel); MSGPApplyMediaTap(view, viewModel); }
    });
}
%end

// Photos and videos render through this provider (not the text one), so the trash
// mark on an in-session kept media deletion is applied here too. Voice uses a
// separate Swift provider that is not hooked; see the report.
%hook MSGMessageRowMediaPreviewComponentProvider
- (id)viewModelForInput:(id)input listLevelData:(id)data {
    id vm = %orig;
    MSGP_GUARD(@"history", { if (MSGPArchiveOn()) MSGPStashKey(vm, input); });
    return vm;
}
- (void)updateView:(id)view viewModel:(id)viewModel bindingParams:(id)params {
    %orig;
    MSGP_GUARD(@"history", { if (MSGPArchiveOn()) MSGPApplyMarks(view, viewModel); });
}
%end

// A mark is hosted on the cell, not the text component, so a cell reused for a row
// that never runs the text provider (a like, a call log) keeps a stale mark. Clear
// it on reuse; the provider re-adds it for the next text row that needs one.
%hook MSGMessageRowCell
- (void)prepareForReuse {
    [[self viewWithTag:kMSGPMarksTag] removeFromSuperview];
    [[self viewWithTag:kMSGPMediaTapTag] removeFromSuperview];
    %orig;
}
%end

%end  // MSGPMessages

void MSGPInitMessagesHooks(void) {
    if (!objc_getClass("MSGMessageRowTextComponentProvider")) return;
    MSGP_ONCE(gMessages) {
        %init(MSGPMessages);
        // Fold in any messages the notification-service extension captured while the
        // app was backgrounded, each time the app comes forward.
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil
            usingBlock:^(NSNotification *note) { [MSGPMessageMemory.shared ingestPendingCaptures]; }];
        MSGPDiag(@"history", @"message history hooks installed");
    }
}
