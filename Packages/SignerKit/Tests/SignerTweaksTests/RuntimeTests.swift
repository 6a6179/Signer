import Foundation
import SignerTestSupport
import Testing

/// The libraries that go into apps, in real processes on this Mac. The Objective-C runtime and dyld work the same there.
struct RuntimeTests {
    static let sources = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../Runtime").standardizedFileURL

    private struct Library {
        var name: String
        var source = ""
        /// Another one that it cannot do without.
        var needs: String?
    }

    /// Compiles a program that uses the hooks, runs it, and gives back what it printed.
    private func run(_ program: String, with libraries: [Library] = []) throws -> String {
        try Programs.withFolder { folder in
            try Programs.compileForMac(
                String(contentsOf: Self.sources.appending(path: "SignerRuntime.m"), encoding: .utf8),
                to: folder.appending(path: "Hooks.dylib"), Self.library("Hooks.dylib")
            )
            for library in libraries {
                try Programs.compileForMac(
                    library.source, to: folder.appending(path: library.name),
                    Self.library(library.name) + ["-undefined", "dynamic_lookup"]
                        + ["Hooks.dylib", library.needs].compactMap(\.self).map { folder.appending(path: $0).path }
                )
            }
            let output = folder.appending(path: "program")
            try Programs.compileForMac(Self.header + program, to: output, [
                "-x", "objective-c", "-fobjc-arc", "-framework", "Foundation", "-O0", "-x", "none",
                folder.appending(path: "Hooks.dylib").path,
            ])
            return try Programs.run(output.path, [folder.path])
        }
    }

    private static func library(_ name: String) -> [String] {
        [
            "-x", "objective-c", "-fobjc-arc", "-fvisibility=hidden", "-dynamiclib", "-install_name", "@loader_path/\(name)",
            "-framework", "Foundation", "-x", "none",
        ]
    }

    private static let header = """
    #import <Foundation/Foundation.h>
    #import <objc/runtime.h>
    #import <dlfcn.h>
    #import <unistd.h>
    void MSHookMessageEx(Class, SEL, IMP, IMP *);
    void MSHookFunction(void *, void *, void **);
    void MSHookClassPair(Class, Class, Class);
    void *MSFindSymbol(const void *, const char *);
    const void *MSGetImageByName(const char *);
    int LBHookMessage(Class, SEL, IMP, IMP *);
    NSArray *SignerRuntimeLoad(NSString *, NSArray *);
    #define CHECK(...) printf("%s %s\\n", (__VA_ARGS__) ? "ok" : "WRONG", #__VA_ARGS__)

    """

    private func expectAllFine(_ output: String, _ count: Int) {
        let lines = output.split(separator: "\n")
        #expect(lines.filter { !$0.hasPrefix("ok") } == [])
        #expect(lines.count == count)
    }

    @Test func hooksMethods() throws {
        try expectAllFine(run("""
        @interface A : NSObject @end
        @implementation A
        - (int)own { return 1; }
        - (int)inherited { return 2; }
        + (int)ofClass { return 3; }
        @end
        @interface B : A @end
        @implementation B @end

        static int (*own)(id, SEL), (*own2)(id, SEL), (*inherited)(id, SEL), (*ofClass)(id, SEL);
        static int newOwn(id self, SEL _cmd) { return own(self, _cmd) + 10; }
        static int newOwn2(id self, SEL _cmd) { return own2(self, _cmd) + 100; }
        static int newInherited(id self, SEL _cmd) { return inherited(self, _cmd) + 10; }
        static int newOfClass(id self, SEL _cmd) { return ofClass(self, _cmd) + 10; }

        int main(void) {
            MSHookMessageEx(A.class, @selector(own), (IMP)newOwn, (IMP *)&own);
            CHECK([A new].own == 11);
            MSHookMessageEx(A.class, @selector(own), (IMP)newOwn2, (IMP *)&own2);
            CHECK([A new].own == 111);
            MSHookMessageEx(B.class, @selector(inherited), (IMP)newInherited, (IMP *)&inherited);
            CHECK([B new].inherited == 12);
            CHECK([A new].inherited == 2);
            MSHookMessageEx(object_getClass(A.class), @selector(ofClass), (IMP)newOfClass, (IMP *)&ofClass);
            CHECK(A.ofClass == 13);

            IMP untouched = (IMP)main;
            MSHookMessageEx(A.class, NSSelectorFromString(@"gone"), (IMP)newOwn, &untouched);
            CHECK(untouched == (IMP)main);
            MSHookMessageEx(NSClassFromString(@"Gone"), @selector(own), (IMP)newOwn, &untouched);
            CHECK(untouched == (IMP)main);
            CHECK(LBHookMessage(A.class, NSSelectorFromString(@"gone"), (IMP)newOwn, NULL) == 1);
            CHECK(LBHookMessage(A.class, @selector(inherited), (IMP)newOfClass, NULL) == 0);
        }
        """), 9)
    }

    @Test func hooksPairsOfClasses() throws {
        try expectAllFine(run("""
        @interface Target : NSObject @end
        @implementation Target
        - (int)value { return 1; }
        @end
        @interface Base : Target @end
        @implementation Base @end
        @interface Hook : Base @end
        @implementation Hook
        - (int)value { return 5; }
        - (int)added { return 6; }
        @end
        int main(void) {
            Target *target = [Target new];
            MSHookClassPair(Target.class, Hook.class, Base.class);
            CHECK(target.value == 5);
            CHECK([(id)target added] == 6);
            CHECK([Base new].value == 1);
        }
        """), 3)
    }

    @Test func hooksFunctions() throws {
        try expectAllFine(run("""
        static int (*first)(void), (*second)(void);
        static int newFirst(void) { return first() > 0 ? 42 : -1; }
        static int newSecond(void) { return second() + 1; }
        __attribute__((noinline)) static int inside(void) { return 7; }
        static int newInside(void) { return 8; }

        int main(int count, char **arguments) {
            int real = getpid();
            MSHookFunction((void *)getpid, (void *)newFirst, (void **)&first);
            CHECK(getpid() == 42);
            CHECK(first() == real);
            // By now `getpid` means the replacement in here, and the real one to those who look it up.
            MSHookFunction(dlsym(RTLD_DEFAULT, "getpid"), (void *)newSecond, (void **)&second);
            CHECK(getpid() == 43);

            // A library that comes later is no exception.
            void *later = dlopen([@(arguments[1]) stringByAppendingPathComponent:@"later.dylib"].UTF8String, RTLD_NOW);
            CHECK(later != NULL);
            CHECK(((int (*)(void))dlsym(later, "ask"))() == 43);

            // Functions inside of the program itself cannot be changed, and nothing breaks over it.
            int (*original)(void) = NULL;
            MSHookFunction((void *)inside, (void *)newInside, (void **)&original);
            CHECK(inside() == 7);
            CHECK(original && original() == 7);
            MSHookFunction(NULL, (void *)newInside, NULL);
            MSHookFunction((void *)getppid, NULL, NULL);
            CHECK(getppid() > 0);
        }
        """, with: [
            Library(
                name: "later.dylib",
                source: "#include <unistd.h>\n__attribute__((visibility(\"default\"))) int ask(void) { return getpid(); }"
            ),
        ]), 8)
    }

    @Test func findsSymbols() throws {
        try expectAllFine(run("""
        __attribute__((noinline, used)) static int hidden(void) { return 9; }
        int main(int count, char **arguments) {
            int (*found)(void) = (int (*)(void))MSFindSymbol(NULL, "_hidden");
            CHECK(found && found() == 9);
            CHECK(MSFindSymbol(NULL, "_getpid") != NULL);
            CHECK(MSFindSymbol(NULL, "_there_is_no_such_thing") == NULL);
            CHECK(MSFindSymbol(NULL, "") == NULL);
            const void *image = MSGetImageByName("/usr/lib/libobjc.A.dylib");
            CHECK(image != NULL);
            CHECK(MSFindSymbol(image, "_objc_msgSend") != NULL);
            CHECK(MSFindSymbol(image, "_hidden") == NULL);
            CHECK(MSGetImageByName("/usr/lib/nothing.dylib") == NULL);
        }
        """), 8)
    }

    /// The tweak hooks a class of the program as soon as it gets loaded, like all of them do.
    @Test func loadsTweaks() throws {
        try expectAllFine(run("""
        @interface Greeter : NSObject @end
        @implementation Greeter
        - (NSString *)greeting { return @"Hello"; }
        @end
        int main(int count, char **arguments) {
            NSString *folder = @(arguments[1]);
            [NSFileManager.defaultManager removeItemAtPath:[folder stringByAppendingPathComponent:@"other.dylib"] error:nil];
            [@"no library at all, but text" writeToFile:[folder stringByAppendingPathComponent:@"text.dylib"]
                                             atomically:YES encoding:NSUTF8StringEncoding error:nil];
            NSArray *problems = SignerRuntimeLoad(folder, @[@"tweak.dylib", @"gone.dylib", @7, @"needy.dylib", @"text.dylib"]);
            CHECK([[Greeter new].greeting isEqual:@"Hello from a tweak"]);
            CHECK(problems.count == 3);
            CHECK([problems[0] isEqual:@"gone.dylib: no such file"]);
            CHECK([problems[1] isEqual:@"needy.dylib: Library not loaded: other.dylib"]);
            CHECK([problems[2] hasPrefix:@"text.dylib: "] && ![problems[2] containsString:@"/"]);
            if (![problems[0] hasSuffix:@": no such file"] || [problems[2] containsString:@"/"]) puts(problems.description.UTF8String);

            // The folders of a jailbroken device are in the app now.
            NSString *moved = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Moved.bundle"];
            [NSFileManager.defaultManager createDirectoryAtPath:moved withIntermediateDirectories:YES attributes:nil error:nil];
            CHECK([NSBundle bundleWithPath:@"/Library/Application Support/Moved.bundle"] != nil);
            CHECK([NSBundle bundleWithPath:@"/var/jb/Library/Application Support/Moved.bundle"] != nil);
            // An app that looks for something of its own gets an honest answer.
            CHECK([NSBundle bundleWithPath:@"/nowhere/Documents/Moved.bundle"] == nil);
            CHECK([NSBundle bundleWithPath:@""] == nil);
            CHECK([NSBundle bundleWithPath:@"/Library/Application Support/Gone.bundle"] == nil);
            CHECK([NSBundle bundleWithPath:@"/System/Library/Frameworks/Foundation.framework"] != nil);
        }
        """, with: [
            Library(name: "other.dylib"), Library(name: "needy.dylib", needs: "other.dylib"),
            Library(name: "tweak.dylib", source: Self.tweak),
        ]), 11)
    }

    private static let tweak = """
    #import <Foundation/Foundation.h>
    void MSHookMessageEx(Class, SEL, IMP, IMP *);
    static NSString *(*original)(id, SEL);
    static NSString *greeting(id self, SEL _cmd) { return [original(self, _cmd) stringByAppendingString:@" from a tweak"]; }
    __attribute__((constructor)) static void start(void) {
        MSHookMessageEx(NSClassFromString(@"Greeter"), NSSelectorFromString(@"greeting"), (IMP)greeting, (IMP *)&original);
    }
    """

    /// An app that asks for things its signature does not have. The library has to be there from the start for this one,
    /// whether the app names it or the hooks bring it along. Its keychain part is left out, because a test must not go
    /// near one.
    @Test(arguments: [false, true])
    func standsInForLostGroups(throughHooks: Bool) throws {
        let output = try Programs.withFolder { folder in
            let fixes = folder.appending(path: "Compat.dylib"), hooks = folder.appending(path: "Hooks.dylib")
            let program = folder.appending(path: "program"), library = throughHooks ? hooks : fixes
            try Programs.compileForMac(
                String(contentsOf: Self.sources.appending(path: "SignerCompat.m"), encoding: .utf8), to: fixes,
                Self.library("Compat.dylib") + ["-framework", "Security"]
            )
            try Programs.compileForMac(
                String(contentsOf: Self.sources.appending(path: "SignerRuntime.m"), encoding: .utf8), to: hooks,
                Self.library("Hooks.dylib") + ["-Wl,-weak_library,\(fixes.path)"]
            )
            let setup: [String: Any] = ["AppGroups": ["group.lost"], "Entitlements": Data("<plist/>".utf8)]
            try PropertyListSerialization.data(fromPropertyList: setup, format: .xml, options: 0)
                .write(to: folder.appending(path: "SignerCompat.plist"))
            try Programs.compileForMac("""
            #import <Foundation/Foundation.h>
            #import <mach-o/getsect.h>
            #import <mach-o/dyld.h>
            #define CHECK(...) printf("%s %s\\n", (__VA_ARGS__) ? "ok" : "WRONG", #__VA_ARGS__)
            typedef struct __SecTask *SecTaskRef;
            SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef);
            CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef, CFStringRef, CFErrorRef *);
            int main(void) {
                unsigned long size = 0;
                const void *header = _dyld_get_image_header(0);
                CHECK(getsectiondata(header, "__TEXT", "__entitlements", &size) != NULL && size == 8);
                CHECK(getsectiondata(header, "__TEXT", "__nothing", &size) == NULL);
                CHECK(getsectiondata(header, "__TEXT", "__text", &size) != NULL);
                SecTaskRef task = SecTaskCreateFromSelf(NULL);
                NSArray *groups = CFBridgingRelease(SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.security.application-groups"), NULL));
                CHECK([groups isEqual:@[@"group.lost"]]);
                CHECK(SecTaskCopyValueForEntitlement(task, CFSTR("another"), NULL) == NULL);
            }
            """, to: program, [
                "-x", "objective-c", "-fobjc-arc", "-framework", "Foundation", "-framework", "Security", "-x", "none",
                library.path,
            ])
            return try Programs.run(program.path, [])
        }
        expectAllFine(output, 5)
    }
}
