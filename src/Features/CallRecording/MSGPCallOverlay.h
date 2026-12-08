// The floating in-call control: a draggable pill in its own pass-through window
// above the call screen. It carries the record/stop button and the recording
// indicator (a red dot and the elapsed time), which is always shown while
// recording, never behind a preference.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface MSGPCallOverlay : NSObject

/// Shows the overlay for the current call. No-op when the master switch is off.
+ (void)show;

/// Hides and tears down the overlay.
+ (void)hide;

@end

NS_ASSUME_NONNULL_END
