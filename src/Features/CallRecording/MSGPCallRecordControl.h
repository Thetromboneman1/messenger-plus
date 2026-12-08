// The in-call record button. It lives in the call screen's own view tree, just
// above the leftmost control, rather than in a floating window, so it tracks the
// control row through layout and rotation. The elapsed time rides above it while
// recording; there is no separate indicator.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface MSGPCallRecordControl : UIButton

/// Adds one control to @c row's superview, anchored above @c row, aligned with
/// its leading edge. No-op when recording is off, the button is turned off, or
/// one is already installed there.
+ (void)installAboveRow:(UIView *)row;

@end

NS_ASSUME_NONNULL_END
