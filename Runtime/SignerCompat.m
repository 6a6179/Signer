// Goes into apps that lose something by being signed again, and that would rather crash than do without it.
//
// The new developer's profile cannot give an app its old app groups, its old keychain groups or its iCloud containers.
// Many apps never check whether they got them. So this gives them something else that works the same for the app itself:
// a folder and preferences of its own in place of a group's, and its own part of the keychain in place of one that it
// shared. Nothing leaves the app that way.
//
// `SignerCompat.plist` in the bundle says what was lost. Signer writes it, because it knows both signatures.
//
// The parts about app groups follow Shims/ipa-groups-ios.m of ayush5harma/eider, and those about the keychain and
// CloudKit follow TrapNewz/SideloadFixRemastered. Both have the MIT licence, see THIRD_PARTY_NOTICES.md.

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <mach-o/loader.h>
#import <objc/runtime.h>
#import <os/log.h>

/// Makes everybody in the process call another function. The system does this once, when the app starts, for libraries
/// that are named in its load commands. In here, the old name still means the old function.
#define REPLACE(function, replacement) \
    __attribute__((used, section("__DATA,__interpose"))) static const struct { \
        const void *replacement, *function; \
    } replace_##function = {(const void *)&replacement, (const void *)&function}

static NSDictionary *Setup(void) {
    static NSDictionary *setup;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *file = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"SignerCompat.plist"];
        setup = [NSDictionary dictionaryWithContentsOfFile:file] ?: @{};
    });
    return setup;
}

static BOOL IsLostGroup(NSString *name) {
    return [name isKindOfClass:NSString.class] && [Setup()[@"AppGroups"] containsObject:name];
}

static IMP Swap(Class target, SEL selector, IMP replacement) {
    Method method = target ? class_getInstanceMethod(target, selector) : NULL;
    if (method == NULL) return NULL;
    IMP original = method_getImplementation(method);
    if (class_addMethod(target, selector, replacement, method_getTypeEncoding(method))) return original;
    return method_setImplementation(method, replacement);
}

#pragma mark - Folders of app groups

static NSURL *(*originalContainer)(id, SEL, NSString *);

static NSURL *Container(id self, SEL selector, NSString *group) {
    NSURL *container = originalContainer(self, selector, group);
    if (container || !IsLostGroup(group) || [group containsString:@"/"]) return container;
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Group Containers"];
    container = [NSURL fileURLWithPath:[path stringByAppendingPathComponent:group] isDirectory:YES];
    // The system's own ones have these from the start, and apps rely on it.
    for (NSString *folder in @[@"Library/Caches", @"Library/Application Support", @"Library/Preferences"]) {
        [NSFileManager.defaultManager createDirectoryAtURL:[container URLByAppendingPathComponent:folder]
                               withIntermediateDirectories:YES attributes:nil error:NULL];
    }
    return container;
}

#pragma mark - Preferences of app groups

/// Under this name the system keeps them like any other preferences of the app. Under that of the group it would look
/// for a folder that the app may not open.
static NSString *Domain(NSString *name) {
    return IsLostGroup(name) ? [@"signer." stringByAppendingString:name] : name;
}

static CFStringRef CFDomain(CFStringRef name) {
    // Some of these stand for "this app" and are compared by where they are, so they must not be touched.
    return name && CFGetTypeID(name) == CFStringGetTypeID() && IsLostGroup((__bridge NSString *)name)
        ? (__bridge CFStringRef)Domain((__bridge NSString *)name) : name;
}

static CFPropertyListRef CopyAppValue(CFStringRef key, CFStringRef app) {
    return CFPreferencesCopyAppValue(key, CFDomain(app));
}
static void SetAppValue(CFStringRef key, CFPropertyListRef value, CFStringRef app) {
    CFPreferencesSetAppValue(key, value, CFDomain(app));
}
static Boolean AppSynchronize(CFStringRef app) { return CFPreferencesAppSynchronize(CFDomain(app)); }
static Boolean GetAppBoolean(CFStringRef key, CFStringRef app, Boolean *isValid) {
    return CFPreferencesGetAppBooleanValue(key, CFDomain(app), isValid);
}
static CFIndex GetAppInteger(CFStringRef key, CFStringRef app, Boolean *isValid) {
    return CFPreferencesGetAppIntegerValue(key, CFDomain(app), isValid);
}
static CFPropertyListRef CopyValue(CFStringRef key, CFStringRef app, CFStringRef user, CFStringRef host) {
    return CFPreferencesCopyValue(key, CFDomain(app), user, host);
}
static void SetValue(CFStringRef key, CFPropertyListRef value, CFStringRef app, CFStringRef user, CFStringRef host) {
    CFPreferencesSetValue(key, value, CFDomain(app), user, host);
}
static Boolean Synchronize(CFStringRef app, CFStringRef user, CFStringRef host) {
    return CFPreferencesSynchronize(CFDomain(app), user, host);
}
static CFArrayRef CopyKeyList(CFStringRef app, CFStringRef user, CFStringRef host) {
    return CFPreferencesCopyKeyList(CFDomain(app), user, host);
}
REPLACE(CFPreferencesCopyAppValue, CopyAppValue);
REPLACE(CFPreferencesSetAppValue, SetAppValue);
REPLACE(CFPreferencesAppSynchronize, AppSynchronize);
REPLACE(CFPreferencesGetAppBooleanValue, GetAppBoolean);
REPLACE(CFPreferencesGetAppIntegerValue, GetAppInteger);
REPLACE(CFPreferencesCopyValue, CopyValue);
REPLACE(CFPreferencesSetValue, SetValue);
REPLACE(CFPreferencesSynchronize, Synchronize);
REPLACE(CFPreferencesCopyKeyList, CopyKeyList);

// `NSUserDefaults` does not go through these functions.
static id (*originalInitSuite)(id, SEL, NSString *);
static void (*originalAddSuite)(id, SEL, NSString *);
static void (*originalRemoveSuite)(id, SEL, NSString *);
static NSDictionary *(*originalDomain)(id, SEL, NSString *);
static void (*originalSetDomain)(id, SEL, NSDictionary *, NSString *);
static void (*originalRemoveDomain)(id, SEL, NSString *);

static id InitSuite(id self, SEL selector, NSString *name) { return originalInitSuite(self, selector, Domain(name)); }
static void AddSuite(id self, SEL selector, NSString *name) { originalAddSuite(self, selector, Domain(name)); }
static void RemoveSuite(id self, SEL selector, NSString *name) { originalRemoveSuite(self, selector, Domain(name)); }
static NSDictionary *PersistentDomain(id self, SEL selector, NSString *name) {
    return originalDomain(self, selector, Domain(name));
}
static void SetPersistentDomain(id self, SEL selector, NSDictionary *domain, NSString *name) {
    originalSetDomain(self, selector, domain, Domain(name));
}
static void RemovePersistentDomain(id self, SEL selector, NSString *name) {
    originalRemoveDomain(self, selector, Domain(name));
}

#pragma mark - What the app reads about itself

typedef struct __SecTask *SecTaskRef;
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error);

/// Apps ask their own signature which groups they have, and use the answer without a second look.
static CFTypeRef CopyEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error) {
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, entitlement, error);
    NSArray *groups = Setup()[@"AppGroups"];
    if (value || entitlement == NULL || groups.count == 0
        || !CFEqual(entitlement, CFSTR("com.apple.security.application-groups"))) return value;
    if (error && *error) {
        CFRelease(*error);
        *error = NULL;
    }
    return CFBridgingRetain(groups);
}
REPLACE(SecTaskCopyValueForEntitlement, CopyEntitlement);

/// Others look for a section that the simulator puts the entitlements into, and take their own signature apart when
/// there is none. With one there, they never get that far.
static uint8_t *SectionData(const struct mach_header_64 *header, const char *segment, const char *section,
                            unsigned long *size) {
    uint8_t *data = getsectiondata(header, segment, section, size);
    if (data || header == NULL || segment == NULL || section == NULL || strcmp(segment, "__TEXT") != 0
        || strcmp(section, "__entitlements") != 0 || (const void *)header != (const void *)_dyld_get_image_header(0)) return data;
    NSData *entitlements = Setup()[@"Entitlements"];
    if (entitlements.length == 0) return NULL;
    if (size) *size = entitlements.length;
    return (uint8_t *)entitlements.bytes;
}
REPLACE(getsectiondata, SectionData);

#pragma mark - Keychain

/// Without the group when it is one of the old developer's. iOS then uses the app's own, which its extensions have as
/// well, since Signer puts the same one first for all of them.
static NSDictionary *WithoutOldGroup(CFDictionaryRef query) {
    NSDictionary *old = (__bridge NSDictionary *)query;
    if (![old isKindOfClass:NSDictionary.class]) return old;
    NSString *group = old[(__bridge id)kSecAttrAccessGroup];
    if (![group isKindOfClass:NSString.class]) return old;
    for (NSString *team in Setup()[@"OldTeams"]) {
        if (![group hasPrefix:team]) continue;
        NSMutableDictionary *new = [old mutableCopy];
        [new removeObjectForKey:(__bridge id)kSecAttrAccessGroup];
        return new;
    }
    return old;
}

static OSStatus Add(CFDictionaryRef item, CFTypeRef *result) {
    return SecItemAdd((__bridge CFDictionaryRef)WithoutOldGroup(item), result);
}
static OSStatus CopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    return SecItemCopyMatching((__bridge CFDictionaryRef)WithoutOldGroup(query), result);
}
static OSStatus Update(CFDictionaryRef query, CFDictionaryRef changes) {
    return SecItemUpdate((__bridge CFDictionaryRef)WithoutOldGroup(query), (__bridge CFDictionaryRef)WithoutOldGroup(changes));
}
static OSStatus Delete(CFDictionaryRef query) { return SecItemDelete((__bridge CFDictionaryRef)WithoutOldGroup(query)); }
REPLACE(SecItemAdd, Add);
REPLACE(SecItemCopyMatching, CopyMatching);
REPLACE(SecItemUpdate, Update);
REPLACE(SecItemDelete, Delete);

#pragma mark - CloudKit

/// CloudKit ends an app that asks for a container without being allowed to. Without a container most of them carry on.
static id NoContainer(id self, SEL selector, id identifier) { return nil; }

#pragma mark - Start

__attribute__((constructor)) static void Start(void) {
    @autoreleasepool {
        if ([Setup()[@"AppGroups"] count] > 0) {
            originalContainer = (void *)Swap(NSFileManager.class,
                @selector(containerURLForSecurityApplicationGroupIdentifier:), (IMP)Container);
            Class defaults = NSUserDefaults.class;
            originalInitSuite = (void *)Swap(defaults, @selector(initWithSuiteName:), (IMP)InitSuite);
            originalAddSuite = (void *)Swap(defaults, @selector(addSuiteNamed:), (IMP)AddSuite);
            originalRemoveSuite = (void *)Swap(defaults, @selector(removeSuiteNamed:), (IMP)RemoveSuite);
            originalDomain = (void *)Swap(defaults, @selector(persistentDomainForName:), (IMP)PersistentDomain);
            originalSetDomain = (void *)Swap(defaults, @selector(setPersistentDomain:forName:), (IMP)SetPersistentDomain);
            originalRemoveDomain = (void *)Swap(defaults, @selector(removePersistentDomainForName:), (IMP)RemovePersistentDomain);
        }
        if ([Setup()[@"NoCloud"] boolValue]) {
            Swap(NSClassFromString(@"CKContainer"), NSSelectorFromString(@"_initWithContainerIdentifier:"), (IMP)NoContainer);
        }
        os_log(os_log_create("signer.runtime", "compat"), "standing in for %lu app groups",
               (unsigned long)[Setup()[@"AppGroups"] count]);
    }
}
