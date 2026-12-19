// See MSGPNotifyDiagnostics.h.

#import "MSGPNotifyDiagnostics.h"

#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import <Security/Security.h>
#import <mach-o/loader.h>
#import <mach-o/fat.h>

#import "MSGPResources.h"
#import "MSGPTrace.h"
// msgpProcessHasOriginalEntitlements(): whether this signature holds Messenger's
// own groups or a re-signed stand-in.
#import "Header.h"

#ifndef MSGP_VERSION
#define MSGP_VERSION @"-"
#endif

// SecTask is public API but absent from iOS's Security umbrella header, so the
// two calls used here are declared by hand. That is why this file is .mm.
typedef struct __SecTask *SecTaskRef;
extern "C" {
SecTaskRef _Nullable SecTaskCreateFromSelf(CFAllocatorRef _Nullable allocator);
CFTypeRef _Nullable SecTaskCopyValueForEntitlement(SecTaskRef task,
                                                   CFStringRef entitlement,
                                                   CFErrorRef _Nullable *_Nullable error);
}

@implementation MSGPNotifyCheck
- (instancetype)initWithTitle:(NSString *)title
                        value:(NSString *)value
                        state:(MSGPNotifyState)state
                       detail:(NSString *)detail
                     children:(NSArray<MSGPNotifyCheck *> *)children {
    self = [super init];
    if (!self) return nil;
    _title = [title copy];
    _value = [value copy];
    _state = state;
    _detail = [detail copy];
    _children = [children copy];
    return self;
}
@end

static NSString *MSGPDetail(NSString *base, NSString *outcome) {
    if (!outcome.length) return base;
    return [NSString stringWithFormat:@"%@\n\n%@", base, outcome];
}

static MSGPNotifyCheck *MSGPCheck(NSString *title, NSString *value, MSGPNotifyState state,
                                 NSString *detail) {
    return [[MSGPNotifyCheck alloc] initWithTitle:title value:value state:state
                                           detail:detail children:nil];
}

#pragma mark - Reading the signature

/// A value this build was signed with, read off the running process's own
/// signature, so it describes the certificate actually used.
static id MSGPNotifyEntitlement(CFStringRef key) {
    SecTaskRef task = SecTaskCreateFromSelf(NULL);
    if (!task) return nil;
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, key, NULL);
    CFRelease(task);
    if (!value) return nil;
    return (__bridge_transfer id)value;
}

static NSString *MSGPNotifyPushEnvironment(void) {
    id value = MSGPNotifyEntitlement(CFSTR("aps-environment"));
    NSString *environment = [value isKindOfClass:NSString.class] ? value : nil;
    return environment.length ? environment : nil;
}

/// Messenger's notification service extension inside the installed app, or nil.
static NSBundle *MSGPNotifyServiceExtension(void) {
    NSURL *plugins = NSBundle.mainBundle.builtInPlugInsURL;
    if (!plugins) return nil;
    NSURL *appex = [plugins
        URLByAppendingPathComponent:@"MessengerNotificationServiceExtension.appex"];
    return [NSBundle bundleWithURL:appex];
}

/// Walk the first Mach-O slice's load commands, calling block for each; stops
/// when block returns YES. Shared by the decryption and entitlement readers.
static void MSGPNotifyEachLoadCommand(NSData *data,
                                      BOOL (^block)(const struct load_command *, NSUInteger sliceOffset)) {
    if (data.length < sizeof(struct mach_header_64)) return;
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;

    uint32_t magic = *(const uint32_t *)bytes;
    NSUInteger sliceOffset = 0;
    if (magic == FAT_CIGAM || magic == FAT_CIGAM_64) {
        if (length < sizeof(struct fat_header) + sizeof(struct fat_arch)) return;
        const struct fat_arch *arch =
            (const struct fat_arch *)(bytes + sizeof(struct fat_header));
        sliceOffset = OSSwapBigToHostInt32(arch->offset);
        if (sliceOffset + sizeof(struct mach_header_64) > length) return;
    }

    const struct mach_header_64 *header =
        (const struct mach_header_64 *)(bytes + sliceOffset);
    if (header->magic != MH_MAGIC_64) return;

    const uint8_t *cursor = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if ((NSUInteger)(cursor - bytes) + sizeof(struct load_command) > length) break;
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmdsize < sizeof(struct load_command)) break;
        if (block(command, sliceOffset)) return;
        cursor += command->cmdsize;
    }
}

/// NO when the binary still carries Apple's FairPlay wrapper, which an App Store
/// extension does until iOS decrypts it at load. readable=NO means the file
/// could not be read at all, a different answer from encrypted.
static BOOL MSGPNotifyBinaryIsDecrypted(NSString *path, BOOL *readable) {
    if (readable) *readable = NO;
    NSData *data = [NSData dataWithContentsOfFile:path
                                         options:NSDataReadingMappedIfSafe error:NULL];
    if (data.length < sizeof(struct mach_header_64)) return NO;
    if (readable) *readable = YES;

    __block BOOL decrypted = YES;  // no encryption command at all means never wrapped
    MSGPNotifyEachLoadCommand(data, ^BOOL(const struct load_command *command, NSUInteger slice) {
        if (command->cmd == LC_ENCRYPTION_INFO_64 || command->cmd == LC_ENCRYPTION_INFO) {
            uint32_t cryptid = (command->cmd == LC_ENCRYPTION_INFO_64)
                ? ((const struct encryption_info_command_64 *)command)->cryptid
                : ((const struct encryption_info_command *)command)->cryptid;
            decrypted = (cryptid == 0);
            return YES;
        }
        return NO;
    });
    return decrypted;
}

#pragma mark - Permission

static UNAuthorizationStatus gMSGPNotifyAuthorization = UNAuthorizationStatusNotDetermined;
static BOOL gMSGPNotifyAuthorizationKnown = NO;
static UNNotificationSetting gMSGPNotifyAlertSetting = UNNotificationSettingNotSupported;

@implementation MSGPNotifyDiagnostics

+ (void)refreshPermission {
    if (!NSClassFromString(@"UNUserNotificationCenter")) return;
    [UNUserNotificationCenter.currentNotificationCenter
        getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        gMSGPNotifyAuthorization = settings.authorizationStatus;
        gMSGPNotifyAlertSetting = settings.alertSetting;
        gMSGPNotifyAuthorizationKnown = YES;
    }];
}

+ (MSGPNotifyCheck *)permissionCheck {
    NSString *title = MSGPL(@"notifydiag.permission");
    NSString *base = MSGPL(@"notifydiag.permission.detail");
    if (!gMSGPNotifyAuthorizationKnown) {
        return MSGPCheck(title, MSGPL(@"notifydiag.checking"), MSGPNotifyStateUnknown,
                         MSGPDetail(base, MSGPL(@"notifydiag.out.checking")));
    }
    switch (gMSGPNotifyAuthorization) {
        case UNAuthorizationStatusAuthorized:
        case UNAuthorizationStatusEphemeral:
            if (gMSGPNotifyAlertSetting == UNNotificationSettingDisabled) {
                return MSGPCheck(title, MSGPL(@"notifydiag.permission.noAlerts"),
                                 MSGPNotifyStateFail,
                                 MSGPDetail(base, MSGPL(@"notifydiag.out.noAlerts")));
            }
            return MSGPCheck(title, MSGPL(@"notifydiag.permission.allowed"), MSGPNotifyStatePass,
                             MSGPDetail(base, MSGPL(@"notifydiag.out.permissionOk")));
        case UNAuthorizationStatusProvisional:
            return MSGPCheck(title, MSGPL(@"notifydiag.permission.quiet"), MSGPNotifyStateFail,
                             MSGPDetail(base, MSGPL(@"notifydiag.out.quiet")));
        case UNAuthorizationStatusDenied:
            return MSGPCheck(title, MSGPL(@"notifydiag.permission.denied"), MSGPNotifyStateFail,
                             MSGPDetail(base, MSGPL(@"notifydiag.out.denied")));
        case UNAuthorizationStatusNotDetermined:
            return MSGPCheck(title, MSGPL(@"notifydiag.permission.notAsked"), MSGPNotifyStateUnknown,
                             MSGPDetail(base, MSGPL(@"notifydiag.out.notAsked")));
    }
    return MSGPCheck(title, MSGPL(@"notifydiag.checking"), MSGPNotifyStateUnknown,
                     MSGPDetail(base, MSGPL(@"notifydiag.out.checking")));
}

/// A development signature registers the device with Apple's sandbox push
/// gateway while Meta's servers push to production, so the two never meet.
+ (MSGPNotifyCheck *)signingCheck {
    NSString *title = MSGPL(@"notifydiag.signing");
    NSString *base = MSGPL(@"notifydiag.signing.detail");
    NSString *environment = MSGPNotifyPushEnvironment();
    id taskAllow = MSGPNotifyEntitlement(CFSTR("get-task-allow"));
    BOOL debuggable = [taskAllow isKindOfClass:NSNumber.class] && [taskAllow boolValue];

    if (!environment) {
        return MSGPCheck(title, MSGPL(@"notifydiag.signing.unsigned"), MSGPNotifyStateFail,
                         MSGPDetail(base, MSGPL(@"notifydiag.out.signUnsigned")));
    }
    if ([environment isEqualToString:@"production"] && !debuggable) {
        return MSGPCheck(title, MSGPL(@"notifydiag.signing.distribution"), MSGPNotifyStatePass,
                         MSGPDetail(base, MSGPL(@"notifydiag.out.signDistribution")));
    }
    return MSGPCheck(title, MSGPL(@"notifydiag.signing.development"), MSGPNotifyStateFail,
                     MSGPDetail(base, MSGPL(@"notifydiag.out.signDevelopment")));
}

+ (MSGPNotifyCheck *)extensionCheck {
    NSString *title = MSGPL(@"notifydiag.extension");
    NSString *base = MSGPL(@"notifydiag.extension.detail");
    NSString *binary = MSGPNotifyServiceExtension().executablePath;
    if (!binary) {
        return MSGPCheck(title, MSGPL(@"notifydiag.extension.missing"), MSGPNotifyStateFail,
                         MSGPDetail(base, MSGPL(@"notifydiag.out.extMissing")));
    }
    BOOL readable = NO;
    BOOL decrypted = MSGPNotifyBinaryIsDecrypted(binary, &readable);
    if (!readable) {
        return MSGPCheck(title, MSGPL(@"notifydiag.extension.unreadable"), MSGPNotifyStateUnknown,
                         MSGPDetail(base, MSGPL(@"notifydiag.out.extUnreadable")));
    }
    if (decrypted) {
        return MSGPCheck(title, MSGPL(@"notifydiag.extension.decrypted"), MSGPNotifyStatePass,
                         MSGPDetail(base, MSGPL(@"notifydiag.out.extOk")));
    }
    // An install that kept Messenger's own entitlements is an App Store copy iOS
    // decrypts at load; only on a repackaged build is encrypted a broken state.
    if (msgpProcessHasOriginalEntitlements()) {
        return MSGPCheck(title, MSGPL(@"notifydiag.extension.appStore"), MSGPNotifyStatePass,
                         MSGPDetail(base, MSGPL(@"notifydiag.out.extAppStore")));
    }
    return MSGPCheck(title, MSGPL(@"notifydiag.extension.encrypted"), MSGPNotifyStateFail,
                     MSGPDetail(base, MSGPL(@"notifydiag.out.extEncrypted")));
}

+ (MSGPNotifyCheck *)pushEntitlementCheck {
    NSString *title = MSGPL(@"notifydiag.push");
    NSString *base = MSGPL(@"notifydiag.push.detail");
    NSString *environment = MSGPNotifyPushEnvironment();
    if (!environment) {
        return MSGPCheck(title, MSGPL(@"notifydiag.push.missing"), MSGPNotifyStateFail,
                         MSGPDetail(base, MSGPL(@"notifydiag.out.pushMissing")));
    }
    return MSGPCheck(title, environment, MSGPNotifyStatePass,
                     MSGPDetail(base, [NSString stringWithFormat:MSGPL(@"notifydiag.out.pushOk"),
                                                                 environment]));
}

/// The extension reads the session from the keychain, and a keychain group
/// survives re-signing. A re-signed build needs the bridge in the extension to
/// point it at the group this signature did get.
+ (MSGPNotifyCheck *)bridgeCheck {
    NSString *title = MSGPL(@"notifydiag.bridge");
    NSString *base = MSGPL(@"notifydiag.bridge.detail");
    if (msgpProcessHasOriginalEntitlements()) {
        return MSGPCheck(title, MSGPL(@"notifydiag.bridge.native"), MSGPNotifyStatePass,
                         MSGPDetail(base, MSGPL(@"notifydiag.out.bridgeNative")));
    }
    NSBundle *appex = MSGPNotifyServiceExtension();
    if (!appex) {
        return MSGPCheck(title, MSGPL(@"notifydiag.extension.missing"), MSGPNotifyStateFail,
                         MSGPDetail(base, MSGPL(@"notifydiag.out.extMissing")));
    }
    NSString *dylib = [appex.bundlePath stringByAppendingPathComponent:@"MSGPNotifyBridge.dylib"];
    BOOL installed = [NSFileManager.defaultManager fileExistsAtPath:dylib];
    return installed
        ? MSGPCheck(title, MSGPL(@"notifydiag.bridge.installed"), MSGPNotifyStatePass,
                    MSGPDetail(base, MSGPL(@"notifydiag.out.bridgeOk")))
        : MSGPCheck(title, MSGPL(@"notifydiag.bridge.absent"), MSGPNotifyStateFail,
                    MSGPDetail(base, MSGPL(@"notifydiag.out.bridgeMissing")));
}

+ (MSGPNotifyCheck *)keychainCheck {
    NSString *title = MSGPL(@"notifydiag.keychain");
    NSString *base = MSGPL(@"notifydiag.keychain.detail");
    NSString *expected =
        [NSBundle.mainBundle objectForInfoDictionaryKey:@"FBKeychainAccessGroup"];
    id groups = MSGPNotifyEntitlement(CFSTR("keychain-access-groups"));
    if (!expected.length || ![groups isKindOfClass:NSArray.class]) {
        return MSGPCheck(title, MSGPL(@"notifydiag.keychain.none"), MSGPNotifyStateFail,
                         MSGPDetail(base, MSGPL(@"notifydiag.out.keychainNone")));
    }
    // A keychain group survives re-signing: the team prefix is rewritten but the
    // name after it is kept, so the name is what has to match, not the prefix.
    NSRange dot = [expected rangeOfString:@"."];
    NSString *suffix =
        (dot.location == NSNotFound) ? expected : [expected substringFromIndex:dot.location];
    for (NSString *group in groups) {
        if (![group isKindOfClass:NSString.class]) continue;
        BOOL wildcard = [group hasSuffix:@".*"];
        if ([group hasSuffix:suffix] || wildcard) {
            NSString *outcome =
                [NSString stringWithFormat:MSGPL(wildcard ? @"notifydiag.out.keychainWildcard"
                                                          : @"notifydiag.out.keychainOk"),
                                           group, expected];
            return MSGPCheck(title, group, MSGPNotifyStatePass, MSGPDetail(base, outcome));
        }
    }
    NSString *first = [groups firstObject];
    NSString *shown = first.length ? first : MSGPL(@"notifydiag.keychain.none");
    NSString *outcome =
        [NSString stringWithFormat:MSGPL(@"notifydiag.out.keychainMismatch"), shown, expected];
    return MSGPCheck(title, shown, MSGPNotifyStateFail, MSGPDetail(base, outcome));
}

/// Messenger's notification path depends on these entitlements. Named here only
/// as keys; every value is read from the signature this build actually carries.
+ (MSGPNotifyCheck *)entitlementsCheck {
    NSString *title = MSGPL(@"notifydiag.entitlements");
    NSString *base = MSGPL(@"notifydiag.entitlements.detail");

    NSArray<NSArray<NSString *> *> *wanted = @[
        @[ @"aps-environment", MSGPL(@"notifydiag.ent.push") ],
        @[ @"com.apple.developer.usernotifications.communication",
           MSGPL(@"notifydiag.ent.communication") ],
        @[ @"com.apple.developer.usernotifications.time-sensitive",
           MSGPL(@"notifydiag.ent.timeSensitive") ],
    ];

    NSMutableArray<MSGPNotifyCheck *> *children = [NSMutableArray array];
    NSUInteger granted = 0;
    for (NSArray<NSString *> *entry in wanted) {
        BOOL has = (MSGPNotifyEntitlement((__bridge CFStringRef)entry[0]) != nil);
        if (has) granted++;
        [children addObject:[[MSGPNotifyCheck alloc]
            initWithTitle:entry[1]
                    value:(has ? MSGPL(@"notifydiag.ent.granted") : MSGPL(@"notifydiag.ent.missing"))
                    state:(has ? MSGPNotifyStatePass : MSGPNotifyStateFail)
                   detail:entry[0]
                 children:nil]];
    }

    NSString *value = [NSString stringWithFormat:MSGPL(@"notifydiag.entitlements.count"),
                                                 (unsigned long)granted, (unsigned long)children.count];
    NSMutableArray<NSString *> *outstanding = [NSMutableArray array];
    for (MSGPNotifyCheck *child in children) {
        if (child.state == MSGPNotifyStateFail) [outstanding addObject:child.title];
    }
    MSGPNotifyState state = outstanding.count ? MSGPNotifyStateFail : MSGPNotifyStatePass;
    NSString *outcome = outstanding.count
        ? [NSString stringWithFormat:MSGPL(@"notifydiag.out.entMissing"),
                    [outstanding componentsJoinedByString:MSGPL(@"notifydiag.summary.separator")]]
        : MSGPL(@"notifydiag.out.entOk");

    return [[MSGPNotifyCheck alloc] initWithTitle:title value:value state:state
                                           detail:MSGPDetail(base, outcome) children:children];
}

+ (NSString *)summaryOf:(NSArray<MSGPNotifyCheck *> *)checks {
    NSMutableArray<NSString *> *failed = [NSMutableArray array];
    NSMutableArray<NSString *> *unknown = [NSMutableArray array];
    for (MSGPNotifyCheck *check in checks) {
        if (check.state == MSGPNotifyStateFail) [failed addObject:check.title];
        if (check.state == MSGPNotifyStateUnknown) [unknown addObject:check.title];
    }
    NSString *separator = MSGPL(@"notifydiag.summary.separator");
    if (!failed.count && !unknown.count) return MSGPL(@"notifydiag.summary.ok");
    if (!failed.count) {
        return [NSString stringWithFormat:MSGPL(@"notifydiag.summary.unknown"),
                                          [unknown componentsJoinedByString:separator]];
    }
    return [NSString stringWithFormat:MSGPL(@"notifydiag.summary.failed"),
                                      [failed componentsJoinedByString:separator]];
}

+ (NSArray<MSGPNotifyCheck *> *)checks {
    [self refreshPermission];
    return @[
        [self permissionCheck],
        [self signingCheck],
        [self extensionCheck],
        [self pushEntitlementCheck],
        [self bridgeCheck],
        [self keychainCheck],
        [self entitlementsCheck],
    ];
}

#pragma mark - Export

+ (NSDictionary *)dictionaryForCheck:(MSGPNotifyCheck *)check {
    NSString *state = @"unknown";
    if (check.state == MSGPNotifyStatePass) state = @"pass";
    if (check.state == MSGPNotifyStateFail) state = @"fail";
    NSMutableDictionary *entry = [@{ @"check" : check.title, @"result" : check.value,
                                     @"state" : state } mutableCopy];
    if (check.children.count) {
        NSMutableArray *children = [NSMutableArray array];
        for (MSGPNotifyCheck *child in check.children) {
            [children addObject:[self dictionaryForCheck:child]];
        }
        entry[@"entries"] = children;
    } else if (check.detail.length) {
        entry[@"key"] = check.detail;
    }
    return entry;
}

+ (NSURL *)writeReportFile {
    NSArray<MSGPNotifyCheck *> *checks = [self checks];
    NSMutableArray *entries = [NSMutableArray array];
    for (MSGPNotifyCheck *check in checks) {
        NSMutableDictionary *entry = [[self dictionaryForCheck:check] mutableCopy];
        [entry removeObjectForKey:@"key"];
        [entries addObject:entry];
    }

    NSString *appVersion =
        [NSBundle.mainBundle objectForInfoDictionaryKey:@"FBAppVersion"]
        ?: [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
    NSDictionary *report = @{
        @"generated" : [NSISO8601DateFormatter stringFromDate:NSDate.date
                                                     timeZone:NSTimeZone.systemTimeZone
                                                formatOptions:NSISO8601DateFormatWithInternetDateTime],
        @"device" : MSGPDeviceDisplayName() ?: @"",
        @"system" : [NSString stringWithFormat:@"%@ %@", UIDevice.currentDevice.systemName,
                                               UIDevice.currentDevice.systemVersion],
        @"bundleIdentifier" : NSBundle.mainBundle.bundleIdentifier ?: @"",
        @"appVersion" : appVersion,
        @"appBuild" : [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"",
        @"tweakVersion" : MSGP_VERSION,
        @"summary" : [self summaryOf:checks],
        @"checks" : entries,
    };

    NSData *data = [NSJSONSerialization dataWithJSONObject:report
                                                  options:NSJSONWritingPrettyPrinted |
                                                          NSJSONWritingSortedKeys error:NULL];
    if (!data) return nil;
    NSString *device = [MSGPDeviceDisplayName() ?: @"" stringByReplacingOccurrencesOfString:@" "
                                                                                 withString:@"-"];
    NSString *name = [NSString stringWithFormat:@"Messenger-Plus-NSE-Diag-%@.json", device];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:name];
    if (![data writeToFile:path atomically:YES]) return nil;
    return [NSURL fileURLWithPath:path];
}

@end
