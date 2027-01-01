// Goes into apps that get tweaks. It loads them, and it stands in for the library they expect to find on a jailbroken
// device. Substrate, Substitute, libhooker and ElleKit all offer the functions below.
//
// Nothing in here changes code in memory, because iOS ends apps that try. This is what works without:
//
//   - Hooks of Objective-C methods, which are most of what tweaks do. The Objective-C runtime has a way for that.
//   - Hooks of C functions, as far as they are called through a pointer. That is how an app calls everything that is
//     not a part of itself, such as the functions of iOS.
//
// Everything else does nothing, says so in the log, and leaves the tweak with something that it can safely call.

#import <Foundation/Foundation.h>
#import <TargetConditionals.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <mach/mach.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <os/log.h>
#import <stdatomic.h>
#if TARGET_OS_IOS
#import <UIKit/UIKit.h>
#endif

#define EXPORT __attribute__((visibility("default"))) extern

typedef struct mach_header_64 Header;

static os_log_t Log(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("signer.runtime", "tweaks"); });
    return log;
}

#pragma mark - Objective-C methods

EXPORT void MSHookMessageEx(Class target, SEL selector, IMP replacement, IMP *original) {
    Method method = target && selector ? class_getInstanceMethod(target, selector) : NULL;
    if (method == NULL || replacement == NULL) {
        // The tweak was made for another version of the app. Whatever it has in place of the original stays there.
        os_log(Log(), "no method %{public}s in %{public}s", selector ? sel_getName(selector) : "?",
               target ? class_getName(target) : "a class that does not exist");
        return;
    }
    // The way back has to be there before anybody can get to the replacement.
    if (original) *original = method_getImplementation(method);
    // A method that comes from a superclass is left alone there. This class gets one of its own.
    if (!class_addMethod(target, selector, replacement, method_getTypeEncoding(method))) {
        IMP previous = method_setImplementation(method, replacement);
        if (original) *original = previous;
    }
}

EXPORT IMP MSHookMessage(Class target, SEL selector, IMP replacement, const char *prefix) {
    IMP original = NULL;
    MSHookMessageEx(target, selector, replacement, &original);
    return original;
}

/// Puts every method of `hook` into `target`. The ones that were there before end up in `base`.
EXPORT void MSHookClassPair(Class target, Class hook, Class base) {
    unsigned count = 0;
    Method *methods = class_copyMethodList(hook, &count);
    for (unsigned i = 0; i < count; i++) {
        SEL selector = method_getName(methods[i]);
        const char *types = method_getTypeEncoding(methods[i]);
        Method existing = class_getInstanceMethod(target, selector);
        if (existing && base) {
            class_replaceMethod(base, selector, method_getImplementation(existing), method_getTypeEncoding(existing));
        }
        class_replaceMethod(target, selector, method_getImplementation(methods[i]), types);
    }
    free(methods);
}

EXPORT int LBHookMessage(Class target, SEL selector, IMP replacement, IMP *original) {
    if (target == Nil || class_getInstanceMethod(target, selector) == NULL) return 1;
    MSHookMessageEx(target, selector, replacement, original);
    return 0;
}

#pragma mark - C functions

typedef struct {
    void *from, *to;
} Redirect;

// Libraries that get loaded later need the same changes. dyld says so while it holds a lock of its own, so nobody may
// wait for it with a lock held: readers only look at as many entries as `redirectCount` says are complete.
static Redirect redirects[1024];
static atomic_uint redirectCount;
static os_unfair_lock writing = OS_UNFAIR_LOCK_INIT;

extern const Header _mh_dylib_header;

/// Imports are read-only once dyld is done with them.
static BOOL Store(void **slot, void *value) {
    vm_address_t start = (vm_address_t)slot;
    vm_size_t size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    if (vm_region_64(mach_task_self(), &start, &size, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count,
                     &object) != KERN_SUCCESS) return NO;

    vm_address_t page = (vm_address_t)slot & ~(vm_address_t)(vm_page_size - 1);
    BOOL isLocked = !(info.protection & VM_PROT_WRITE);
    vm_prot_t open = VM_PROT_READ | VM_PROT_WRITE;
    if (isLocked && vm_protect(mach_task_self(), page, vm_page_size, false, open) != KERN_SUCCESS
        && vm_protect(mach_task_self(), page, vm_page_size, false, open | VM_PROT_COPY) != KERN_SUCCESS) return NO;
    *slot = value;
    if (isLocked) vm_protect(mach_task_self(), page, vm_page_size, false, info.protection);
    return YES;
}

/// Changes every import of one function in a program or library to another one. Returns how many there were.
static unsigned Apply(Redirect redirect, const Header *header, intptr_t slide) {
    // The libraries of iOS are all in one block of memory that they share, and that no app can change.
    if (header->magic != MH_MAGIC_64 || header->flags & MH_DYLIB_IN_CACHE || header == &_mh_dylib_header) return 0;
    unsigned changed = 0;
    const struct load_command *command = (const void *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct segment_command_64 *segment = (const void *)command;
        if (command->cmd == LC_SEGMENT_64 && segment->initprot & VM_PROT_WRITE) {
            const struct section_64 *section = (const void *)(segment + 1);
            for (uint32_t j = 0; j < segment->nsects; j++, section++) {
                uint32_t type = section->flags & SECTION_TYPE;
                if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS) continue;
                void **slots = (void **)(section->addr + slide);
                for (uint64_t k = 0; k < section->size / sizeof(void *); k++) {
                    if (slots[k] == redirect.from && Store(&slots[k], redirect.to)) changed++;
                }
            }
        }
        command = (const void *)((const char *)command + command->cmdsize);
    }
    return changed;
}

static void ApplyAll(const struct mach_header *header, intptr_t slide) {
    unsigned count = atomic_load_explicit(&redirectCount, memory_order_acquire);
    for (unsigned i = 0; i < count; i++) Apply(redirects[i], (const Header *)header, slide);
}

EXPORT void MSHookFunction(void *function, void *replacement, void **original) {
    if (function == NULL || replacement == NULL) {
        os_log(Log(), "asked to hook a function that is not there");
        return;
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{ _dyld_register_func_for_add_image(ApplyAll); });

    os_unfair_lock_lock(&writing);
    unsigned count = atomic_load_explicit(&redirectCount, memory_order_relaxed);
    // Another tweak may have been here first. Then this one comes before it, and passes on to it.
    for (unsigned i = 0; i < count; i++) {
        if (redirects[i].from == function) function = redirects[i].to;
    }
    // Always something that can be called, whatever becomes of the hook.
    if (original) *original = function;
    Redirect redirect = {function, replacement};
    BOOL fits = count < sizeof(redirects) / sizeof(*redirects) && function != replacement;
    if (fits) {
        redirects[count] = redirect;
        atomic_store_explicit(&redirectCount, count + 1, memory_order_release);
    }
    os_unfair_lock_unlock(&writing);
    if (!fits) return;

    unsigned changed = 0;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const struct mach_header *header = _dyld_get_image_header(i);
        if (header) changed += Apply(redirect, (const Header *)header, _dyld_get_image_vmaddr_slide(i));
    }
    if (changed == 0) {
        Dl_info info = {0};
        dladdr(function, &info);
        os_log(Log(), "nothing calls %{public}s through a pointer, so its hook has no effect",
               info.dli_sname ? info.dli_sname : "that function");
    }
}

typedef struct {
    void *function, *replacement;
    void **original;
    void *options;
} LHFunctionHook;

EXPORT int LHHookFunctions(const LHFunctionHook *hooks, int count) {
    for (int i = 0; i < count; i++) {
        if (hooks[i].function == NULL || hooks[i].replacement == NULL) return 5;
        MSHookFunction(hooks[i].function, hooks[i].replacement, hooks[i].original);
    }
    return 0;
}

#pragma mark - Memory

// All of these write into code, or make new code. iOS allows neither.

EXPORT void MSHookMemory(void *target, const void *data, size_t size) {
    os_log(Log(), "a tweak wanted to change %zu bytes of code, which iOS does not allow", size);
}

EXPORT int LHPatchMemory(const void *patches, int count) {
    os_log(Log(), "a tweak wanted to change code in %d places, which iOS does not allow", count);
    return 4;
}

EXPORT int LHExecMemory(void **page, void *data, size_t size) {
    os_log(Log(), "a tweak wanted to make %zu bytes of code, which iOS does not allow", size);
    return 0;
}

EXPORT bool MSHookProcess(pid_t process, const char *library) {
    os_log(Log(), "a tweak wanted to get into process %d, which iOS does not allow", process);
    return false;
}

EXPORT const char *LHStrError(int error) {
    static const char *const texts[] = {
        "No error", "There is no such method", "The function is too short", "The function starts in an unusual way",
        "Memory cannot be changed", "There is no such function",
    };
    return error >= 0 && error < 6 ? texts[error] : "Unknown error";
}

#pragma mark - Finding things

EXPORT const void *MSGetImageByName(const char *file) {
    if (file == NULL) return NULL;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strcmp(name, file) == 0) return _dyld_get_image_header(i);
    }
    // The system also knows libraries by other names than the one they were loaded under.
    void *handle = dlopen(file, RTLD_LAZY | RTLD_NOLOAD);
    for (uint32_t i = 0; handle && i < _dyld_image_count(); i++) {
        void *other = dlopen(_dyld_get_image_name(i), RTLD_LAZY | RTLD_NOLOAD);
        if (other) dlclose(other);
        if (other == handle) return _dyld_get_image_header(i);
    }
    return NULL;
}

EXPORT void MSCloseImage(const void *image) {}
EXPORT const void *LHOpenImage(const char *path) { return MSGetImageByName(path); }
EXPORT void LHCloseImage(const void *image) {}

/// Looks through all symbols of a program or library, also those that are not meant for others.
static void *Find(const Header *header, intptr_t slide, const char *name) {
    // The symbols of iOS's own libraries were removed from the block they share.
    if (header->magic != MH_MAGIC_64 || header->flags & MH_DYLIB_IN_CACHE) return NULL;
    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *table = NULL;
    const struct load_command *command = (const void *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct segment_command_64 *segment = (const void *)command;
        if (command->cmd == LC_SEGMENT_64 && strcmp(segment->segname, SEG_LINKEDIT) == 0) linkedit = segment;
        if (command->cmd == LC_SYMTAB) table = (const void *)command;
        command = (const void *)((const char *)command + command->cmdsize);
    }
    if (linkedit == NULL || table == NULL) return NULL;
    const char *file = (const char *)(linkedit->vmaddr + slide - linkedit->fileoff);
    const struct nlist_64 *symbols = (const void *)(file + table->symoff);
    const char *texts = file + table->stroff;
    for (uint32_t i = 0; i < table->nsyms; i++) {
        if (symbols[i].n_type & N_STAB || (symbols[i].n_type & N_TYPE) != N_SECT) continue;
        if (symbols[i].n_un.n_strx < table->strsize && strcmp(texts + symbols[i].n_un.n_strx, name) == 0) {
            return (void *)(symbols[i].n_value + slide);
        }
    }
    return NULL;
}

EXPORT void *MSFindSymbol(const void *image, const char *name) {
    if (name == NULL) return NULL;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const struct mach_header *header = _dyld_get_image_header(i);
        if (header == NULL || (image && header != image)) continue;
        // What a library offers to others is quicker to find, and the only thing to be found in those of iOS.
        void *handle = name[0] == '_' ? dlopen(_dyld_get_image_name(i), RTLD_LAZY | RTLD_NOLOAD) : NULL;
        void *symbol = handle ? dlsym(handle, name + 1) : NULL;
        if (handle) dlclose(handle);
        if (symbol == NULL) symbol = Find((const Header *)header, _dyld_get_image_vmaddr_slide(i), name);
        if (symbol) return symbol;
    }
    return NULL;
}

EXPORT const char *MSFindAddress(const void *image, void **address) {
    Dl_info info;
    if (address == NULL || dladdr(*address, &info) == 0) return NULL;
    *address = info.dli_saddr;
    return info.dli_sname;
}

EXPORT bool LHFindSymbols(const void *image, const char **names, void **symbols, size_t count) {
    bool foundAll = true;
    for (size_t i = 0; i < count; i++) {
        symbols[i] = MSFindSymbol(image, names[i]);
        foundAll = foundAll && symbols[i];
    }
    return foundAll;
}

#pragma mark - Loading

/// Tweaks keep their pictures and texts in folders that only exist on a jailbroken device. Here they are in the app. All
/// other places are the business of the app itself.
static id (*originalBundleInit)(id, SEL, NSString *);

static id BundleInit(id self, SEL selector, NSString *path) {
    NSFileManager *files = NSFileManager.defaultManager;
    BOOL isForTweaks = NO;
    for (NSString *start in @[@"/Library/", @"/var/jb/", @"/private/var/jb/"]) isForTweaks |= [path hasPrefix:start];
    if (isForTweaks && ![files fileExistsAtPath:path]) {
        NSString *moved = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:path.lastPathComponent];
        if ([files fileExistsAtPath:moved]) path = moved;
    }
    return originalBundleInit(self, selector, path);
}

/// What the system says about a library that did not load, without all the places it looked in.
static NSString *Reason(const char *text) {
    NSString *reason = (text ? [NSString stringWithUTF8String:text] : nil) ?: @"no reason given";
    // "dlopen(path, mode): Library not loaded: path", and more lines with more paths. Or in place of what is wrong,
    // "tried: 'path' (what is wrong), 'path' (what is wrong)".
    NSArray<NSArray<NSString *> *> *rules = @[
        @[@"^dlopen\\(.*?, 0x[0-9A-Fa-f]+\\): ", @""], @[@"\\n[\\s\\S]*", @""],
        @[@"^tried: '[^']*' \\((.*?)\\)(, '.*)?$", @"$1"], @[@"[^\\s']*/", @""],
    ];
    for (NSArray<NSString *> *rule in rules) {
        reason = [reason stringByReplacingOccurrencesOfString:rule[0] withString:rule[1] options:NSRegularExpressionSearch
                                                        range:NSMakeRange(0, reason.length)];
    }
    return reason;
}

/// Loads the libraries in the order of the list. Returns what went wrong, in words.
static NSArray<NSString *> *Load(NSString *folder, NSArray<NSString *> *libraries) {
    MSHookMessageEx(NSBundle.class, @selector(initWithPath:), (IMP)BundleInit, (IMP *)&originalBundleInit);
    NSMutableArray<NSString *> *problems = [NSMutableArray array];
    for (NSString *library in libraries) {
        if (![library isKindOfClass:NSString.class]) continue;
        if (dlopen([folder stringByAppendingPathComponent:library].fileSystemRepresentation, RTLD_NOW)) continue;
        const char *reason = dlerror();
        os_log_error(Log(), "%{public}@ did not load: %{public}s", library, reason ? reason : "no reason given");
        [problems addObject:[NSString stringWithFormat:@"%@: %@", library.lastPathComponent, Reason(reason)]];
    }
    return problems;
}

#if TARGET_OS_IOS

/// Shows a message as soon as somebody can see it, in a window of its own so that the app does not matter. `shown` is
/// called when that happens.
static void Show(NSString *title, NSString *message, NSString *button, dispatch_block_t action, dispatch_block_t shown) {
    static UIWindow *window;
    __block id<NSObject> observer = nil;
    observer = [NSNotificationCenter.defaultCenter addObserverForName:UISceneDidActivateNotification object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            UIWindowScene *scene = note.object;
            if (![scene isKindOfClass:UIWindowScene.class] || window) return;
            [NSNotificationCenter.defaultCenter removeObserver:observer];
            window = [[UIWindow alloc] initWithWindowScene:scene];
            window.windowLevel = UIWindowLevelAlert;
            window.rootViewController = [UIViewController new];
            window.hidden = NO;
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            void (^close)(void) = ^{ window.hidden = YES; window = nil; };
            [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel
                                                    handler:^(UIAlertAction *tapped) { close(); }]];
            if (button) {
                [alert addAction:[UIAlertAction actionWithTitle:button style:UIAlertActionStyleDefault
                                                        handler:^(UIAlertAction *tapped) { action(); close(); }]];
            }
            [window.rootViewController presentViewController:alert animated:YES completion:nil];
            if (shown) shown();
        }];
}

static NSString *Marker(NSString *name) {
    NSString *folder = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return [folder stringByAppendingPathComponent:name];
}

static BOOL IsSet(NSString *name, NSString *build) {
    return [[NSString stringWithContentsOfFile:Marker(name) encoding:NSUTF8StringEncoding error:nil] isEqual:build];
}

static void Set(NSString *name, NSString *build) {
    if (build) {
        [build writeToFile:Marker(name) atomically:YES encoding:NSUTF8StringEncoding error:nil];
    } else {
        [NSFileManager.defaultManager removeItemAtPath:Marker(name) error:nil];
    }
}

static NSString *const isStarting = @"signer.starting";
static NSString *const areOff = @"signer.tweaks-off";

static void After(int seconds, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), dispatch_get_main_queue(), block);
}

/// Notes that the app is starting, and takes the note back once it runs. If the note is still there the next time, the
/// app did not get that far.
static void WatchStart(NSString *build) {
    // iOS starts apps ahead of time and ends them again without anybody having seen them. That is no crash.
    BOOL isAhead = getenv("ActivePrewarm") != NULL;
    if (!isAhead) Set(isStarting, build);
    void (^isFine)(NSNotification *) = ^(NSNotification *note) { Set(isStarting, nil); };
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[UIApplicationDidEnterBackgroundNotification, UIApplicationWillTerminateNotification]) {
        [center addObserverForName:name object:nil queue:nil usingBlock:isFine];
    }
    [center addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:nil
                    usingBlock:^(NSNotification *note) {
        if (isAhead) Set(isStarting, build);
        UIApplication *app = UIApplication.sharedApplication;
        BOOL (^isHidden)(void) = ^{ return (BOOL)(app.applicationState == UIApplicationStateBackground); };
        // iOS also starts apps to do something that nobody sees, and may end those at any time. That is no crash either.
        // But for a moment every app with scenes is hidden, so this has to wait, and stay awake for as long.
        UIBackgroundTaskIdentifier time = [app beginBackgroundTaskWithExpirationHandler:nil];
        After(2, ^{
            // An app that was busy until now may only be about to show something.
            After(isHidden() ? 1 : 0, ^{
                [app endBackgroundTask:time];
                if (isHidden()) return isFine(nil);
                After(8, ^{ isFine(nil); });
            });
        });
    }];
}

__attribute__((constructor)) static void Start(void) {
    @autoreleasepool {
        NSString *folder = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"SignerTweaks"];
        NSDictionary *list = [NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:@"Tweaks.plist"]];
        NSArray *libraries = list[@"Libraries"];
        // Different every time the app gets signed, so that an old note says nothing about a new version.
        NSString *build = list[@"Build"];
        if (![libraries isKindOfClass:NSArray.class] || ![build isKindOfClass:NSString.class]) return;
        if (IsSet(areOff, build)) return;
        if (IsSet(isStarting, build)) {
            // iOS may start the app for something that nobody sees. The note stays until somebody has been told, or the
            // same tweaks would be back without a warning.
            return Show(@"Started Without Tweaks",
                        @"The app closed right after it opened the last time. Its tweaks are off for now and come back the next time you open it.",
                        @"Keep Them Off", ^{ Set(areOff, build); }, ^{ Set(isStarting, nil); });
        }
        WatchStart(build);
        NSArray<NSString *> *problems = Load(folder, libraries);
        if (problems.count > 0) {
            Show(problems.count == 1 ? @"A Tweak Didn't Load" : @"Some Tweaks Didn't Load",
                 [problems componentsJoinedByString:@"\n\n"], nil, nil, nil);
        }
    }
}

#else

/// For the tests, which run on a Mac and say themselves what to load.
EXPORT NSArray<NSString *> *SignerRuntimeLoad(NSString *folder, NSArray<NSString *> *libraries) {
    return Load(folder, libraries);
}

#endif
