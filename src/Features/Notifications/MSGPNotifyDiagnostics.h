// Why a notification arrived generic instead of carrying the sender's words.
// Messenger pushes silently and has its service extension rewrite the text;
// several things must hold for that, and every failure looks the same, so each
// is reported on its own. All of it is read from the running app.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Unknown is a question that could not be answered, not one that failed.
typedef NS_ENUM(NSInteger, MSGPNotifyState) {
    MSGPNotifyStateUnknown = 0,
    MSGPNotifyStatePass,
    MSGPNotifyStateFail,
};

@interface MSGPNotifyCheck : NSObject
@property (nonatomic, copy, readonly) NSString *title;    // localized
@property (nonatomic, copy, readonly) NSString *value;    // localized
@property (nonatomic, readonly) MSGPNotifyState state;
@property (nonatomic, copy, readonly) NSString *detail;   // the row's own page
@property (nonatomic, copy, readonly, nullable) NSArray<MSGPNotifyCheck *> *children;
- (instancetype)initWithTitle:(NSString *)title
                        value:(NSString *)value
                        state:(MSGPNotifyState)state
                       detail:(NSString *)detail
                     children:(nullable NSArray<MSGPNotifyCheck *> *)children;
@end

@interface MSGPNotifyDiagnostics : NSObject
/// In display order, cheap enough to call every time the page is built.
+ (NSArray<MSGPNotifyCheck *> *)checks;
/// Call when the page opens: Settings may have changed.
+ (void)refreshPermission;
/// The footer sentence, built from these same results.
+ (NSString *)summaryOf:(NSArray<MSGPNotifyCheck *> *)checks;
/// The whole report as JSON in a temporary file, for a bug report.
+ (nullable NSURL *)writeReportFile;
@end

NS_ASSUME_NONNULL_END
