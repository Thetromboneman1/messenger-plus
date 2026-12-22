// See MSGPFontManager.h.

#import "MSGPFontManager.h"
#import "MSGPPrefs.h"

#import <CoreText/CoreText.h>

NSString *const MSGPFontDisplayKey = @"display";
NSString *const MSGPFontPSNameKey = @"ps";

static NSString *const kFontsDirName = @"MessengerPlusFonts";
static const double kScaleMin = 50.0;
static const double kScaleMax = 200.0;

// Set while we build a font ourselves, so the UIFont hooks hand back the real
// face instead of recursing into another substitution.
static __thread BOOL gBuilding = NO;

@implementation MSGPFontManager

+ (MSGPFontManager *)shared {
    static MSGPFontManager *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[self alloc] init]; });
    return shared;
}

#pragma mark Transform

- (UIFont *)applyToFont:(UIFont *)original {
    if (!original || gBuilding) return original;
    if (!MSGPEnabled(MSGPKeyCustomFontEnabled)) return original;

    double scale = [self scalePercent] / 100.0;
    CGFloat size = original.pointSize * scale;
    NSString *ps = [self activePSName];

    gBuilding = YES;
    UIFont *result;
    if (ps.length) {
        result = [UIFont fontWithName:ps size:size];   // hooked, but the guard defers to %orig
    } else {
        // Scale only: -fontWithSize: keeps the weight and traits the app asked for.
        result = (fabs(scale - 1.0) < 0.001) ? original : [original fontWithSize:size];
    }
    gBuilding = NO;
    return result ?: original;
}

- (UIFont *)rawFontWithName:(NSString *)psName size:(CGFloat)size {
    gBuilding = YES;
    UIFont *font = [UIFont fontWithName:psName size:size];
    gBuilding = NO;
    return font;
}

#pragma mark Selection

- (NSString *)activePSName {
    return [MSGPPrefs.shared stringForKey:MSGPKeyCustomFontName];
}

- (void)setActivePSName:(NSString *)psName {
    [MSGPPrefs.shared setString:psName forKey:MSGPKeyCustomFontName];
    [MSGPPrefs.shared commit];
}

- (NSString *)activeDisplayName {
    NSString *ps = [self activePSName];
    if (ps.length == 0) return nil;
    for (NSDictionary *entry in [self.bundledFonts arrayByAddingObjectsFromArray:self.importedFonts]) {
        if ([entry[MSGPFontPSNameKey] isEqualToString:ps]) return entry[MSGPFontDisplayKey];
    }
    return ps;   // registered last session but file gone: still show something
}

- (double)scalePercent {
    double value = [MSGPPrefs.shared doubleForKey:MSGPKeyCustomFontScale];
    if (value < kScaleMin) return value <= 0 ? 100.0 : kScaleMin;
    return value > kScaleMax ? kScaleMax : value;
}

- (void)setScalePercent:(double)percent {
    if (percent < kScaleMin) percent = kScaleMin;
    else if (percent > kScaleMax) percent = kScaleMax;
    [MSGPPrefs.shared setDouble:percent forKey:MSGPKeyCustomFontScale];
    [MSGPPrefs.shared commit];
}

#pragma mark Catalogue

// PostScript names that exist on every supported iOS, so the picker offers ready
// faces without a font file shipping in the package.
- (NSArray<NSDictionary *> *)bundledFonts {
    return @[
        @{ MSGPFontDisplayKey : @"Avenir Next", MSGPFontPSNameKey : @"AvenirNext-Regular" },
        @{ MSGPFontDisplayKey : @"Georgia",     MSGPFontPSNameKey : @"Georgia" },
        @{ MSGPFontDisplayKey : @"Palatino",    MSGPFontPSNameKey : @"Palatino-Roman" },
        @{ MSGPFontDisplayKey : @"Baskerville", MSGPFontPSNameKey : @"Baskerville" },
        @{ MSGPFontDisplayKey : @"Menlo",       MSGPFontPSNameKey : @"Menlo-Regular" },
        @{ MSGPFontDisplayKey : @"Courier New", MSGPFontPSNameKey : @"CourierNewPSMT" },
        @{ MSGPFontDisplayKey : @"Noteworthy",  MSGPFontPSNameKey : @"Noteworthy-Light" },
        @{ MSGPFontDisplayKey : @"Marker Felt", MSGPFontPSNameKey : @"MarkerFelt-Thin" },
    ];
}

#pragma mark Imported fonts

- (NSURL *)fontsDirectoryCreate:(BOOL)create {
    NSURL *support = [NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory
                                                          inDomain:NSUserDomainMask
                                                 appropriateForURL:nil
                                                            create:create
                                                             error:NULL];
    NSURL *dir = [support URLByAppendingPathComponent:kFontsDirName isDirectory:YES];
    if (create) {
        [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES
                                                attributes:nil error:NULL];
    }
    return dir;
}

- (NSArray<NSURL *> *)importedFontFiles {
    NSURL *dir = [self fontsDirectoryCreate:NO];
    NSArray<NSURL *> *contents =
        [NSFileManager.defaultManager contentsOfDirectoryAtURL:dir
                                    includingPropertiesForKeys:nil
                                                       options:NSDirectoryEnumerationSkipsHiddenFiles
                                                         error:NULL];
    NSMutableArray<NSURL *> *files = [NSMutableArray array];
    for (NSURL *url in contents) {
        NSString *ext = url.pathExtension.lowercaseString;
        if ([ext isEqualToString:@"ttf"] || [ext isEqualToString:@"otf"]) [files addObject:url];
    }
    return files;
}

// PostScript name and a human name from a file, read without registering it.
- (BOOL)readFontNamesAtURL:(NSURL *)url
                    psName:(NSString **)psName
                   display:(NSString **)display {
    NSArray *descriptors =
        (__bridge_transfer NSArray *)CTFontManagerCreateFontDescriptorsFromURL((__bridge CFURLRef)url);
    if (descriptors.count == 0) return NO;
    CTFontDescriptorRef descriptor = (__bridge CTFontDescriptorRef)descriptors.firstObject;
    NSString *ps = (__bridge_transfer NSString *)
        CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute);
    if (ps.length == 0) return NO;
    if (psName) *psName = ps;
    if (display) {
        NSString *name = (__bridge_transfer NSString *)
            CTFontDescriptorCopyAttribute(descriptor, kCTFontDisplayNameAttribute);
        *display = name.length ? name : ps;
    }
    return YES;
}

- (NSArray<NSDictionary *> *)importedFonts {
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    for (NSURL *url in [self importedFontFiles]) {
        NSString *ps = nil, *display = nil;
        if ([self readFontNamesAtURL:url psName:&ps display:&display]) {
            [entries addObject:@{ MSGPFontDisplayKey : display, MSGPFontPSNameKey : ps }];
        }
    }
    [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[MSGPFontDisplayKey] localizedCaseInsensitiveCompare:b[MSGPFontDisplayKey]];
    }];
    return entries;
}

- (void)registerImportedFonts {
    for (NSURL *url in [self importedFontFiles]) {
        CTFontManagerRegisterFontsForURL((__bridge CFURLRef)url, kCTFontManagerScopeProcess, NULL);
    }
}

- (NSDictionary *)importFontAtURL:(NSURL *)url error:(NSString **)error {
    NSString *ext = url.pathExtension.lowercaseString;
    if (![ext isEqualToString:@"ttf"] && ![ext isEqualToString:@"otf"]) {
        if (error) *error = @"type";
        return nil;
    }

    NSURL *dir = [self fontsDirectoryCreate:YES];
    NSURL *dest = [dir URLByAppendingPathComponent:url.lastPathComponent];
    [NSFileManager.defaultManager removeItemAtURL:dest error:NULL];
    if (![NSFileManager.defaultManager copyItemAtURL:url toURL:dest error:NULL]) {
        if (error) *error = @"copy";
        return nil;
    }

    NSString *ps = nil, *display = nil;
    CFErrorRef cfError = NULL;
    BOOL registered =
        CTFontManagerRegisterFontsForURL((__bridge CFURLRef)dest, kCTFontManagerScopeProcess, &cfError);
    BOOL alreadyRegistered = !registered && cfError &&
        CFErrorGetCode(cfError) == kCTFontManagerErrorAlreadyRegistered;
    if (cfError) CFRelease(cfError);

    // An unregisterable or unreadable file never becomes a selectable face, so
    // our own UI can never fall back to missing glyphs.
    if ((!registered && !alreadyRegistered) ||
        ![self readFontNamesAtURL:dest psName:&ps display:&display]) {
        [NSFileManager.defaultManager removeItemAtURL:dest error:NULL];
        if (error) *error = @"invalid";
        return nil;
    }
    return @{ MSGPFontDisplayKey : display, MSGPFontPSNameKey : ps };
}

- (void)deleteImportedFontWithPSName:(NSString *)psName {
    for (NSURL *url in [self importedFontFiles]) {
        NSString *ps = nil;
        if (![self readFontNamesAtURL:url psName:&ps display:NULL]) continue;
        if (![ps isEqualToString:psName]) continue;
        CTFontManagerUnregisterFontsForURL((__bridge CFURLRef)url, kCTFontManagerScopeProcess, NULL);
        [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
    }
    if ([[self activePSName] isEqualToString:psName]) [self setActivePSName:nil];
}

@end
