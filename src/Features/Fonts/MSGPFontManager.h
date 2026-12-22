// Custom-font model: the active face and scale, the bundled catalogue, and the
// runtime import/registration of user .ttf/.otf files. The UIFont hooks in
// MSGPFontHooks.xm ask -applyToFont: for every font the app builds.

#import "MSGPlus.h"

NS_ASSUME_NONNULL_BEGIN

/// Keys in a catalogue / imported entry dictionary.
extern NSString *const MSGPFontDisplayKey;   // shown in the picker
extern NSString *const MSGPFontPSNameKey;    // passed to +[UIFont fontWithName:size:]

@interface MSGPFontManager : NSObject

@property (class, readonly) MSGPFontManager *shared;

/// The chokepoint transform. Returns @c original untouched when the feature is
/// off, when @c original is nil, or when called re-entrantly from our own font
/// building, so a disabled feature is zero behaviour change.
- (nullable UIFont *)applyToFont:(nullable UIFont *)original;

/// Registers every imported file with CoreText for this process, so the active
/// face resolves through +[UIFont fontWithName:size:]. Safe to call repeatedly.
- (void)registerImportedFonts;

/// Builds a named font with the hook bypassed, for the picker's own previews.
- (nullable UIFont *)rawFontWithName:(NSString *)psName size:(CGFloat)size;

#pragma mark Picker model

/// Faces that ship with iOS, so no font file travels with the tweak.
- (NSArray<NSDictionary *> *)bundledFonts;
- (NSArray<NSDictionary *> *)importedFonts;

/// Copies the file into our container, registers it, and reads its PostScript
/// name. Returns the entry on success, or nil with a short reason in @c error.
- (nullable NSDictionary *)importFontAtURL:(NSURL *)url error:(NSString *_Nullable *_Nullable)error;
- (void)deleteImportedFontWithPSName:(NSString *)psName;

#pragma mark Active selection

/// nil = Messenger's own face (scale may still apply).
- (nullable NSString *)activePSName;
- (void)setActivePSName:(nullable NSString *)psName;

/// The human name of the active face, or nil when none is chosen.
- (nullable NSString *)activeDisplayName;

/// Percent; 100 leaves the size unchanged.
- (double)scalePercent;
- (void)setScalePercent:(double)percent;

@end

NS_ASSUME_NONNULL_END
