#import "SystemApps.h"

#import <CoreServices/CoreServices.h>
#import <TargetConditionals.h>
#import <objc/message.h>

#if TARGET_OS_IPHONE

static id SharedWorkspace(void) {
    Class workspace = NSClassFromString(@"LSApplicationWorkspace");
    SEL shared = NSSelectorFromString(@"defaultWorkspace");
    if (workspace == Nil || ![workspace respondsToSelector:shared]) return nil;
    return ((id(*)(id, SEL))objc_msgSend)(workspace, shared);
}

/// The object a no-argument method returns, or nil when there is no such method or the type is not the expected one.
static id Ask(id object, NSString *name, Class expected) {
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) return nil;
    id value = ((id(*)(id, SEL))objc_msgSend)(object, selector);
    return [value isKindOfClass:expected] ? value : nil;
}

NSProgress *SystemAppsInstallProgress(NSString *bundleID) {
    @try {
        id workspace = SharedWorkspace();
        SEL selector = NSSelectorFromString(@"installProgressForBundleID:makeSynchronous:");
        if (![workspace respondsToSelector:selector]) return nil;
        // The second argument is a plain byte. Passing it through performSelector:withObject:withObject: hands over a
        // pointer instead, which only works by luck.
        id progress = ((id(*)(id, SEL, NSString *, unsigned char))objc_msgSend)(workspace, selector, bundleID, 1);
        return [progress isKindOfClass:[NSProgress class]] ? progress : nil;
    } @catch (NSException *exception) {
        return nil;
    }
}

NSDictionary<NSString *, id> *SystemAppsRecord(NSString *bundleID) {
    @try {
        Class proxyClass = NSClassFromString(@"LSApplicationProxy");
        SEL lookup = NSSelectorFromString(@"applicationProxyForIdentifier:");
        if (proxyClass == Nil || ![proxyClass respondsToSelector:lookup]) return nil;
        id proxy = ((id(*)(id, SEL, NSString *))objc_msgSend)(proxyClass, lookup, bundleID);
        if (proxy == nil) return nil;

        NSMutableDictionary<NSString *, id> *record = [NSMutableDictionary dictionary];
        id state = Ask(proxy, @"appState", [NSObject class]);
        SEL isInstalled = NSSelectorFromString(@"isInstalled");
        if ([state respondsToSelector:isInstalled]) {
            record[@"installed"] = @(((BOOL(*)(id, SEL))objc_msgSend)(state, isInstalled));
        }
        record[@"version"] = Ask(proxy, @"shortVersionString", [NSString class]);
        record[@"build"] = Ask(proxy, @"bundleVersion", [NSString class]);
        record[@"team"] = Ask(proxy, @"teamID", [NSString class]);
        record[@"path"] = [Ask(proxy, @"bundleURL", [NSURL class]) path];
        record[@"registered"] = Ask(proxy, @"registeredDate", [NSDate class]);
        return record.count > 0 ? record : nil;
    } @catch (NSException *exception) {
        return nil;
    }
}

BOOL SystemAppsDeclareType(NSString *identifier) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    // The new way to ask may remember an earlier no. This one goes to the system every time.
    CFDictionaryRef declaration = UTTypeCopyDeclaration((__bridge CFStringRef)identifier);
#pragma clang diagnostic pop
    if (declaration == NULL) return NO;
    CFRelease(declaration);
    return YES;
}

BOOL SystemAppsOpen(NSString *bundleID) {
    @try {
        id workspace = SharedWorkspace();
        SEL selector = NSSelectorFromString(@"openApplicationWithBundleID:");
        if (![workspace respondsToSelector:selector]) return NO;
        return ((BOOL(*)(id, SEL, NSString *))objc_msgSend)(workspace, selector, bundleID);
    } @catch (NSException *exception) {
        return NO;
    }
}

BOOL SystemAppsGoHome(void) {
    @try {
        Class applicationClass = NSClassFromString(@"UIApplication");
        SEL shared = NSSelectorFromString(@"sharedApplication"), suspend = NSSelectorFromString(@"suspend");
        if (applicationClass == Nil || ![applicationClass respondsToSelector:shared]) return NO;
        id application = ((id(*)(id, SEL))objc_msgSend)(applicationClass, shared);
        if (![application respondsToSelector:suspend]) return NO;
        ((void (*)(id, SEL))objc_msgSend)(application, suspend);
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

#else

NSProgress *SystemAppsInstallProgress(NSString *bundleID) { return nil; }
NSDictionary<NSString *, id> *SystemAppsRecord(NSString *bundleID) { return nil; }
BOOL SystemAppsDeclareType(NSString *identifier) { return NO; }
BOOL SystemAppsOpen(NSString *bundleID) { return NO; }
BOOL SystemAppsGoHome(void) { return NO; }

#endif
