// Private Messenger and UIKit interfaces the hooks bind to, resolved through the
// runtime. Type encodings are noted inline; only what the tree hooks is here.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Private UIKit

@interface UIResponder (MSGPPrivate)   // private UIKit, not Messenger's
- (nullable UIViewController *)_viewControllerForAncestor;
@end

#pragma mark - Settings entry

/// The settings entry point: name-stable, unlike the chat-list controller.
@interface MSGMessengerWordmarkView : UIView
@end

#pragma mark - HD photo upload

/// Swift. The only persisted HD store in the binary: HD is turned on here.
@interface _TtC21MSGStickyHDPreference21MSGStickyHDPreference : NSObject
+ (BOOL)isEnabledWithMailbox:(nullable id)mailbox;   // "B24@0:8@16"
@end

@interface LSVisualComposerViewController : UIViewController   // per-send path
- (BOOL)_shouldTranscodeInHd:(nullable id)arg;       // "B24@0:8@16"
@end

@interface MSGMediaEditorViewController : UIViewController
- (void)setTranscodeInHD:(BOOL)hd viewOnce:(BOOL)viewOnce;   // "v24@0:8B16B20"
@end

/// The chat's media viewer: the open gate, and the native save.
/// The URL a piece of media was loaded from: one bundle per quality.
@interface LSMediaURLInfoBundle : NSObject
@property (nonatomic, copy) NSURL *mediaURL;
@end

@interface LSMediaViewController : UIViewController
- (void)markViewOnceMessageAsOpened:(nullable id)message;   // "v24@0:8@16"
- (BOOL)canSaveMedia;                                       // "B16@0:8"
- (void)saveMediaWithDownloadProgressBlock:(nullable id)progress
                            completionBlock:(nullable id)completion;   // "v32@0:8@?16@?24"
@end

/// The shared container where a chat view-once is marked seen: the trigger the
/// per-media controllers do not carry.
@interface LSThreadMediaViewerBucketViewController : UIViewController
+ (void)_markMediaAsSeenForMailbox:(nullable id)mailbox mediaId:(nullable id)mediaId;
@end

#pragma mark - Screenshot notice

// Three observers on separate paths; MSGApplication's -_handleScreenshot, the
// v583 target, is gone in 589.

/// The in-chat "X took a screenshot" admin message.
@interface MSGMessageListViewController : UIViewController
- (void)_handleUserDidTakeScreenshot:(nullable id)notification;   // "v24@0:8@16"
@end

/// Every call button in the app; its inner control sends -handleButtonTap.
@interface LSRTCCallButton : UIView
@property (nonatomic, getter=isAudioCallButton) BOOL audioCallButton;  // video when NO
- (void)handleButtonTap;                                          // "v16@0:8"
@end

/// Voice / video call screen (RTCAndSpark); appear / disappear bracket a call.
@interface LSRTCCallViewController : UIViewController
- (void)viewDidAppear:(BOOL)animated;      // "v20@0:8B16"
- (void)viewDidDisappear:(BOOL)animated;   // "v20@0:8B16"
@end

/// In-call control row (RTCAndSpark); the record control sits above it.
@interface LSRTCDrawerControlsSectionView : UIView
- (void)layoutSubviews;
- (void)willMoveToWindow:(nullable UIWindow *)newWindow;
@end

/// Full-screen drawer host (RTCAndSpark); its hit test reaches the overflowing control.
@interface LSRTCDrawerView : UIView
- (nullable UIView *)hitTest:(CGPoint)point withEvent:(nullable UIEvent *)event;
@end

/// Hosts the call's controls (RTCAndSpark); the one call that shows/hides them.
@interface LSRTCOverlayViewController : UIViewController
- (void)setOverlayHidden:(BOOL)hidden animated:(BOOL)animated;
@end

/// Remote video render view (RTCAndSpark); frames arrive via renderFrame:cropType:.
/// frame is a C++ __RSVideoFrame*, so it is typed void * to keep ARC off it.
@interface LSVideoRenderIOSurfaceView : UIView
- (void)renderFrame:(void *)frame cropType:(NSInteger)cropType;
@end

@interface MSGEphemeralMediaViewController : UIViewController
- (void)_didCaptureContent;                                       // "v16@0:8"
- (void)_updateSeenStatusStoreForCurrentMedia;   // the chat open receipt, "v16@0:8"
@end

@interface LSMediaViewerViewController : UIViewController
- (void)_didCaptureContent;                                       // "v16@0:8"
@end

/// Builds the secure canvas that hides view-once media from capture; nil, the
/// app's own "disabled" path, leaves it on an ordinary view.
@interface MSGBlockScreenshotViewProvider : NSObject
+ (nullable id)createBlockScreenshotViewWithMailbox:(nullable id)mailbox;   // "@24@0:8@16"
@end

#pragma mark - Stories

@interface LSStoryBucketViewController : UIViewController
- (void)viewWillLayoutSubviews;
- (void)startTimer;
- (void)_addReplyBarViewController;
/// The replay store only: -startTimer fills the pending dictionary inline.
- (void)_recordPendingSeenStoryWithFeedEncodedID:(nullable id)feedEncodedID   // void, two objects in 589
                                        bucketID:(nullable id)bucketID;

/// The one void method that reaches the server; the app passes nil for the block.
- (void)_sendSeenStoryFeedEncodedIDs:(nullable id)idsByBucketID   // "v36@0:8@16@?24B32"
                     perBucketResult:(nullable id)perBucketResult
                 logsPersistExposure:(BOOL)logsPersistExposure;

// The three -viewWillDisappear: calls that drain the pending dictionary.
- (void)_sendPendingSeenStories;
- (void)_sendPendingSeenStoriesUntilAcknowledged;
- (void)_sendSeenStoryFeedEncodedIDsUntilAcknowledged:(nullable id)idsByBucketID;
- (void)_sendSeenFixesOwnerTestStoriesUntilAcknowledged;
@end

/// One card. Getters are synthesised on first send: never gate on respondsTo.
@interface MSGStoryViewerStoryMetadata : NSObject
@property (readonly, copy, nonatomic) NSString *feedEncodedID;
@property (readonly, copy, nonatomic) NSNumber *bucketID;   // a number, not the owner id
@end

@interface LSStoryBucketViewControllerBase : UIViewController
- (nullable MSGStoryViewerStoryMetadata *)currentStoryModel;   // nil out of range
- (void)startTimer;
/// isFromUserTap splits an automatic advance (NO) from a tap or swipe (YES).
- (void)_moveToNextStoryThreadWithMediaLoadCategory:(NSInteger)category   // long long in 589
                                      isFromUserTap:(BOOL)isFromUserTap;
- (void)videoDidPlayToEnd:(nullable id)notification;   // replay here to loop
@end

/// Its network terminals stay undeclared: an empty list still fires them.
@interface MSGStoryBucketsDataManager : NSObject
- (void)recordPendingSeenStoryIDs:(nullable id)storyIDs
                         bucketID:(nullable id)bucketID
                  isStoryPeekView:(BOOL)isStoryPeekView;
- (void)markStoriesAsSeenLocallyAndRetry:(nullable id)stories
                                bucketID:(nullable id)bucketID
                         isStoryPeekView:(BOOL)isStoryPeekView;
@end

#pragma mark - In-app browser

/// The sole Objective-C load funnel; redirects included. The rest is Swift.
@interface MSGWebViewController : UIViewController
- (void)willPresentWithIsReuse:(BOOL)reuse;          // "about to show", pre-load
- (nullable NSURL *)currentURLForSwift;              // "@16@0:8"
- (void)didPressCloseButton;                         // "v16@0:8"
@end

/// The thin bar above the story header, positioned by frame, not by safe area.
@interface LSStoryOverlayProgressIndicatorView : UIView
@end

#pragma mark - Chrome / tab bar

/// The menu's table, and a section heading that is an ordinary row, not a header.
@interface MSGContentSizeIgnoringTableView : UITableView
@end

@interface MSGListSectionHeaderView : UIView
@end

/// Messenger's own tab bar. Swift, hence the mangled runtime name.
@interface _TtC15MDSModernTabBar15MDSModernTabBar : UIView
@end

/// The floating Meta AI button, not a tab. Swift, hence the mangled name.
@interface _TtC12MSGMetaAIFAB12MSGMetaAIFAB : UIView
@end

NS_ASSUME_NONNULL_END
