// Open links outside Messenger's in-app browser: an ordinary link goes to the
// default browser, a Facebook one to the Facebook app.
//
// The in-app browser is MSGWebViewController, and a Swift launcher begins
// presenting it before any of its instance methods run, so diverting from inside
// it can only dismiss after a frame has drawn: the empty-browser flash, and the
// leave/safety popup that the first navigation triggers. Catching the present
// itself is the earliest Objective-C point: skip it for an external link and the
// browser is never shown and no navigation ever starts, so neither appears.
//
// The openURL call deliberately bypasses MSGApplication's override, which runs
// the URL through a plugin chain that can hand it back to the in-app browser.

#import "MSGPHeaders.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <objc/message.h>
#import <objc/runtime.h>

/// Hosts that belong to the Facebook app rather than to a browser.
static BOOL MSGPHostIsFacebook(NSString *host) {
    if (!host.length) return NO;
    host = host.lowercaseString;

    static NSArray<NSString *> *suffixes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        suffixes = @[ @"facebook.com", @"fb.com", @"fb.watch", @"fbwat.ch",
                      @"fb.me", @"fb.gg", @"facebook.net" ];
    });
    for (NSString *suffix in suffixes) {
        if ([host isEqualToString:suffix] ||
            [host hasSuffix:[@"." stringByAppendingString:suffix]]) {
            return YES;
        }
    }
    return NO;
}

/// A page Messenger opens on facebook.com itself: help, legal, payments and
/// Marketplace among them, the URL templates its binary carries. An app surface
/// rather than shared content, so it stays in the in-app browser; handed to the
/// Facebook app it lands on the feed, as the Marketplace rating page did.
static BOOL MSGPIsMessengerSurface(NSURL *url) {
    static NSSet<NSString *> *surfaces;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        surfaces = [NSSet setWithArray:@[
            @"marketplace", @"help", @"privacy", @"legal", @"policies", @"policy", @"policy.php",
            @"terms", @"terms.php", @"business", @"payments_terms", @"payer_protection",
            @"facebook_pay", @"oauth_account_linking", @"messenger_user_pii",
            @"communitystandards", @"account_status", @"mcom_terms_conditons", @"mcom_uot",
            @"msplit", @"acdeeplink", @"reelscomposer", @"settings",
        ]];
    });
    NSArray<NSString *> *parts = url.pathComponents;  // "/" is the first component
    NSString *first = parts.count > 1 ? parts[1].lowercaseString : @"";
    return [surfaces containsObject:first];
}

/// UIApplication's own implementation, not MSGApplication's.
static void MSGPOpenURL(NSURL *url, void (^completion)(BOOL opened)) {
    static IMP openURL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        openURL = class_getMethodImplementation(
            UIApplication.class, @selector(openURL:options:completionHandler:));
    });
    if (!openURL || !url) {
        if (completion) completion(NO);
        return;
    }

    void (*open)(id, SEL, NSURL *, NSDictionary *, void (^)(BOOL)) =
        (void (*)(id, SEL, NSURL *, NSDictionary *, void (^)(BOOL)))openURL;
    open(UIApplication.sharedApplication, @selector(openURL:options:completionHandler:),
         url, @{}, ^(BOOL opened) {
        if (completion) completion(opened);
    });
}

static NSURL *MSGPDeepLink(NSString *format, NSURL *target) {
    NSString *encoded = [target.absoluteString
        stringByAddingPercentEncodingWithAllowedCharacters:
            NSCharacterSet.alphanumericCharacterSet];
    return [NSURL URLWithString:[NSString stringWithFormat:format, encoded]];
}

/// Hands a Facebook link to the Facebook app. The bridge host is tried first,
/// where it resolves to the exact post; a build without it answers the plain
/// FaceWeb form instead, and a device without the app answers neither, so the
/// chain ends in the browser.
///
/// Note that both forms use the fb scheme, so -canOpenURL: cannot tell the two
/// builds apart: only the absence of the app itself falls through.
static void MSGPOpenInFacebook(NSURL *url) {
    // fb.watch / fb.me / fb.gg are Facebook's own universal links: a raw https
    // openURL routes them into the app (a non-app host falls to the browser); the
    // bridge handles only facebook.com, and would drop the rest on the feed.
    NSString *host = url.host.lowercaseString;
    if (![host isEqualToString:@"facebook.com"] && ![host hasSuffix:@".facebook.com"]) {
        MSGPOpenURL(url, nil);
        return;
    }
    MSGPOpenURL(MSGPDeepLink(@"fb://fbplusbridge?url=%@", url), ^(BOOL opened) {
        if (opened) return;
        MSGPOpenURL(MSGPDeepLink(@"fb://facewebmodal/f?href=%@", url), ^(BOOL fell) {
            if (!fell) MSGPOpenURL(url, nil);
        });
    });
}

/// An ivar by name, or nil.
static id MSGPIvarValue(id object, const char *name) {
    Ivar ivar = object ? class_getInstanceVariable([object class], name) : NULL;
    return ivar ? object_getIvar(object, ivar) : nil;
}

/// The external http(s) URL this in-app browser should hand off, or nil. Read
/// from the original request (set at init, before the browser is shown), falling
/// back to the live URL getter.
static NSURL *MSGPExternalURL(id browser) {
    if (!browser || !MSGPEnabled(MSGPKeyLinksInSafari)) return nil;

    NSURL *url = MSGPIvarValue(browser, "_originalURL");
    if (![url isKindOfClass:NSURL.class] &&
        [browser respondsToSelector:@selector(currentURLForSwift)]) {
        url = [(MSGWebViewController *)browser currentURLForSwift];
    }
    if (![url isKindOfClass:NSURL.class]) return nil;

    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return nil;
    if (MSGPHostIsFacebook(url.host) && MSGPIsMessengerSurface(url)) return nil;
    return url;
}

static void MSGPHandOff(NSURL *url) {
    if (MSGPHostIsFacebook(url.host)) MSGPOpenInFacebook(url);
    else MSGPOpenURL(url, nil);
}

/// The in-app browser inside a controller about to be presented, if any: it may
/// be the controller itself, or wrapped one level deep in a navigation or
/// container controller.
static id MSGPBrowserWithin(UIViewController *presented) {
    Class web = objc_getClass("MSGWebViewController");
    if (!presented || !web) return nil;
    if ([presented isKindOfClass:web]) return presented;

    NSMutableArray<UIViewController *> *children = [NSMutableArray array];
    if ([presented isKindOfClass:UINavigationController.class]) {
        [children addObjectsFromArray:[(UINavigationController *)presented viewControllers]];
    }
    [children addObjectsFromArray:presented.childViewControllers];
    for (UIViewController *child in children) {
        if ([child isKindOfClass:web]) return child;
    }
    return nil;
}

%group MSGPLinks

%hook UIViewController

- (void)presentViewController:(UIViewController *)vc
                     animated:(BOOL)animated
                   completion:(void (^)(void))completion {
    NSURL *url = MSGPExternalURL(MSGPBrowserWithin(vc));
    if (url) {
        MSGPHandOff(url);
        if (completion) completion();
        return;
    }
    %orig;
}

%end

// On-instance net for a browser shown by a push or a custom container rather than
// -presentViewController:. -willPresentWithIsReuse: is the "about to show" signal,
// before any content loads; what the presenter hook did not stop is dismissed.
%hook MSGWebViewController

- (void)willPresentWithIsReuse:(BOOL)reuse {
    %orig;
    NSURL *url = MSGPExternalURL(self);
    if (!url) return;
    MSGPHandOff(url);
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self respondsToSelector:@selector(didPressCloseButton)]) {
            [(MSGWebViewController *)self didPressCloseButton];
        } else {
            [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
        }
    });
}

%end

%end // MSGPLinks

void MSGPInitLinkHooks(void) {
    Class browser = objc_getClass("MSGWebViewController");
    if (browser && [browser instancesRespondToSelector:@selector(willPresentWithIsReuse:)]) {
        MSGP_ONCE(gLinks) {
            %init(MSGPLinks);
            MSGPDiag(@"links", @"external-link handoff installed");
        }
    }
}
