import Foundation
import SignerArchive
@testable import SignerCore
import SignerMachO
import SignerPipeline
import SignerTestSupport
@testable import SignerTweaks
import Testing

/// The whole way: an app and tweaks go in, and a signed app with everything in its place comes out.
@Suite(.timeLimit(.minutes(1)))
struct InjectionTests {
    /// Both libraries as they go into apps, compiled once.
    private static let runtime: Result<[String: Data], any Error> = Result {
        try Programs.withFolder { folder in
            func compile(_ source: String, _ name: String, _ more: [String]) throws -> Data {
                let output = folder.appending(path: name)
                try Programs.compileForPhone(
                    String(contentsOf: RuntimeTests.sources.appending(path: source), encoding: .utf8), to: output, [
                        "-x", "objective-c", "-fobjc-arc", "-fvisibility=hidden", "-arch", "arm64", "-dynamiclib",
                        "-install_name", "@loader_path/\(name)", "-framework", "Foundation",
                    ] + more
                )
                return try Data(contentsOf: output)
            }
            let fixes = try compile("SignerCompat.m", "Compat.dylib", ["-framework", "Security"])
            return try ["Compat.dylib": fixes, "Hooks.dylib": compile("SignerRuntime.m", "Hooks.dylib", [
                "-framework", "UIKit", "-Wl,-weak_library,\(folder.appending(path: "Compat.dylib").path)",
            ])]
        }
    }

    private static let entitlements: [String: PropertyList] = [
        "application-identifier": .string("OLDTEAM123.com.old.app"),
        "com.apple.developer.icloud-services": .array([.string("CloudKit")]),
        "com.apple.security.application-groups": .array([.string("group.old")]),
        "keychain-access-groups": .array([.string("OLDTEAM123.com.old.app"), .string("OLDTEAM123.shared")]),
    ]

    private struct Setup {
        let folder: Folder
        let ipa: URL
        var additions: SigningJob.Additions
    }

    private func prepare(_ entitlements: [String: PropertyList]? = Self.entitlements) async throws -> Setup {
        let folder = try Folder()
        for (name, data) in try Self.runtime.get() { try folder.write("runtime/\(name)", data) }
        try TestApp.make(in: folder("App.app"), entitlements: entitlements)
        try await IPAArchive.pack(folder("App.app"), into: folder("in.ipa"))
        try FileManager.default.createDirectory(at: folder("work"), withIntermediateDirectories: true)

        // One tweak that uses the library of another package, and the hooks under two of their names.
        func compile(_ name: String, _ source: String, _ more: [String]) throws -> Data {
            let output = folder("build/\(name)")
            try FileManager.default.createDirectory(at: folder("build"), withIntermediateDirectories: true)
            try Programs.compileForPhone(source, to: output, ["-arch", "arm64", "-arch", "arm64e", "-dynamiclib"] + more)
            return try Data(contentsOf: output)
        }
        _ = try compile("substrate", "void MSHookMessageEx(void) {}", [
            "-install_name", "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
        ])
        _ = try compile("hooker", "void LBHookMessage(void) {}", ["-install_name", "/usr/lib/libhooker.dylib"])
        let help = try compile("libhelp.dylib", "void help(void) {}", ["-install_name", "/usr/lib/libhelp.dylib"])
        let kit = try compile("Kit2", "void help(void); void kit(void) { help(); }", [
            "-install_name", "/Library/Frameworks/Kit2.framework/Kit2", folder("build/libhelp.dylib").path,
        ])
        let main = try compile("Main.dylib", """
        void MSHookMessageEx(void); void LBHookMessage(void); void help(void); void kit(void);
        __attribute__((constructor)) static void start(void) { MSHookMessageEx(); LBHookMessage(); help(); kit(); }
        """, ["build/substrate", "build/hooker", "build/libhelp.dylib", "build/Kit2"].map { folder($0).path })
        try Package.make([
            "Library/MobileSubstrate/DynamicLibraries/Main.dylib": main, "Library/Frameworks/Kit2.framework/Kit2": kit,
            "Library/Frameworks/Kit2.framework/Info.plist": PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": "org.kit2", "CFBundleExecutable": "Kit2"], format: .xml, options: 0
            ),
            "Library/Application Support/Main.bundle/text": Data("text".utf8),
        ], at: folder("main.deb"))
        try Package.make(["usr/lib/libhelp.dylib": help, "usr/lib/TweakInject/Second.dylib": help], at: folder("help.deb"))
        let tweaks = try ["main", "help"].map { name in
            try (
                tweak: Tweak(folder("\(name).deb"), named: name, into: folder("tweaks/\(name)")),
                folder: folder("tweaks/\(name)")
            )
        }
        return Setup(
            folder: folder, ipa: folder("in.ipa"),
            additions: SigningJob.Additions(runtime: folder("runtime"), tweaks: tweaks)
        )
    }

    private func sign(_ setup: Setup, _ ipa: URL? = nil,
                      changes: AppChanges = AppChanges(bundleID: "me.new")) async throws -> URL {
        let result = try await SigningJob(
            ipa: ipa ?? setup.ipa, changes: changes, identity: TestIdentity.identity(), profile: TestApp.profile(),
            additions: setup.additions
        ).run(in: setup.folder("work"))
        return result.ipa
    }

    private func unpack(_ ipa: URL, _ folder: Folder) async throws -> URL {
        let target = folder("result-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return try await IPAArchive.unpack(ipa, into: target)
    }

    private func libraries(_ file: URL) throws -> [String: MachOSlice.Library.Link] {
        let slices = try MachOFile(contentsOf: file).slices
        #expect(slices.count == 1)
        return try Dictionary(uniqueKeysWithValues: #require(slices.first).libraries.map { ($0.path, $0.link) })
    }

    private func plist(_ file: URL) throws -> [String: PropertyList] {
        try #require(PropertyList(contents: Data(contentsOf: file))?.dictionaryValue)
    }

    @Test func putsEverythingInItsPlace() async throws {
        let setup = try await prepare()
        let app = try await unpack(sign(setup), setup.folder)
        let tweaks = app.appending(path: "SignerTweaks")
        #expect(try FileManager.default.contentsOfDirectory(atPath: tweaks.path).sorted() == [
            "Compat.dylib", "Hooks.dylib", "Kit2.framework", "Main.dylib", "Second.dylib", "Tweaks.plist", "libhelp.dylib",
        ])
        #expect(try plist(tweaks.appending(path: "Tweaks.plist"))["Libraries"]?.stringsValue == [
            "Main.dylib",
            "Second.dylib"
        ])
        #expect(FileManager.default.fileExists(atPath: app.appending(path: "Main.bundle/text").path))

        // The app starts without all of this, should there be something wrong with it. One command does for both.
        let program = try libraries(app.appending(path: "App")).filter { $0.key.contains("SignerTweaks") }
        #expect(program == ["@executable_path/SignerTweaks/Hooks.dylib": .weak])
        #expect(try libraries(tweaks.appending(path: "Hooks.dylib"))["@loader_path/Compat.dylib"] == .weak)

        let main = try libraries(tweaks.appending(path: "Main.dylib"))
        #expect(Set(main.keys) == [
            "@loader_path/Hooks.dylib", "@loader_path/./Hooks.dylib", "@loader_path/libhelp.dylib",
            "@loader_path/Kit2.framework/Kit2", "/usr/lib/libSystem.B.dylib",
        ])
        let kit = try libraries(tweaks.appending(path: "Kit2.framework/Kit2"))
        #expect(Set(kit.keys) == ["@loader_path/../libhelp.dylib", "/usr/lib/libSystem.B.dylib"])
    }

    /// A package can also have nothing but libraries that other tweaks need.
    @Test func bringsLibrariesForOthers() async throws {
        var setup = try await prepare()
        let help = try Data(contentsOf: setup.folder("build/libhelp.dylib"))
        try Package.make(["usr/lib/libhelp.dylib": help], at: setup.folder("only.deb"))
        setup.additions.tweaks[1] = try (
            tweak: Tweak(setup.folder("only.deb"), named: "only", into: setup.folder("tweaks/only")),
            folder: setup.folder("tweaks/only")
        )
        let tweaks = try await unpack(sign(setup), setup.folder).appending(path: "SignerTweaks")
        #expect(try plist(tweaks.appending(path: "Tweaks.plist"))["Libraries"]?.stringsValue == ["Main.dylib"])
        #expect(FileManager.default.fileExists(atPath: tweaks.appending(path: "libhelp.dylib").path))
        #expect(try libraries(tweaks.appending(path: "Main.dylib")).keys.contains("@loader_path/libhelp.dylib"))
    }

    /// One tweak that cannot work must not end in an app without it that claims to have it. What only helps out may be
    /// missing, though.
    @Test func saysWhichTweakCannotLoad() async throws {
        let setup = try await prepare(), broken = setup.folder("tweaks/help/Libraries/Second.dylib")
        let good = try Data(contentsOf: broken)
        try Programs.compileForMac("int a;", to: setup.folder("build/mac"), ["-dynamiclib"])
        let kinds = try [
            Data(contentsOf: setup.folder("build/mac")), Programs.contents(of: .program), Data("junk".utf8),
            Programs.encrypted(good),
        ]
        for contents in kinds {
            try contents.write(to: broken)
            await #expect(throws: TweakInjector.Problem.cannotLoad("Test")) { _ = try await sign(setup) }
        }
        try FileManager.default.removeItem(at: broken)
        await #expect(throws: TweakInjector.Problem.cannotLoad("Test")) { _ = try await sign(setup) }

        try good.write(to: broken)
        try Data("junk".utf8).write(to: setup.folder("tweaks/main/Libraries/Kit2.framework/Kit2"))
        let app = try await unpack(sign(setup), setup.folder)
        let names = try FileManager.default.contentsOfDirectory(atPath: app.appending(path: "SignerTweaks").path)
        #expect(names.contains("Second.dylib") && !names.contains("Kit2.framework"))
    }

    /// The same program with the mark of the App Store's encryption.
    /// Tweaks can use what the app has itself, wherever they expect it to be.
    @Test func findsWhatTheAppHas() async throws {
        let setup = try await prepare(), main = setup.folder("tweaks/main/Libraries/Main.dylib")
        var stubs: [String] = []
        for (name, path) in [
            ("kit", "/Library/Frameworks/Kit.framework/Kit"), ("loose", "@loader_path/loose.dylib"),
            ("bare", "@rpath/Bare.framework/Bare"),
        ] {
            stubs.append(setup.folder("build/\(name)").path)
            try Programs.compileForPhone("void \(name)(void) {}", to: setup.folder("build/\(name)"), [
                "-arch", "arm64", "-dynamiclib", "-install_name", path,
            ])
        }
        try Programs.compileForPhone(
            "void kit(void); void loose(void); void bare(void); void all(void) { kit(); loose(); bare(); }",
            to: main, ["-arch", "arm64", "-dynamiclib"] + stubs
        )
        let app = try await unpack(sign(setup), setup.folder)
        #expect(try Set(libraries(app.appending(path: "SignerTweaks/Main.dylib")).keys) == [
            "@executable_path/Frameworks/Kit.framework/Kit", "@executable_path/Frameworks/loose.dylib",
            "@rpath/Bare.framework/Bare", "/usr/lib/libSystem.B.dylib",
        ])
    }

    /// Somebody removes a tweak while the app is being signed with it.
    @Test func worksWithCopies() async throws {
        let setup = try await prepare(), tweaks = setup.folder("tweaks")
        let result = try await SigningJob(
            ipa: setup.ipa, identity: TestIdentity.identity(), profile: TestApp.profile(), additions: setup.additions
        ).run(in: setup.folder("work")) { _ in try? FileManager.default.removeItem(at: tweaks) }
        #expect(!FileManager.default.fileExists(atPath: tweaks.path))
        let app = try await unpack(result.ipa, setup.folder)
        #expect(FileManager.default.fileExists(atPath: app.appending(path: "SignerTweaks/Main.dylib").path))
        #expect(try setup.folder.names("work").count == 1)
    }

    /// The same changes to a tweak for the Mac, which can be tried out: dyld has to find the hooks under both names, and
    /// must not load them twice.
    @Test func changedTweaksWork() throws {
        let output = try Programs.withFolder { folder in
            func path(_ name: String) -> String { folder.appending(path: name).path }
            func library(_ name: String, _ source: String, installName: String, _ more: [String] = []) throws {
                try Programs.compileForMac(source, to: folder.appending(path: name), [
                    "-x", "objective-c", "-fobjc-arc", "-dynamiclib", "-install_name", installName, "-x", "none",
                    "-framework", "Foundation",
                ] + more)
            }
            try library(
                "Hooks.dylib",
                String(contentsOf: RuntimeTests.sources.appending(path: "SignerRuntime.m"), encoding: .utf8),
                installName: "@rpath/Hooks.dylib"
            )
            try library(
                "substrate",
                "void MSHookMessageEx(void) {}",
                installName: "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
            )
            try library("hooker", "void LBHookMessage(void) {}", installName: "/usr/lib/libhooker.dylib")
            try library("tweak.dylib", """
            #import <Foundation/Foundation.h>
            void MSHookMessageEx(Class, SEL, IMP, IMP *); int LBHookMessage(Class, SEL, IMP, IMP *);
            static id one(id self, SEL _cmd) { return @"one"; }
            static id two(id self, SEL _cmd) { return @"two"; }
            __attribute__((constructor)) static void start(void) {
                MSHookMessageEx(NSClassFromString(@"Thing"), NSSelectorFromString(@"first"), (IMP)one, NULL);
                LBHookMessage(NSClassFromString(@"Thing"), NSSelectorFromString(@"second"), (IMP)two, NULL);
            }
            """, installName: "/Library/MobileSubstrate/DynamicLibraries/tweak.dylib", [path("substrate"), path("hooker")])
            try CodeSigner().sign(
                folder.appending(path: "tweak.dylib"), as: SignatureContents(identifier: "tweak"),
                edit: TweakInjector.edit(for: "tweak.dylib", among: ["tweak.dylib"])
            )
            try Programs.compileForMac("""
            #import <Foundation/Foundation.h>
            #import <dlfcn.h>
            #import <mach-o/dyld.h>
            @interface Thing : NSObject @end
            @implementation Thing
            - (id)first { return nil; }
            - (id)second { return nil; }
            @end
            int main(int count, char **arguments) {
                if (!dlopen(arguments[1], RTLD_NOW)) { puts(dlerror()); return 0; }
                int copies = 0;
                for (uint32_t i = 0; i < _dyld_image_count(); i++) copies += strstr(_dyld_get_image_name(i), "Hooks.dylib") != NULL;
                printf("%s %s %d", [[Thing new] first] ? "one" : "-", [[Thing new] second] ? "two" : "-", copies);
            }
            """, to: folder.appending(path: "program"), ["-x", "objective-c", "-fobjc-arc", "-framework", "Foundation"])
            return try Programs.run(path("program"), [path("tweak.dylib")])
        }
        #expect(output == "one two 1")
    }

    @Test func helpsWithWhatGetsLost() async throws {
        var setup = try await prepare()
        // Only an app that has the name of the old developer in it asks for his groups.
        try Programs.compileForPhone(
            "const char *volatile group = \"OLDTEAM123.shared\"; int main(void) { return group[0]; }",
            to: setup.folder("App.app/App"), ["-arch", "arm64"]
        )
        try CodeSigner().sign(
            setup.folder("App.app/App"), as: SignatureContents(identifier: "old", entitlements: Self.entitlements)
        )
        try await IPAArchive.pack(setup.folder("App.app"), into: setup.folder("asks.ipa"))
        setup.additions.tweaks = []
        let app = try await unpack(sign(setup, setup.folder("asks.ipa")), setup.folder)

        #expect(try libraries(app.appending(path: "App"))["@executable_path/SignerTweaks/Compat.dylib"] == .weak)
        let fixes = try plist(app.appending(path: "SignerCompat.plist"))
        #expect(fixes["AppGroups"]?.stringsValue == ["group.old"])
        #expect(fixes["NoCloud"] == .boolean(true))
        let stated = try #require(fixes["Entitlements"]?.dataValue.flatMap { PropertyList(contents: $0) }?.dictionaryValue)
        #expect(stated["com.apple.security.application-groups"]?.stringsValue == ["group.old"])
        #expect(stated["application-identifier"] == .string("TEAM123456.me.new"))
        #expect(fixes["OldTeams"]?.stringsValue == ["OLDTEAM123."])

        // The widget is a program of its own, and lost the same. It does not ask for anything by name.
        let widget = app.appending(path: "PlugIns/Widget.appex")
        #expect(try libraries(widget.appending(path: "Widget"))["@executable_path/../../SignerTweaks/Compat.dylib"] == .weak)
        #expect(try plist(widget.appending(path: "SignerCompat.plist"))["OldTeams"] == nil)
        #expect(!FileManager.default.fileExists(atPath: app.appending(path: "SignerTweaks/Hooks.dylib").path))
    }

    /// Apps can bring a second program with signed pointers. iOS prefers it, and loads nothing into it that is not built
    /// the same way. So it has to go, or no tweak would ever be loaded.
    @Test func makesUniversalAppsLoadTweaks() async throws {
        let setup = try await prepare()
        func pack(_ architectures: [String], _ name: String) async throws -> URL {
            try Programs.compileForPhone(
                "int main(void) { return 0; }", to: setup.folder("App.app/App"), architectures.flatMap { ["-arch", $0] }
            )
            try CodeSigner().sign(
                setup.folder("App.app/App"), as: SignatureContents(identifier: "old", entitlements: Self.entitlements)
            )
            try await IPAArchive.pack(setup.folder("App.app"), into: setup.folder(name))
            return setup.folder(name)
        }
        let universal = try await pack(["arm64", "arm64e"], "universal.ipa")
        let app = try await unpack(sign(setup, universal), setup.folder)
        let slices = try MachOFile(contentsOf: app.appending(path: "App")).slices
        #expect(slices.map(\.architecture.description) == ["arm64"])
        #expect(slices.first?.libraries.contains { $0.path == "@executable_path/SignerTweaks/Hooks.dylib" } == true)

        // Without anything to put into it, it stays as it is.
        var plain = setup
        plain.additions.tweaks = []
        plain.additions.hasFixes = false
        let untouched = try await unpack(sign(plain, universal), setup.folder)
        #expect(try MachOFile(contentsOf: untouched.appending(path: "App")).slices.count == 2)

        // With nothing but signed pointers there is no way in. The fixes are a bonus, but tweaks were asked for.
        let closed = try await pack(["arm64e"], "closed.ipa")
        await #expect(throws: TweakInjector.Problem.onlyTakesItsOwnCode) { _ = try await sign(setup, closed) }
        plain.additions.hasFixes = true
        let unfixed = try await unpack(sign(plain, closed), setup.folder)
        #expect(!FileManager.default.fileExists(atPath: unfixed.appending(path: "SignerCompat.plist").path))
        #expect(FileManager.default
            .fileExists(atPath: unfixed.appending(path: "PlugIns/Widget.appex/SignerCompat.plist").path))
    }

    @Test func leavesAppsAloneThatNeedNothing() async throws {
        var setup = try await prepare(["application-identifier": .string("OLDTEAM123.com.old.app")])
        setup.additions.tweaks = []
        let app = try await unpack(sign(setup), setup.folder)
        #expect(!FileManager.default.fileExists(atPath: app.appending(path: "SignerTweaks").path))
        #expect(try libraries(app.appending(path: "App")).keys.allSatisfy { !$0.contains("Signer") })
    }

    /// Somebody signs an app that went through here before. It must not end up with everything twice, and without new
    /// tweaks it keeps the ones it has.
    @Test(arguments: [true, false])
    func startsOverWithItsOwnApps(hasTweaks: Bool) async throws {
        var setup = try await prepare()
        let first = try await sign(setup)
        if !hasTweaks { setup.additions.tweaks = [] }
        // The new version has other pictures.
        let bundle = setup.folder("tweaks/main/Bundles/Main.bundle")
        try FileManager.default.removeItem(at: bundle.appending(path: "text"))
        try Data("new".utf8).write(to: bundle.appending(path: "new"))
        let app = try await unpack(sign(setup, first, changes: AppChanges(bundleID: "me.again")), setup.folder)
        let program = try libraries(app.appending(path: "App")).keys.filter { $0.contains("SignerTweaks") }
        #expect(program == ["@executable_path/SignerTweaks/Hooks.dylib"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: app.appending(path: "SignerTweaks").path).count == 7)
        #expect(try FileManager.default.contentsOfDirectory(atPath: app.appending(path: "Main.bundle").path)
            == (hasTweaks ? ["new"] : ["text"]))
        // What it lost the first time is still lost.
        let fixes = try plist(app.appending(path: "SignerCompat.plist"))
        #expect(fixes["AppGroups"]?.stringsValue == ["group.old"] && fixes["NoCloud"] == .boolean(true))
    }

    /// An app can come with links in the places of our own files. What they lead to must stay as it is.
    @Test func writesThroughNoLinks() async throws {
        var setup = try await prepare()
        let app = setup.folder("App.app"), files = FileManager.default
        func link(_ path: String, to target: String) throws {
            try files.createDirectory(
                at: app.appending(path: path).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try files.createSymbolicLink(atPath: app.appending(path: path).path, withDestinationPath: target)
        }
        try link("SignerCompat.plist", to: "PkgInfo")
        try link("embedded.mobileprovision", to: "PkgInfo")
        try link("SignerTweaks/Compat.dylib", to: "../PkgInfo")
        try link("SignerTweaks/Hooks.dylib", to: "../PkgInfo")
        try link("SignerTweaks/Tweaks.plist", to: "../PkgInfo")
        try await IPAArchive.pack(app, into: setup.folder("links.ipa"))
        for tweaks in [setup.additions.tweaks, []] {
            setup.additions.tweaks = tweaks
            let result = try await unpack(sign(setup, setup.folder("links.ipa")), setup.folder)
            #expect(try Data(contentsOf: result.appending(path: "PkgInfo")) == Data("APPL????".utf8))
            #expect(try plist(result.appending(path: "SignerCompat.plist"))["NoCloud"] == .boolean(true))
        }
    }

    /// The list of what an app got before is in the app, so anybody can have written it.
    @Test func removesOnlyWhatIsInTheApp() async throws {
        let setup = try await prepare(), app = setup.folder("App.app")
        try setup.folder.write("\u{301}.bundle/file", Data("mine".utf8))
        try setup.folder.write("App.app/Old.bundle/file", Data("old".utf8))
        let names = ["../\u{301}.bundle", "Old.bundle"].map(PropertyList.string)
        try setup.folder.write("App.app/SignerTweaks/Tweaks.plist", PropertyListSerialization.data(
            fromPropertyList: PropertyList.dictionary(["Bundles": .array(names)]).foundationValue, format: .xml, options: 0
        ))
        _ = try TweakInjector(runtime: setup.folder("runtime")).add(setup.additions.tweaks, to: AppBundle(folder: app))
        #expect(try setup.folder.names("\u{301}.bundle") == ["file"])
        #expect(!FileManager.default.fileExists(atPath: app.appending(path: "Old.bundle").path))
    }
}
