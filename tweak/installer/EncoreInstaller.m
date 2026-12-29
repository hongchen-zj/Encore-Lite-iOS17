// EncoreInstaller: let iOS 16 download and install apps that require iOS 17 or 18, and iOS 17 those that require 18.
//
// Loaded into installd and its helpers, where the installer compares an app's minimum version with the system's, and
// into appstored, where the App Store tells Apple which version to send. Apps from Apple are left alone. Also loaded into
// the App Store and TestFlight for their local compatibility checks.
// Create /private/var/tmp/encore-installer.off to get the system's own behaviour back.
#import "../AppleApps.h"
#import "../DecryptDayMode.h"
#import "../System.h"
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <os/log.h>
#include <sqlite3.h>
#include <sys/param.h>
#include <unistd.h>

// The newest version whose apps iOS 16 and 17 can decrypt: apps that require iOS 26 come only with newer FairPlay data.
static NSString *const kVersion = @"18.7", *const kBuild = @"22H20";

static BOOL enabled(void) { return access("/private/var/tmp/encore-installer.off", F_OK) != 0; }
// Those come from decrypt.day, once the App Store offers them.
static NSString *const kNewestVersion = @"27.2", *const kNewestBuild = @"24B156";

// Apps from decrypt.day (tweak/store) are installed with the version spoof off.
static BOOL installs(void) { return enabled() || ELDecryptDay() != ELDecryptDayOff; }

// one26: on iOS 17 the App Store is told the phone is on iOS 26.2, so apps for iOS 26 (Grok, Antigravity...) are offered.
// Create /private/var/tmp/encore-spoof-ios18 to fall back to 18.7 (22H20).
static NSString *const kSpoofVersion = @"26.2", *const kSpoofBuild = @"23C55";
static BOOL spoofFallback(void) { return access("/private/var/tmp/encore-spoof-ios18", F_OK) == 0; }
static BOOL onIOS17(void) { const ELSystem *here = ELSystemHere(); return here && here->major == 17; }
// What the App Store's pages are told, which decide whether there is a button to tap.
static NSString *pageVersion(void) { if (onIOS17()) return spoofFallback() ? kVersion : kSpoofVersion; return ELDecryptDay() != ELDecryptDayOff ? kNewestVersion : enabled() ? kVersion : nil; }

static IMP hook(Class cls, const char *name, id block) {
    Method m = cls ? class_getInstanceMethod(cls, sel_registerName(name)) : NULL;
    return m ? method_setImplementation(m, imp_implementationWithBlock(block)) : NULL;
}

// ------------------------------------------------------------------------------------------------- installing

static BOOL thirdParty(id bundle) {
    SEL s = @selector(identifier);
    NSString *identifier = [bundle respondsToSelector:s] ? ((id (*)(id, SEL))objc_msgSend)(bundle, s) : nil;
    return [identifier isKindOfClass:NSString.class] && identifier.length && !ELAppleIdentifier(identifier);
}

// The installer also compares with 2.9.9 to recognize old Apple Watch layouts. That answer has to stay as it is.
static BOOL watchLayoutTest(id version) { return [[version description] isEqual:@"2.9.9"]; }

static BOOL allow(BOOL answer, id bundle, id version, NSError *__autoreleasing *error) {
    // Apple's own apps were left alone; an iPhone can then not install e.g. the Apple Store app from the App Store
    // while it is offered for a newer iOS than this one. Allow them too (they are signed by Apple anyway).
    (void)thirdParty;
    if (answer || watchLayoutTest(version) || !installs()) return answer;
    if (error) *error = nil;
    return YES;
}

// Whether no app has the identifier of this extension.
static BOOL leftBehind(id bundle) {
    SEL parent = sel_registerName("parentBundleID"), find = sel_registerName("appBundleContainerWithIdentifier:createIfNeeded:created:error:");
    Class containers = objc_getClass("MIBundleContainer");
    if (![containers respondsToSelector:find] || !thirdParty(bundle)) return NO;
    if (![bundle respondsToSelector:parent] || ![((id (*)(id, SEL))objc_msgSend)(bundle, parent) length]) return NO;
    NSMutableArray *names = [NSMutableArray arrayWithObject:((id (*)(id, SEL))objc_msgSend)(bundle, @selector(identifier))];
    SEL signedAs = sel_registerName("codeInfoIdentifier");
    NSString *other = [bundle respondsToSelector:signedAs] ? ((id (*)(id, SEL))objc_msgSend)(bundle, signedAs) : nil;
    if (other.length) [names addObject:other];
    for (NSString *name in names)
        if (((id (*)(id, SEL, id, BOOL, BOOL *, NSError **))objc_msgSend)(containers, find, name, NO, NULL, NULL)) return NO;
    return YES;
}

static void hookInstaller(void) {
    dlopen("/System/Library/PrivateFrameworks/InstalledContentLibrary.framework/InstalledContentLibrary", RTLD_LAZY);
    Class bundle = objc_getClass("MIBundle");
    typedef NSError *__autoreleasing *Error;
    {
        SEL s = sel_registerName("isApplicableToOSVersion:error:");
        __block IMP old = NULL;
        old = hook(bundle, sel_getName(s), ^BOOL(id self, id os, Error error) {
            return allow(((BOOL (*)(id, SEL, id, Error))old)(self, s, os, error), self, os, error);
        });
    }
    {
        SEL s = sel_registerName("isMinimumOSVersion:applicableToOSVersion:error:");
        __block IMP old = NULL;
        old = hook(bundle, sel_getName(s), ^BOOL(id self, id minimum, id os, Error error) {
            return allow(((BOOL (*)(id, SEL, id, id, Error))old)(self, s, minimum, os, error), self, os, error);
        });
    }
    {
        SEL s = sel_registerName("_isMinimumOSVersion:applicableToOSVersion:requiredOS:error:");
        __block IMP old = NULL;
        old = hook(bundle, sel_getName(s), ^BOOL(id self, id minimum, id os, unsigned long long required, Error error) {
            return allow(((BOOL (*)(id, SEL, id, id, unsigned long long, Error))old)(self, s, minimum, os, required, error), self, os, error);
        });
    }
    {   // Extension points that iOS 16 does not know.
        SEL s = sel_registerName("validateBundleMetadataWithError:");
        __block IMP old = NULL;
        old = hook(objc_getClass("MIExtensionKitBundle"), sel_getName(s), ^BOOL(id self, Error error) {
            return allow(((BOOL (*)(id, SEL, Error))old)(self, s, error), self, nil, error);
        });
    }
    {   // An extension whose identifier "is already installed" as an app. The system asks for a data folder of that name, and a program of the
        // extension that was once started by itself leaves one behind: then the app could not be installed again (ChatGPT, issue 5). Only an
        // app that is really there counts.
        SEL s = sel_registerName("hasNoConflictsWithOtherInstalledEntitiesForSigningInfo:error:");
        __block IMP old = NULL;
        old = hook(objc_getClass("MIExecutableBundle"), sel_getName(s), ^BOOL(id self, id signing, Error error) {
            NSError *why = nil;
            if (((BOOL (*)(id, SEL, id, Error))old)(self, s, signing, &why)) return YES;
            if (error) *error = why;
            if (why.code != 81 || ![why.domain isEqual:@"MIInstallerErrorDomain"]) return NO;
            return leftBehind(self) ? allow(NO, self, nil, error) : NO;
        });
    }
    {   // The same on iOS 17, which also says for whom. Passed on as it is, whatever it is.
        SEL s = sel_registerName("hasNoConflictsWithOtherInstalledEntitiesForSigningInfo:forPersona:error:");
        __block IMP old = NULL;
        old = hook(objc_getClass("MIExecutableBundle"), sel_getName(s), ^BOOL(id self, id signing, uintptr_t persona, Error error) {
            NSError *why = nil;
            if (((BOOL (*)(id, SEL, id, uintptr_t, Error))old)(self, s, signing, persona, &why)) return YES;
            if (error) *error = why;
            if (why.code != 81 || ![why.domain isEqual:@"MIInstallerErrorDomain"]) return NO;
            return leftBehind(self) ? allow(NO, self, nil, error) : NO;
        });
    }
}

// ----------------------------------------------------------------------------------------------- downloading

// appstored shares AMSDevice and its cached User-Agent with sign-in. Leave both alone and
// change only the outgoing copy for app purchases and update checks. Authentication can
// use the very same buy host, and a return URL in the query can mention buyProduct.
static BOOL purchaseURL(NSURL *url) {
    if (![url.path isEqual:@"/WebObjects/MZBuy.woa/wa/buyProduct"]) return NO;
    NSString *host = url.host.lowercaseString;
    return [host isEqual:@"buy.itunes.apple.com"] ||
        (host.length && [host rangeOfString:@"^p[0-9]+-buy\\.itunes\\.apple\\.com$" options:NSRegularExpressionSearch].location != NSNotFound);
}

static BOOL updatesURL(NSURL *url) {
    // The catalog API (app pages, search, updates) decides what version of an app this phone can have.
    // All of its hosts answer above 17 with the app as it is today; the sign-in hosts are not among them.
    NSString *host = url.host.lowercaseString;
    return host.length && [host rangeOfString:@"^amp-api[a-z-]*\\.apps\\.apple\\.com$" options:NSRegularExpressionSearch].location != NSNotFound;
}

static NSURLRequest *withStoreAgent(NSURLRequest *request, NSString *version, NSString *build) {
    NSString *agent = [request valueForHTTPHeaderField:@"User-Agent"];
    if (!agent.length) return request;
    NSString *now = [agent stringByReplacingOccurrencesOfString:@"(?<![A-Za-z])iOS/[0-9.]+" withString:[@"iOS/" stringByAppendingString:version]
                                                        options:NSRegularExpressionSearch range:NSMakeRange(0, agent.length)];
    now = [now stringByReplacingOccurrencesOfString:@"(?<![A-Za-z])build/[0-9A-Za-z]+" withString:[@"build/" stringByAppendingString:build]
                                            options:NSRegularExpressionSearch range:NSMakeRange(0, now.length)];
    if ([now isEqual:agent]) return request;
    NSMutableURLRequest *copy = [request mutableCopy];
    [copy setValue:now forHTTPHeaderField:@"User-Agent"];
    return copy;
}
static NSURLRequest *withStoreVersion(NSURLRequest *request) {
    NSURL *url = request.URL;
    if (![url.scheme.lowercaseString isEqual:@"https"]) return request;
    BOOL purchase = purchaseURL(url);
    if (!purchase && !updatesURL(url)) return request;
    // Read the switches once so the body and User-Agent always agree.
    BOOL newest = ELDecryptDay() == ELDecryptDayAll;
    if (!newest && !enabled()) return request;
    NSString *version = onIOS17() ? (spoofFallback() ? kVersion : kSpoofVersion) : newest ? kNewestVersion : kVersion;
    NSString *build = onIOS17() ? (spoofFallback() ? kBuild : kSpoofBuild) : newest ? kNewestBuild : kBuild;
    request = withStoreAgent(request, version, build);
    if (!purchase || !request.HTTPBody) return request;
    NSPropertyListFormat format = NSPropertyListXMLFormat_v1_0;
    NSMutableDictionary *body = [NSPropertyListSerialization propertyListWithData:request.HTTPBody options:NSPropertyListMutableContainers format:&format error:nil];
    if (![body isKindOfClass:NSDictionary.class]) return request;
    BOOL changed = NO;
    for (NSString *key in @[@"osVersion", @"mtOsVersion"]) if (body[key]) { body[key] = version; changed = YES; }
    for (NSString *key in @[@"osBuildNumber", @"mtOsBuildNumber"]) if (body[key]) { body[key] = build; changed = YES; }
    NSData *data = changed ? [NSPropertyListSerialization dataWithPropertyList:body format:format options:0 error:nil] : nil;
    if (!data) return request;
    NSMutableURLRequest *copy = [request mutableCopy];
    copy.HTTPBody = data;
    [copy setValue:[NSString stringWithFormat:@"%lu", (unsigned long)data.length] forHTTPHeaderField:@"Content-Length"];
    return copy;
}

// The version has to be the device's own (AMSDevice), not only what the purchase says: with pull request 134, which changed only the requests for
// purchases and updates, the App Store refused every app for iOS 18 ("requires iOS 18.0 or later"; Strava, 28 December).
static void hookStore(void) {
    dlopen("/System/Library/PrivateFrameworks/AppleMediaServices.framework/AppleMediaServices", RTLD_LAZY);
    Class session = objc_getClass("AMSURLSession");
    {
        SEL s = sel_registerName("dataTaskWithRequest:completionHandler:");
        __block IMP old = NULL;
        old = hook(session, sel_getName(s), ^id(id self, NSURLRequest *request, id handler) {
            return ((id (*)(id, SEL, id, id))old)(self, s, withStoreVersion(request), handler);
        });
    }
    {
        SEL s = sel_registerName("dataTaskWithRequest:");
        __block IMP old = NULL;
        old = hook(session, sel_getName(s), ^id(id self, NSURLRequest *request) {
            return ((id (*)(id, SEL, id))old)(self, s, withStoreVersion(request));
        });
    }
    // What appstored puts in a request besides the User-Agent (X-MMe-Client-Info and others) is built from AMSDevice's
    // system version and build. Give it the same newer version, or the purchase still says 17.2.
    Class device = object_getClass(objc_getClass("AMSDevice"));
    for (NSString *name in @[@"productVersion", @"buildVersion"]) {
        SEL s = NSSelectorFromString(name); const BOOL isBuild = [name isEqual:@"buildVersion"];
        __block IMP old = NULL;
        old = hook(device, sel_getName(s), ^id(id self) {
            NSString *newer = isBuild ? ((onIOS17() && !spoofFallback()) ? kSpoofBuild : kBuild) : pageVersion();
            return newer ?: ((id (*)(id, SEL))old)(self, s);
        });
    }
}

// ------------------------------------------------------------------------------------------------- list of updates

// appstored keeps the updates it was given, and tells Apple that those are installed. Apple then has nothing newer to send, and what it does not
// send stays: after the switch was turned off, updates for iOS 18 were offered for good, however often the list was asked for. So the ones that wait
// are forgotten when the version that Apple is told has changed. Not those that are being installed (another state), nor what was installed (1).
static int forgetUpdates(const char *path) {
    sqlite3 *db = NULL; int forgotten = -1;
    if (sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, NULL) == SQLITE_OK) {
        sqlite3_busy_timeout(db, 3000);
        for (NSString *table in @[@"app_updates", @"mapi_app_update"]) {        // the second has what the newer kind of request brings
            NSString *sql = [NSString stringWithFormat:@"DELETE FROM %@ WHERE update_state = 0", table];
            if (sqlite3_exec(db, sql.UTF8String, NULL, NULL, NULL) == SQLITE_OK) forgotten = MAX(forgotten, 0) + sqlite3_changes(db);
        }
    }
    sqlite3_close(db);
    return forgotten;                   // -1: it is not the one with the updates
}
static void forgetOldUpdates(void) {
    // one26: pageVersion is this fork's storeVersion; when the spoof is off, Apple is told the system's own version.
    NSString *const key = @"EncoreLiteListVersion";
    NSString *now = pageVersion() ?: [NSString stringWithFormat:@"%ld.%ld", (long)NSProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                                                                           (long)NSProcessInfo.processInfo.operatingSystemVersion.minorVersion];
    @synchronized (key) {
        if (!now.length || [[NSUserDefaults.standardUserDefaults stringForKey:key] isEqual:now]) return;
        int forgotten = -1; char path[MAXPATHLEN];
        // Its folder has a different name on every phone, but appstored has it open.
        for (int fd = 3; fd < 512 && forgotten < 0; fd++)
            if (!fcntl(fd, F_GETPATH, path) && strstr(path, "/Persistence/") && !strcmp(path + strlen(path) - 3, ".db")) forgotten = forgetUpdates(path);
        os_log(OS_LOG_DEFAULT, "EncoreInstaller: the store is told iOS %{public}@ now, %d waiting updates forgotten", now, forgotten);
        if (forgotten >= 0) [NSUserDefaults.standardUserDefaults setObject:now forKey:key];
    }
}
// Whoever asks for a new list: the App Store the first, the control app the second.
static void hookUpdates(void) {
    for (NSArray<NSString *> *place in @[@[@"UpdatesService", @"reloadFromServerWithReplyHandler:"], @[@"SoftwareUpdateListener", @"reloadFromServerWithCompletionBlock:"]]) {
        SEL s = NSSelectorFromString(place[1]);
        __block IMP old = NULL;
        old = hook(NSClassFromString(place[0]), sel_getName(s), ^(id self, id reply) {
            @autoreleasepool { forgetOldUpdates(); }
            ((void (*)(id, SEL, id))old)(self, s, reply);
        });
    }
}

// ------------------------------------------------------------------------------------------------- store pages

static NSInteger number(id value) {     // a JSValue
    SEL s = sel_registerName("toInt32");
    if ([value respondsToSelector:s]) return ((int32_t (*)(id, SEL))objc_msgSend)(value, s);
    return [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : NSIntegerMax;
}

// The scripts behind the store's pages ask the host whether the system is new enough for an app, and put a banner on its
// page when it is not. Only they get the newer answer: the App Store's own code goes on seeing the real version.
static void hookPages(void) {
    dlopen("/System/Library/PrivateFrameworks/JetEngine.framework/JetEngine", RTLD_LAZY);
    SEL s = sel_registerName("isOSAtLeast:::");
    __block IMP old = NULL;
    old = hook(objc_getClass("JetEngine.JSHostObject"), sel_getName(s), ^BOOL(id self, id major, id minor, id patch) {
        if (((BOOL (*)(id, SEL, id, id, id))old)(self, s, major, minor, patch)) return YES;
        NSArray<NSString *> *newest = [pageVersion() componentsSeparatedByString:@"."];
        if (!newest) return NO;
        const NSInteger wanted = number(major), newestMajor = newest[0].integerValue, newestMinor = newest[1].integerValue;
        return (wanted < newestMajor || (wanted == newestMajor && number(minor) <= newestMinor));
    });
}

// ------------------------------------------------------------------------------------------------- TestFlight

// Only TestFlight and its bundled frameworks should see the newer OS. UIKit and other system
// callers still need the real version, as do compiler availability checks.
static BOOL testFlightCaller(const void *address) {
    Dl_info info;
    return dladdr(address, &info) && info.dli_fname &&
        (strstr(info.dli_fname, "/TestFlight.app/") || strstr(info.dli_fname, "/TestFlightCore.framework/")) && enabled();
}

static const NSOperatingSystemVersion betaOS = {18, 7, 0};
static IMP realOS, realOSString, realAtLeast, realDeviceVersion;

static NSOperatingSystemVersion betaVersion(id self, SEL cmd) {
    if (testFlightCaller(__builtin_return_address(0))) return betaOS;
    return ((NSOperatingSystemVersion (*)(id, SEL))realOS)(self, cmd);
}

static NSString *betaVersionString(id self, SEL cmd) {
    if (testFlightCaller(__builtin_return_address(0))) return @"Version 18.7 (Build 22H20)";
    return ((NSString *(*)(id, SEL))realOSString)(self, cmd);
}

static BOOL betaAtLeast(id self, SEL cmd, NSOperatingSystemVersion wanted) {
    if (!testFlightCaller(__builtin_return_address(0)))
        return ((BOOL (*)(id, SEL, NSOperatingSystemVersion))realAtLeast)(self, cmd, wanted);
    if (wanted.majorVersion != betaOS.majorVersion) return wanted.majorVersion < betaOS.majorVersion;
    if (wanted.minorVersion != betaOS.minorVersion) return wanted.minorVersion < betaOS.minorVersion;
    return wanted.patchVersion <= betaOS.patchVersion;
}

static NSString *betaDeviceVersion(id self, SEL cmd) {
    if (testFlightCaller(__builtin_return_address(0))) return @"18.7";
    return ((NSString *(*)(id, SEL))realDeviceVersion)(self, cmd);
}

// Use direct IMPs so the return address above belongs to the caller, not a block trampoline.
static IMP replaceVersion(Class cls, SEL selector, IMP replacement) {
    Method method = cls ? class_getInstanceMethod(cls, selector) : NULL;
    return method ? method_setImplementation(method, replacement) : NULL;
}

// The App Store app itself compares an app's minimum system with the one this phone has, and refuses ("update to iOS 26.0
// to download") when that is the real 17.2 although its pages were already told otherwise. It is not the process that signs
// in, so the same version its pages get is given to its own checks. (One26)
static NSOperatingSystemVersion storeSystem(void) {
    NSArray<NSString *> *parts = [pageVersion() componentsSeparatedByString:@"."];
    NSOperatingSystemVersion v = {0, 0, 0};
    if (parts.count > 0) v.majorVersion = parts[0].integerValue;
    if (parts.count > 1) v.minorVersion = parts[1].integerValue;
    return v;
}
static NSOperatingSystemVersion storeOSVersion(id self, SEL cmd) { return storeSystem(); }
static NSString *storeOSVersionString(id self, SEL cmd) {
    NSOperatingSystemVersion v = storeSystem();
    return [NSString stringWithFormat:@"Version %ld.%ld (Build %@)", (long)v.majorVersion, (long)v.minorVersion, kSpoofBuild];
}
static BOOL storeOSAtLeast(id self, SEL cmd, NSOperatingSystemVersion wanted) {
    NSOperatingSystemVersion v = storeSystem();
    if (wanted.majorVersion != v.majorVersion) return wanted.majorVersion < v.majorVersion;
    if (wanted.minorVersion != v.minorVersion) return wanted.minorVersion < v.minorVersion;
    return wanted.patchVersion <= v.patchVersion;
}
static NSString *storeDeviceVersion(id self, SEL cmd) {
    NSOperatingSystemVersion v = storeSystem();
    return [NSString stringWithFormat:@"%ld.%ld", (long)v.majorVersion, (long)v.minorVersion];
}
static void hookAppStoreVersion(void) {
    Class process = object_getClass(NSProcessInfo.processInfo);
    replaceVersion(process, @selector(operatingSystemVersion), (IMP)storeOSVersion);
    replaceVersion(process, @selector(operatingSystemVersionString), (IMP)storeOSVersionString);
    replaceVersion(process, @selector(isOperatingSystemAtLeastVersion:), (IMP)storeOSAtLeast);
    replaceVersion(objc_getClass("UIDevice"), sel_registerName("systemVersion"), (IMP)storeDeviceVersion);
    // The App Store app builds catalog and purchase requests itself, with AMSURLRequestEncoder: its device fields come
    // from AMSDevice too.
    dlopen("/System/Library/PrivateFrameworks/AppleMediaServices.framework/AppleMediaServices", RTLD_LAZY);
    Class device = object_getClass(objc_getClass("AMSDevice"));
    for (NSString *name in @[@"productVersion", @"buildVersion"]) {
        SEL s = NSSelectorFromString(name); const BOOL isBuild = [name isEqual:@"buildVersion"];
        __block IMP old = NULL;
        old = hook(device, sel_getName(s), ^id(id self) {
            NSString *newer = isBuild ? ((onIOS17() && !spoofFallback()) ? kSpoofBuild : kBuild) : pageVersion();
            return newer ?: ((id (*)(id, SEL))old)(self, s);
        });
    }
}

static void hookTestFlight(void) {
    Class process = object_getClass(NSProcessInfo.processInfo);
    realOS = replaceVersion(process, @selector(operatingSystemVersion), (IMP)betaVersion);
    realOSString = replaceVersion(process, @selector(operatingSystemVersionString), (IMP)betaVersionString);
    realAtLeast = replaceVersion(process, @selector(isOperatingSystemAtLeastVersion:), (IMP)betaAtLeast);
    realDeviceVersion = replaceVersion(objc_getClass("UIDevice"), sel_registerName("systemVersion"), (IMP)betaDeviceVersion);

    dlopen("/System/Library/PrivateFrameworks/AppleMediaServices.framework/AppleMediaServices", RTLD_LAZY);
    Class device = object_getClass(objc_getClass("AMSDevice"));
    for (NSArray *pair in @[@[@"productVersion", @"18.7"], @[@"buildVersion", @"22H20"]]) {
        SEL s = NSSelectorFromString(pair[0]);
        NSString *value = pair[1];
        __block IMP old = NULL;
        old = hook(device, sel_getName(s), ^id(id self) { return enabled() ? value : ((id (*)(id, SEL))old)(self, s); });
    }
}

__attribute__((constructor)) static void start(void) {
    // Nothing at all while the App Store is still being loaded: EncoreStore.m says why.
    if (!strcmp(getprogname(), "AppStore")) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (ELSystemHere()) { hookPages(); hookAppStoreVersion(); } });
        return;
    }
    @autoreleasepool {
        // iOS 17 has the same methods with the same types, except the one about conflicts, which hook() then leaves out.
        if (!ELSystemHere()) return;
        if (!strcmp(getprogname(), "TestFlight")) {
            if ([NSBundle.mainBundle.bundleIdentifier isEqual:@"com.apple.TestFlight"]) hookTestFlight();
            return;
        }
        hookInstaller();
        if (!strcmp(getprogname(), "appstored")) { hookStore(); hookUpdates(); }
        os_log(OS_LOG_DEFAULT, "EncoreInstaller: loaded in %{public}s", getprogname());
    }
}
