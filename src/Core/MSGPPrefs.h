// Preference store backed by the com.shajon.msgplus defaults suite, plus the
// MSGPEnabled() shorthand used throughout the hooks.

#import "MSGPlus.h"

NS_ASSUME_NONNULL_BEGIN

/// Preference store, backed by the @c com.shajon.msgplus suite.
///
/// Defaults are registered once at launch so an unset option reads as its
/// intended value rather than NO.
@interface MSGPPrefs : NSObject

@property (class, readonly) MSGPPrefs *shared;

- (BOOL)boolForKey:(NSString *)key;
- (void)setBool:(BOOL)value forKey:(NSString *)key;

- (double)doubleForKey:(NSString *)key;
- (void)setDouble:(double)value forKey:(NSString *)key;

- (nullable NSString *)stringForKey:(NSString *)key;
- (void)setString:(nullable NSString *)value forKey:(NSString *)key;

- (nullable NSData *)dataForKey:(NSString *)key;
- (void)setData:(nullable NSData *)value forKey:(NSString *)key;

/// Writes, synchronises, and posts @c MSGPSettingsDidChangeNotification.
- (void)commit;

/// Restores every option to its default, then commits.
- (void)resetToDefaults;

@end

/// Shorthand used throughout the hooks.
static inline BOOL MSGPEnabled(NSString *key) {
    return [MSGPPrefs.shared boolForKey:key];
}

NS_ASSUME_NONNULL_END
