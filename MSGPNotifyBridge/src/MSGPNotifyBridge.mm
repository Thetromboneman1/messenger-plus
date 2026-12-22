// The slim half of the sideload-compat layer, for Messenger's notification
// service extension rather than the full tweak.
//
// A push carries no text: the extension resolves the session, reads the message
// out of the Msys store in its App Group and rewrites the notification. A
// re-signed extension holds neither that group nor the keychain group, finds no
// session, and iOS shows the stub - so the main app's redirects are applied
// here too. Plain method exchange, and only the frameworks the extension already
// loads: it runs under a hard ~24 MB limit, and getting killed makes
// notifications worse.
//
// These two redirects match src/PluginsInject/SideloadFix.xm line for line.
// CHANGE ONE, CHANGE THE OTHER, or each process writes where the other never
// looks.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <unistd.h>

#import "Header.h"
#import "MSGPNotificationDedup.h"

#if MSGP_DIAG
#import "MSGPTrace.h"
#endif

@interface NSFileManager (MSGPNotifyBridge)
- (NSURL *)msgp_containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier;
@end

@implementation NSFileManager (MSGPNotifyBridge)

// After the exchange this selector IS the original implementation, so calling
// it on self is the %orig of SideloadFix.xm's hook.
- (NSURL *)msgp_containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier {
	if (msgpShouldLeaveAppGroupAlone(groupIdentifier)) {
		return [self msgp_containerURLForSecurityApplicationGroupIdentifier:groupIdentifier];
	}

	if (NSURL *ourAppGroupURL = getAppGroupPathIfExists()) {
		NSURL *fakeAppGroupURL = [ourAppGroupURL URLByAppendingPathComponent:groupIdentifier];
		prepareGroupContainer(fakeAppGroupURL);
		return fakeAppGroupURL;
	}

	NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
	NSString *fakePath = [[paths lastObject] stringByAppendingPathComponent:groupIdentifier];
	NSURL *fallbackURL = [NSURL fileURLWithPath:fakePath];
	prepareGroupContainer(fallbackURL);
	return fallbackURL;
}

@end

@interface NSUserDefaults (MSGPNotifyBridge)
- (instancetype)initMSGPWithSuiteName:(NSString *)suiteName container:(NSURL *)container;
@end

@implementation NSUserDefaults (MSGPNotifyBridge)

// Named to land in ARC's init family, which the selector it is exchanged with
// is also in; a mismatch there changes the ownership the compiler assumes.
- (instancetype)initMSGPWithSuiteName:(NSString *)suiteName container:(NSURL *)container {
	if (msgpShouldLeaveAppGroupAlone(suiteName)) {
		return [self initMSGPWithSuiteName:suiteName container:container];
	}

	NSURL *appGroupURL = getAppGroupPathIfExists();
	if (!appGroupURL) {
		return [self initMSGPWithSuiteName:suiteName container:container];
	}

	if (![suiteName hasPrefix:@"group"]) {
		return [self initMSGPWithSuiteName:suiteName container:container];
	}

	if (NSURL *customContainerURL = [appGroupURL URLByAppendingPathComponent:suiteName]) {
		if (!prepareDefaultsContainer(customContainerURL)) {
			return [self initMSGPWithSuiteName:suiteName container:container];
		}
		return [self initMSGPWithSuiteName:suiteName container:customContainerURL];
	}

	return [self initMSGPWithSuiteName:suiteName container:container];
}

@end

#pragma mark - Shared-container warm-up (the duplicate-notification fix)

// Messenger's notification dedup keeps a file-backed circular buffer of the
// message ids it has already shown (METADeduplicatedCircularBufferUInt64, on
// NotificationDedupQueue) in the shared App-Group container; the extension and
// the main app only suppress each other's duplicates when both use the SAME
// container. A push-woken extension can ask LSBundleProxy before it answers, so
// getAppGroupPathIfExists() returns nil for that call and the redirect above
// falls back to this process's PRIVATE Documents directory. The dedup queue can
// hit that window first, pin its buffer there, and then miss the main app's
// markers, so the message shows twice (expanded push plus generic stub).
// Resolving once here, before that queue runs, caches the real shared container
// for the life of the process.
static void msgpWarmSharedContainer(void) {
	for (int attempt = 0; attempt < 20; attempt++) {
		if (getAppGroupPathIfExists()) {
			return;
		}
		usleep(25 * 1000);  // 25 ms; ~500 ms total before giving up and letting Messenger retry
	}
}

#pragma mark - Duplicate-notification fix, extension half

// The extension posts a message's real text as a local notification and hands
// the push back emptied, trusting the filtering entitlement to hide it. This
// signature has no such entitlement: see MSGPNotificationDedup.h.
@interface UNUserNotificationCenter (MSGPNotifyBridge)
- (void)msgp_addNotificationRequest:(UNNotificationRequest *)request
              withCompletionHandler:(void (^)(NSError *))completionHandler;
@end

@implementation UNUserNotificationCenter (MSGPNotifyBridge)

// After the exchange this selector IS the original implementation.
- (void)msgp_addNotificationRequest:(UNNotificationRequest *)request
              withCompletionHandler:(void (^)(NSError *))completionHandler {
	[self msgp_addNotificationRequest:request withCompletionHandler:completionHandler];
	MSGPNotificationCollapse(self, request.content, request.identifier, nil);
}

@end

// Records a resolved message (identifier == the store's stable messageId) to a
// shared App-Group file, so the app can restore it if it is later unsent while
// closed. The app ignores a text capture on a message with an attachment, so a
// media placeholder here never replaces real media.
static void msgpRecordPendingCapture(NSString *key, NSString *text) {
	if (!key.length || !text.length) {
		return;
	}
	NSURL *container = [NSFileManager.defaultManager
	    containerURLForSecurityApplicationGroupIdentifier:@"group.com.facebook.Messenger"];
	if (!container) {
		return;
	}
	NSString *path = [container.path stringByAppendingPathComponent:@"MSGPPendingCaptures.plist"];
	NSMutableArray *list = [[NSArray arrayWithContentsOfFile:path] mutableCopy] ?: [NSMutableArray array];
	[list addObject:@{ @"k" : key, @"t" : text }];
	while (list.count > 300) {
		[list removeObjectAtIndex:0];
	}
	[list writeToFile:path atomically:YES];
}

// Donor for the extension's principal class (FBNotificationService, read from
// Info.plist at install): plain objc swizzling, to match the rest of this dylib.
@interface MSGPBridgeNotificationService : NSObject
- (void)msgp_didReceiveNotificationRequest:(UNNotificationRequest *)request
                        withContentHandler:(void (^)(UNNotificationContent *))contentHandler;
- (void)msgp_serviceExtensionTimeWillExpire;
@end

@implementation MSGPBridgeNotificationService

// After the swap this selector IS Messenger's original implementation.
- (void)msgp_didReceiveNotificationRequest:(UNNotificationRequest *)request
                        withContentHandler:(void (^)(UNNotificationContent *))contentHandler {
	UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
	NSString *identifier = request.identifier;
#if MSGP_DIAG
	NSString *incomingTitle = request.content.title ?: @"";
	NSString *incomingBody = request.content.body ?: @"";
	MSGPDiag(@"notify", @"NSE RAN id=%@ thread=%@ title='%@' body='%@' keys=%@", identifier,
	         request.content.threadIdentifier, incomingTitle, incomingBody,
	         [request.content.userInfo.allKeys componentsJoinedByString:@","]);
	NSDate *start = NSDate.date;
#endif
	[self msgp_didReceiveNotificationRequest:request withContentHandler:^(UNNotificationContent *finalContent) {
#if MSGP_DIAG
		MSGPDiag(@"notify", @"NSE RESULT id=%@ after %.2fs: title='%@' body='%@'", identifier,
		         -start.timeIntervalSinceNow, finalContent.title, finalContent.body);
#endif
		// A resolved message has a sender title and a body; an unsent/system notice
		// has a null title. Keep it so a later unsend can be undone while closed.
		if (finalContent.title.length && finalContent.body.length) {
			msgpRecordPendingCapture(identifier, finalContent.body);
		}
		// Emptied content is Messenger asking iOS to hide this push, which only
		// the filtering entitlement can honour: iOS shows the push's own text
		// instead. Hand back a silent copy of that text, then take it down.
		BOOL filtered = !finalContent.title.length && !finalContent.subtitle.length && !finalContent.body.length;
		if (!filtered) {
			contentHandler(finalContent);
			return;
		}
		UNMutableNotificationContent *quiet = [request.content mutableCopy];
		quiet.sound = nil;
		quiet.interruptionLevel = UNNotificationInterruptionLevelPassive;
		contentHandler(quiet);
		// Delivery is asynchronous, so retry: the first attempt keeps the flash
		// short, the later ones catch a slow delivery.
		for (NSNumber *delay in @[ @0.1, @0.3, @1.0, @3.0 ]) {
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
			               dispatch_get_main_queue(), ^{
				[center removeDeliveredNotificationsWithIdentifiers:@[ identifier ]];
			});
		}
	}];
}

- (void)msgp_serviceExtensionTimeWillExpire {
#if MSGP_DIAG
	MSGPDiag(@"notify", @"NSE TIME EXPIRED - iOS delivers whatever Messenger hands back now");
#endif
	[self msgp_serviceExtensionTimeWillExpire];
}

@end

static BOOL msgpExchange(Class cls, SEL original, SEL replacement) {
	if (!cls) {
		return NO;
	}
	Method originalMethod = class_getInstanceMethod(cls, original);
	Method replacementMethod = class_getInstanceMethod(cls, replacement);
	if (!originalMethod || !replacementMethod) {
		PILog(@"missing method for %@ on %@ - skipping", NSStringFromSelector(original), cls);
		return NO;
	}
	method_exchangeImplementations(originalMethod, replacementMethod);
	return YES;
}

__attribute__((constructor)) static void MSGPNotifyBridgeInit() {
	@autoreleasepool {
		// Exchanging the same pair twice puts the originals back, so a second
		// image of this dylib must not install the redirects again.
		if (!msgpClaimProcessOnce("MSGPNotifyBridgeInstalled")) {
			return;
		}
		if (!msgpIsAppExtensionProcess()) {
			return;
		}

		__attribute__((unused)) BOOL container =
			msgpExchange([NSFileManager class],
			             @selector(containerURLForSecurityApplicationGroupIdentifier:),
			             @selector(msgp_containerURLForSecurityApplicationGroupIdentifier:));
		__attribute__((unused)) BOOL suite =
			msgpExchange([NSUserDefaults class],
			             @selector(_initWithSuiteName:container:),
			             @selector(initMSGPWithSuiteName:container:));

		// Resolve the shared container once, up front, so Messenger's dedup
		// queue never pins its "already shown" buffer to this process's private
		// Documents fallback. See msgpWarmSharedContainer.
		msgpWarmSharedContainer();

		msgpExchange([UNUserNotificationCenter class],
		             @selector(addNotificationRequest:withCompletionHandler:),
		             @selector(msgp_addNotificationRequest:withCompletionHandler:));

		NSDictionary *extension = NSBundle.mainBundle.infoDictionary[@"NSExtension"];
		NSString *principal = [extension isKindOfClass:NSDictionary.class]
		                          ? extension[@"NSExtensionPrincipalClass"]
		                          : nil;
		Class service = principal.length ? NSClassFromString(principal) : Nil;
		if (!service) service = objc_getClass("FBNotificationService");
		if (service) {
			SEL replacements[2] = {
				@selector(msgp_didReceiveNotificationRequest:withContentHandler:),
				@selector(msgp_serviceExtensionTimeWillExpire),
			};
			SEL originals[2] = {
				@selector(didReceiveNotificationRequest:withContentHandler:),
				@selector(serviceExtensionTimeWillExpire),
			};
			for (size_t i = 0; i < 2; i++) {
				Method donor = class_getInstanceMethod([MSGPBridgeNotificationService class],
				                                       replacements[i]);
				if (!donor) continue;
				class_addMethod(service, replacements[i], method_getImplementation(donor),
				                method_getTypeEncoding(donor));
				msgpExchange(service, originals[i], replacements[i]);
			}
		}

		PILog(@"notify bridge loaded into %@ (container=%d, suite=%d)",
		      NSBundle.mainBundle.bundleIdentifier, container, suite);
	}
}
