// A tweak as people write them for jailbroken devices, for trying out what Signer does with those. It uses the hooks of
// Substrate, a library that comes in the same package, and a folder of resources that only exists on such devices.

#import <Foundation/Foundation.h>
#import <unistd.h>

void MSHookMessageEx(Class target, SEL selector, IMP replacement, IMP *original);
void MSHookFunction(void *function, void *replacement, void **original);
NSString *ProbeHelp(void);

static NSString *(*originalAnswer)(id, SEL);
static NSString *Answer(id self, SEL _cmd) {
    // Calling the original has to work as well.
    return [originalAnswer(self, _cmd) isEqual:@"not changed"] ? ProbeHelp() : @"lost the original";
}

static NSString *Resource(id self, SEL _cmd) {
    NSBundle *bundle = [NSBundle bundleWithPath:@"/Library/Application Support/ProbeTweak.bundle"];
    NSString *file = [bundle pathForResource:@"found" ofType:@"txt"];
    return [NSString stringWithContentsOfFile:file ?: @"" encoding:NSUTF8StringEncoding error:nil] ?: @"not found";
}

static pid_t (*originalParent)(void);
static pid_t Parent(void) { return originalParent() > 0 ? 4242 : -1; }

__attribute__((constructor)) static void Start(void) {
    Class target = NSClassFromString(@"ProbeTarget");
    MSHookMessageEx(target, NSSelectorFromString(@"answer"), (IMP)Answer, (IMP *)&originalAnswer);
    MSHookMessageEx(target, NSSelectorFromString(@"resource"), (IMP)Resource, NULL);
    // There is no such method. That must not do any harm.
    MSHookMessageEx(target, NSSelectorFromString(@"gone"), (IMP)Resource, NULL);
    MSHookFunction((void *)getppid, (void *)Parent, (void **)&originalParent);
    MSHookFunction(NULL, (void *)Parent, NULL);
}
