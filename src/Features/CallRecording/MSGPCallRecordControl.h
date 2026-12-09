// The in-call record button. It lives in the call screen's own view tree, just
// above the leftmost control, rather than in a floating window, so it tracks the
// control row through layout and rotation. The elapsed time rides above it while
// recording; there is no separate indicator.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface MSGPCallRecordControl : UIButton

/// Installs the control on @c row's stable drawer ancestor, pinned above the native
/// controls card and fading up into place. No-op when recording is off, the button is
/// turned off, or one is already live for this call.
+ (void)installAboveRow:(UIView *)row;

/// Slides the control straight down and fades it out when the native controls hide, in
/// step with the five buttons but without the card's sideways motion. installAboveRow
/// brings it back on the next show.
+ (void)controlsRowDidLeave;

/// Hit tests the live control for a point in @c view's coordinates, or nil if the point
/// misses it or it is faded out. The control sits outside the card's bounds, so the drawer
/// calls this to deliver touches the normal hit test would drop.
+ (nullable __kindof UIView *)hitTestControl:(CGPoint)point fromView:(UIView *)view;

@end

NS_ASSUME_NONNULL_END
