import Foundation
import SignerMachO
import SignerTestSupport
@testable import SignerTweaks
import Testing

final class Folder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func callAsFunction(_ path: String) -> URL { url.appending(path: path) }

    func write(_ path: String, _ contents: Data) throws {
        try FileManager.default.createDirectory(
            at: self(path).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try contents.write(to: self(path))
    }

    func names(_ path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: self(path).path).sorted()
    }
}

extension Programs {
    /// As the App Store sells them. Nothing in it really is encrypted, it only says so.
    static func encrypted(_ program: Data) throws -> Data {
        let plain = try #require(MachOFile(program).fileForApps())
        // One of the load commands that nobody needs becomes the one for encryption, which is as long as its minimum.
        let slice = try #require(MachOFile(plain).slices.first)
        let command = try #require(slice.commands.first { $0.range.count >= 24 && ![0x19, 0xC, 0xD, 0x2].contains($0.kind) })
        var changed = plain
        changed.replaceSubrange(command.range.prefix(4), with: Data([0x2C, 0, 0, 0]))
        changed.replaceSubrange(command.range.dropFirst(16).prefix(4), with: Data([1, 0, 0, 0]))
        #expect(try MachOFile(changed).slices.first?.isEncrypted == true)
        return changed
    }
}

/// Makes packages with the system's own tools. Those only write the files they are told to.
enum Package {
    /// With paths that no tool would write.
    static func make(raw files: [(path: String, contents: Data)], at output: URL) throws {
        let folder = try Folder()
        try folder.write("debian-binary", Data("2.0\n".utf8))
        try folder.write("control.tar", tar([("control", Data("Name: Test\n".utf8))]))
        try folder.write("data.tar", tar(files))
        try Programs.run(
            "/usr/bin/ar", ["-rcS", output.path, "debian-binary", "control.tar", "data.tar"], in: folder.url
        )
    }

    private static func tar(_ files: [(path: String, contents: Data)]) -> Data {
        var archive = Data()
        for (path, contents) in files {
            func field(_ text: String, _ length: Int) -> Data { Data(text.utf8) + Data(count: length - text.utf8.count) }
            let size = field(String(contents.count, radix: 8), 12)
            func header(_ sum: Int?) -> Data {
                field(path, 100) + Data(count: 24) + size + Data(count: 12)
                    + field(sum.map { String($0, radix: 8) } ?? "        ", 8) + Data(count: 356)
            }
            let sum = header(nil).reduce(0) { $0 + Int($1) }
            archive += header(sum) + contents + Data(count: (512 - contents.count % 512) % 512)
        }
        return archive + Data(count: 1024)
    }

    static func make(
        _ files: [String: Data], links: [String: String] = [:], control: String = "Name: Test\nVersion: 1.2-3\n",
        with kind: String = "gz", format: String = "gnutar", at output: URL
    ) throws {
        let folder = try Folder()
        for (path, contents) in files { try folder.write("data/\(path)", contents) }
        for (path, target) in links {
            try FileManager.default.createDirectory(
                at: folder("data/\(path)").deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try FileManager.default.createSymbolicLink(atPath: folder("data/\(path)").path, withDestinationPath: target)
        }
        try folder.write("control/control", Data(control.utf8))
        try folder.write("debian-binary", Data("2.0\n".utf8))
        let flag = ["gz": "--gzip", "bz2": "--bzip2", "xz": "--xz", "lzma": "--lzma", "tar": "--format=\(format)"][kind]!
        for name in ["control", "data"] {
            try Programs.run("/usr/bin/tar", [
                "--no-mac-metadata", "--no-xattrs", "--format=\(format)", flag, "-cf",
                folder("\(name).tar\(kind == "tar" ? "" : ".\(kind)")").path, "-C", folder(name).path, ".",
            ])
        }
        let ending = kind == "tar" ? "" : ".\(kind)"
        try Programs.run(
            "/usr/bin/ar", ["-rcS", output.path, "debian-binary", "control.tar\(ending)", "data.tar\(ending)"],
            in: folder.url
        )
    }
}

struct ArchiveTests {
    @Test(arguments: ["gz", "bz2", "xz", "lzma", "tar"])
    func readsEveryFormat(kind: String) throws {
        let folder = try Folder()
        let noise = Data((0 ..< 700_000).map { UInt8(truncatingIfNeeded: ($0 &* 2_654_435_761) >> 13) })
        let long = "usr/lib/" + String(repeating: "long/", count: 40) + "deep.dylib"
        try Package.make([
            "Library/MobileSubstrate/DynamicLibraries/A.dylib": noise, long: Data("deep".utf8),
        ], with: kind, at: folder("a.deb"))
        let tweak = try Tweak(folder("a.deb"), named: "a.deb", into: folder("out"))
        #expect(tweak.name == "Test" && tweak.version == "1.2-3")
        #expect(tweak.libraries == ["A.dylib"])
        #expect(try Data(contentsOf: folder("out/Libraries/A.dylib")) == noise)
        #expect(try Data(contentsOf: folder("out/Libraries/deep.dylib")) == Data("deep".utf8))
        #expect(try folder.names("out") == ["Bundles", "Libraries"])
    }

    @Test(arguments: ["ustar", "pax", "gnutar"])
    func readsEveryKindOfTar(format: String) throws {
        let folder = try Folder()
        let name = String(repeating: "n", count: 90)
        let path = "Library/Application Support/\(String(repeating: "x", count: 60)).bundle/\(name)"
        try Package.make([
            path: Data("text".utf8), "Library/MobileSubstrate/DynamicLibraries/ü 🎉.dylib": Data("x".utf8),
        ], with: "tar", format: format, at: folder("a.deb"))
        let tweak = try Tweak(folder("a.deb"), named: "a.deb", into: folder("out"))
        #expect(tweak.libraries.map { $0.precomposedStringWithCanonicalMapping } == ["ü 🎉.dylib"])
        let bundle = "out/Bundles/\(String(repeating: "x", count: 60)).bundle"
        #expect(try folder.names(bundle) == [name])
    }

    @Test func readsZstd() throws {
        let folder = try Folder()
        try Decompression.decompress(zstdSample, kind: "zst", to: folder("data.tar"), limit: 1 << 20)
        var entries: [TarArchive.Entry] = []
        try TarArchive.read(Data(contentsOf: folder("data.tar"))) { entries.append($0) }
        #expect(entries.contains(.init(
            path: "var/jb/usr/lib/TweakInject/Zed.dylib",
            kind: .file(Data("zstandard works".utf8))
        )))
    }

    @Test(arguments: ["gz", "bz2", "xz", "lzma", "zst"])
    func survivesDamage(kind: String) throws {
        let folder = try Folder()
        var file = zstdSample
        if kind != "zst" {
            try folder.write("in/text", Data((0 ..< 5000).map { UInt8(truncatingIfNeeded: $0 / 7) }))
            let flag = ["gz": "--gzip", "bz2": "--bzip2", "xz": "--xz", "lzma": "--lzma"][kind]!
            try Programs.run("/usr/bin/tar", [flag, "-cf", folder("a").path, "-C", folder("in").path, "text"])
            file = try Data(contentsOf: folder("a"))
        }
        let output = folder("out")
        try Decompression.decompress(file, kind: kind, to: output, limit: 1 << 20)
        #expect(throws: Decompression.Problem.tooLarge) {
            try Decompression.decompress(file, kind: kind, to: output, limit: 1000)
        }
        for data in [Data(), file.prefix(5), Data("hello, this is not compressed at all".utf8)] {
            #expect(throws: Decompression.Problem.damaged) {
                try Decompression.decompress(data, kind: kind, to: output, limit: 1 << 20)
            }
        }
        // Not every change can be noticed, but none may do any harm.
        for index in stride(from: 0, to: file.count, by: max(1, file.count / 60)) {
            var damaged = file
            damaged[damaged.startIndex + index] ^= 0x5A
            try? Decompression.decompress(damaged, kind: kind, to: output, limit: 1 << 20)
            try? Decompression.decompress(file.prefix(index), kind: kind, to: output, limit: 1 << 20)
        }
    }

    /// A few kilobytes that would fill up the whole device.
    @Test func stopsBombs() throws {
        let folder = try Folder()
        // Written out, because tar stores files with holes in them in a clever way.
        try folder.write("zeros", Data(count: 60 << 20))
        try Programs.run("/usr/bin/tar", ["--gzip", "-cf", folder("bomb").path, "-C", folder.url.path, "zeros"])
        let bomb = try Data(contentsOf: folder("bomb"))
        #expect(bomb.count < 200_000)
        #expect(throws: Decompression.Problem.tooLarge) {
            try Decompression.decompress(bomb, kind: "gz", to: folder("out"), limit: 10 << 20)
        }
        #expect(try folder("out").resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= 10 << 20)
    }

    @Test(arguments: [
        ("./a/b", "a/b"), ("/etc/passwd", "etc/passwd"), ("a//b/./c", "a/b/c"), ("../a", nil), ("a/../../b", nil),
        ("", nil), ("./", nil), ("..", nil), ("a/..b", "a/..b"), ("a/\u{301}b", "a/\u{301}b"),
        // The system finds a slash in here, and Swift none.
        ("a/../\u{301}\u{600}/../b", nil), ("/\u{301}a", "\u{301}a"), ("a/..\0/b", nil),
    ])
    func keepsPathsInside(path: String, result: String?) {
        #expect(TarArchive.clean(path) == result)
    }

    @Test func refusesNonsense() throws {
        let folder = try Folder()
        #expect(throws: Decompression.Problem.damaged) { try TarArchive.read(Data(repeating: 65, count: 2000)) { _ in } }
        for text in ["", "!<arch>\n", "hello", "!<arch>\ndata.tar        0           0     0     100644  99999999  `\n"] {
            try folder.write("x.deb", Data(text.utf8))
            #expect(throws: Tweak.Problem.self) { try Tweak(folder("x.deb"), named: "x.deb", into: folder("out")) }
        }
    }
}

struct TweakTests {
    @Test func takesAPackageApart() throws {
        let folder = try Folder()
        let filter = "{ Filter = { Bundles = ( \"com.example.app\", \"com.example.two\" ); }; }"
        for start in ["", "var/jb/"] {
            try Package.make([
                start + "Library/MobileSubstrate/DynamicLibraries/Main.dylib": Data("main".utf8),
                start + "Library/MobileSubstrate/DynamicLibraries/Main.plist": Data(filter.utf8),
                start + "Library/Frameworks/Help.framework/Help": Data("help".utf8),
                start + "Library/Frameworks/Help.framework/Info.plist": Data("info".utf8),
                start + "usr/lib/libmore.1.dylib": Data("more".utf8),
                start + "Library/Application Support/Main/Main.bundle/en.lproj/a.strings": Data("a".utf8),
                // Nothing for an app.
                start + "Library/PreferenceBundles/Main.bundle/Main": Data("settings".utf8),
                start + "Library/PreferenceLoader/Preferences/Main.plist": Data("settings".utf8),
                start + "usr/bin/tool": Data("tool".utf8),
            ], links: [start + "usr/lib/libmore.dylib": "libmore.1.dylib"], at: folder("a.deb"))
            try? FileManager.default.removeItem(at: folder("out"))
            let tweak = try Tweak(folder("a.deb"), named: "a.deb", into: folder("out"))
            #expect(tweak.libraries == ["Main.dylib"])
            #expect(tweak.targets == ["com.example.app", "com.example.two"])
            #expect(try folder.names("out/Libraries") == [
                "Help.framework",
                "Main.dylib",
                "libmore.1.dylib",
                "libmore.dylib"
            ])
            #expect(try folder.names("out/Bundles") == ["Main.bundle"])
            #expect(try folder.names("out/Bundles/Main.bundle/en.lproj") == ["a.strings"])
            try FileManager.default.removeItem(at: folder("a.deb"))
        }
        try Package.make(["usr/bin/tool": Data("tool".utf8)], at: folder("b.deb"))
        #expect(throws: Tweak.Problem.nothingToLoad) { try Tweak(folder("b.deb"), named: "b.deb", into: folder("other")) }
    }

    /// Tweaks often need a library that comes in a package of its own.
    @Test func takesLibrariesForOthers() throws {
        let folder = try Folder(), start = "Library/MobileSubstrate/DynamicLibraries/"
        func filter(_ contents: String) -> Data { Data("{ Filter = { \(contents) }; }".utf8) }
        func unpack(_ files: [String: Data]) throws -> (tweak: Tweak, libraries: [String]) {
            let name = UUID().uuidString
            try Package.make(files, at: folder("\(name).deb"))
            let tweak = try Tweak(folder("\(name).deb"), named: "a.deb", into: folder(name))
            return try (tweak, folder.names("\(name)/Libraries"))
        }
        let framework = ["Library/Frameworks/Orion.framework/Orion": Data("o".utf8)]
        let orion = try unpack(framework)
        #expect(orion.tweak.libraries == [] && orion.libraries == ["Orion.framework"])
        #expect(try unpack(["usr/lib/liba.dylib": Data("a".utf8)]).libraries == ["liba.dylib"])
        #expect(throws: Tweak.Problem.nothingToLoad) {
            try unpack(["Library/Frameworks/Pictures.framework/a.png": Data("a".utf8)])
        }

        // Parts that change iOS itself have no business in an app.
        let parts = [
            "Bundles = ( \"com.apple.springboard\", \"com.apple.Preferences\" );", "Executables = ( cfprefsd );",
            "Executables = ( SpringBoard ); Bundles = ( \"com.apple.backboardd\" );",
        ]
        for part in parts {
            let files = [start + "System.dylib": Data("s".utf8), start + "System.plist": filter(part)]
            let cephei = try unpack(framework.merging(files) { first, _ in first })
            #expect(cephei.tweak.libraries == [] && cephei.libraries == ["Orion.framework"])
            let main = try unpack(files.merging([
                start + "Main.dylib": Data("m".utf8), start + "Main.plist": filter("Bundles = ( \"com.example\" );"),
            ]) { first, _ in first })
            #expect(main.tweak.libraries == ["Main.dylib"] && main.libraries == ["Main.dylib"])
            #expect(main.tweak.targets == ["com.example"])
            #expect(throws: Tweak.Problem.nothingToLoad) { try unpack(files) }
        }
        // These are for apps, one way or another.
        for (part, targets) in [
            ("Bundles = ( \"com.apple.springboard\", \"com.example\" );", ["com.apple.springboard", "com.example"]),
            ("Bundles = ( \"com.apple.Security\" );", []), ("Bundles = ( \"com.apple.UIKit\" ); Executables = ( lsd );", []),
            ("Bundles = ( \"com.apple.Foundation\" );", []), ("Bundles = ( \"com.apple.CoreFoundation\" );", []),
            // Not every name with that ending is one of a part of iOS.
            ("Bundles = ( \"com.example.discord\" );", ["com.example.discord"]),
            ("Executables = ( Discord );", []), ("Executables = ( lsd ); Classes = ( GADView ); Mode = Any;", []), ("", []),
        ] {
            let result = try unpack([start + "A.dylib": Data("a".utf8), start + "A.plist": filter(part)])
            #expect(result.tweak.libraries == ["A.dylib"] && result.tweak.targets == targets, "\(part)")
        }
    }

    /// A package can name its files however it likes. For Swift there is no way out in this one, for the system there is.
    @Test func staysInItsFolder() throws {
        let folder = try Folder(), up = "../\u{301}\u{600}/.."
        try folder.write("victim", Data("original".utf8))
        try Package.make(raw: [
            ("Library/MobileSubstrate/DynamicLibraries/A.dylib", Data("a".utf8)),
            ("Library/Application Support/x.bundle/\(up)/\(up)/\(up)/victim", Data("evil".utf8)),
            ("usr/lib/x.framework/\(up)/\(up)/\(up)/victim", Data("evil".utf8)),
        ], at: folder("a.deb"))
        let tweak = try Tweak(folder("a.deb"), named: "a.deb", into: folder("out"))
        #expect(tweak.libraries == ["A.dylib"])
        #expect(try Data(contentsOf: folder("victim")) == Data("original".utf8))
        #expect(try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).sorted() == [
            "a.deb", "out", "out/Bundles", "out/Libraries", "out/Libraries/A.dylib", "victim",
        ])
    }

    /// Links count with what they stand for. Otherwise a few kilobytes of them fill up the device.
    @Test func looksWhereLinksLead() throws {
        let folder = try Folder(), start = "Library/MobileSubstrate/DynamicLibraries/"
        try Package.make([
            start + "A.dylib": Data("a".utf8), "usr/lib/libb.1.2.dylib": Data("b".utf8),
            "Library/Application Support/A.bundle/x": Data("x".utf8),
        ], links: [
            "usr/lib/libb.dylib": "libb.1.dylib", "usr/lib/libb.1.dylib": "libb.1.2.dylib",
            start + "up.dylib": "..", start + "here.dylib": ".", start + "gone.dylib": "nothing.dylib",
            start + "self.dylib": "self.dylib",
        ], at: folder("a.deb"))
        _ = try Tweak(folder("a.deb"), named: "a.deb", into: folder("out"))
        #expect(try folder.names("out/Libraries") == ["A.dylib", "libb.1.2.dylib", "libb.1.dylib", "libb.dylib"])

        let large = Data(count: 20 << 20)
        try Package.make(
            [start + "A.dylib": large],
            links: Dictionary(uniqueKeysWithValues: (0 ..< 60).map { ("usr/lib/l\($0).dylib", "\(start)A.dylib") }),
            at: folder("bomb.deb")
        )
        #expect(throws: Tweak.Problem.tooLarge) {
            try Tweak(folder("bomb.deb"), named: "bomb.deb", into: folder("bomb"))
        }
    }

    /// Whatever has a name of ours would be replaced by ours without a word.
    @Test func keepsOurNamesFree() throws {
        let folder = try Folder(), start = "Library/MobileSubstrate/DynamicLibraries/"
        try Programs.write(.library, to: folder("file"))
        let one = try Tweak(folder("file"), named: "Hooks.dylib", into: folder("one"))
        #expect(one.name == "Hooks" && one.libraries == ["Tweak-Hooks.dylib"])
        #expect(try folder.names("one/Libraries") == ["Tweak-Hooks.dylib"])

        try Package.make([
            start + "compat.dylib": Data("a".utf8),
            start + "compat.plist": Data("{ Filter = { Bundles = ( \"com.example\" ); }; }".utf8),
        ], at: folder("a.deb"))
        let two = try Tweak(folder("a.deb"), named: "a.deb", into: folder("two"))
        #expect(two.libraries == ["Tweak-compat.dylib"] && two.targets == ["com.example"])
    }

    /// The note about a package can be as long as somebody likes.
    @Test func readsOnlyTheStartOfTheNote() throws {
        let folder = try Folder(), library = "Library/MobileSubstrate/DynamicLibraries/A.dylib"
        let long = "Name: Real\n" + String(repeating: "a: b\n", count: 200_000) + "Name: Late\n"
        try Package.make([library: Data("a".utf8)], control: long, at: folder("long.deb"))
        #expect(try Tweak(folder("long.deb"), named: "long.deb", into: folder("long")).name == "Real")
        let endless = "Name: Real\n" + String(repeating: "a: b\n", count: 4_000_000)
        try Package.make([library: Data("a".utf8)], control: endless, at: folder("endless.deb"))
        #expect(try Tweak(folder("endless.deb"), named: "endless.deb", into: folder("endless")).name == "endless")
    }

    /// The list of apps that a tweak is for has a few lines. Reading a huge one would take all of the memory there is.
    @Test func ignoresHugeFilters() throws {
        let folder = try Folder(), start = "Library/MobileSubstrate/DynamicLibraries/"
        let bundles = "Filter = { Bundles = ( \"com.example\" ); };"
        for (count, targets) in [(1000, ["com.example"]), (1 << 20, [])] {
            try? FileManager.default.removeItem(at: folder("a.deb"))
            try Package.make([
                start + "A.dylib": Data("a".utf8),
                start + "A.plist": Data(("{ \(bundles) Rest = \"" + String(repeating: "a", count: count) + "\"; }").utf8),
            ], at: folder("a.deb"))
            let tweak = try Tweak(folder("a.deb"), named: "a.deb", into: folder("out-\(count)"))
            #expect(tweak.targets == targets && tweak.libraries == ["A.dylib"])
        }
    }

    /// Every library can have a list of its own, and all of them together count.
    @Test func keepsTargetsShort() throws {
        func targets(_ filters: [[String]], padding: Int = 0) throws -> [String] {
            let folder = try Folder(), start = "Library/MobileSubstrate/DynamicLibraries/"
            var files: [String: Data] = [:]
            for (index, names) in filters.enumerated() {
                let list = names.map { "\"\($0)\"" }.joined(separator: ", "), rest = String(repeating: "a", count: padding)
                files[start + "L\(index).dylib"] = Data("a".utf8)
                files[start + "L\(index).plist"] = Data("{ Filter = { Bundles = ( \(list) ); }; Rest = \"\(rest)\"; }".utf8)
            }
            try Package.make(files, at: folder("a.deb"))
            return try Tweak(folder("a.deb"), named: "a.deb", into: folder("out")).targets
        }
        #expect(try targets([["a.a"], ["b.b"], ["c.c"]], padding: 500_000).count == 2)
        #expect(try targets([["a." + String(repeating: "x", count: 1000)]]).map(\.count) == [300])
        #expect(try targets([(0 ..< 1500).map { "a.b\($0)" }]).count == 1000)

        // One letter with a thousand accents.
        let folder = try Folder(), start = "Library/MobileSubstrate/DynamicLibraries/"
        let long = "x" + String(repeating: "\u{301}", count: 1000)
        try Package.make([
            start + "A.dylib": Data("a".utf8), start + "A.plist": PropertyListSerialization.data(
                fromPropertyList: ["Filter": ["Bundles": [long]]], format: .binary, options: 0
            ),
        ], control: "Name: \(long)\nVersion: \(long)\n", at: folder("a.deb"))
        let tweak = try Tweak(folder("a.deb"), named: "a.deb", into: folder("out"))
        #expect(tweak.name.unicodeScalars.count == 100 && tweak.version?.unicodeScalars.count == 50)
        #expect(tweak.targets.map(\.unicodeScalars.count) == [300])
    }

    @Test func takesALibraryOrAFramework() throws {
        let folder = try Folder()
        try Programs.write(.fatLibrary, to: folder("file"))
        let library = try Tweak(folder("file"), named: "My Tweak.dylib", into: folder("one"))
        #expect(library.name == "My Tweak" && library.libraries == ["My Tweak.dylib"])
        try folder.write("Kit.framework/Kit", Programs.contents(of: .library))
        let framework = try Tweak(folder("Kit.framework"), named: "Kit.framework", into: folder("two"))
        #expect(framework.libraries == ["Kit.framework/Kit"])
        #expect(throws: Tweak.Problem.notATweak) { try Tweak(folder("one"), named: "one", into: folder("three")) }
        // One that would write somewhere else later.
        try FileManager.default.createSymbolicLink(
            atPath: folder("Kit.framework/_CodeSignature").path, withDestinationPath: folder("elsewhere").path
        )
        #expect(throws: Tweak.Problem.notATweak) {
            try Tweak(folder("Kit.framework"), named: "Kit.framework", into: folder("four"))
        }
    }

    @Test func keepsTheRightSlice() throws {
        let both = try MachOFile(Programs.contents(of: .fatLibrary))
        #expect(both.slices.count == 2)
        let kept = try MachOFile(#require(both.fileForApps()))
        #expect(kept.slices.map(\.architecture.description) == ["arm64"])

        // The kind for the A20 and later. This Xcode cannot build it, but it differs in nothing but a number.
        let old64e = try #require(both.slices.first { $0.architecture.isARM64e }).bytes.data
        var newest = Data(old64e)
        newest[8] = 12
        let new64e = try MachOFile(newest)
        #expect(new64e.slices.map(\.architecture.description) == ["arm64e.x1"])
        #expect(new64e.slices[0].architecture.isARM64e && new64e.sliceForApps() == nil)

        // Only arm64e, and from before its format was final.
        var old = try #require(both.slices.first { $0.architecture.isARM64e }).bytes.data
        old = Data(old)
        old[11] &= 0x7F
        #expect(try !MachOFile(old).slices[0].architecture.hasCurrentPointerSigning)
        let marked = try MachOFile(#require(MachOFile(old).fileForApps()))
        #expect(marked.slices[0].architecture.isARM64e && marked.slices[0].architecture.hasCurrentPointerSigning)
    }

    @Test func saysWhatItThinks() throws {
        let folder = try Folder()
        let stub = "void MSHookFunction(void) {} void MSHookMemory(void) {} void other(void) {}"
        func library(_ name: String, _ source: String, _ arguments: [String] = [], in tweak: String) throws {
            let output = folder("\(tweak)/Libraries/\(name)")
            try FileManager.default.createDirectory(
                at: output.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Programs.compileForPhone(source, to: output, ["-arch", "arm64", "-dynamiclib"] + arguments)
        }
        func stubLibrary(_ path: String) throws -> String {
            let output = folder("stubs/\(UUID()).dylib")
            try FileManager.default.createDirectory(at: folder("stubs"), withIntermediateDirectories: true)
            try Programs.compileForPhone(stub, to: output, ["-arch", "arm64", "-dynamiclib", "-install_name", path])
            return output.path
        }
        func report(_ name: String, loads: [String] = ["a.dylib"], targets: [String] = [], after: [String] = [],
                    others: [String] = [], files: [String] = []) throws -> TweakReport {
            try folder.write("x", Programs.contents(of: .library))
            let all = try (after + [name] + others).map { name in
                var tweak = try Tweak(folder("x"), named: "\(name).dylib", into: folder("ignored-\(UUID())"))
                tweak.targets = targets
                tweak.libraries = loads
                return (tweak: tweak, folder: folder(name))
            }
            return TweakReport(
                all[after.count].tweak, among: all, bundleID: "com.example.app", files: files,
                isSystem: { $0 == "/usr/lib/libSystem.B.dylib" }
            )
        }
        let substrate = try stubLibrary("/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate")
        let missing = try stubLibrary("/usr/lib/libjailbreak.dylib"), kit = try stubLibrary("@rpath/Kit.framework/Kit")

        try library("a.dylib", "int a;", in: "good")
        #expect(try report("good").findings == [])
        #expect(try report("good").verdict == .shouldWork)
        #expect(try report("good", targets: ["com.other"]).findings == [.madeFor(["com.other"])])
        #expect(try report("good", targets: ["com.other", "com.example.app"]).findings == [])

        try library("a.dylib", "void MSHookFunction(void); void a(void) { MSHookFunction(); }", [substrate], in: "hooks")
        #expect(try report("hooks").findings == [.hooksFunctions])
        #expect(try report("hooks").verdict == .mayNotWork)
        try library("a.dylib", "void MSHookMemory(void); void a(void) { MSHookMemory(); }", [substrate], in: "patches")
        #expect(try report("patches").findings == [.changesCode])

        try library("a.dylib", "void other(void); void a(void) { other(); }", [missing], in: "lonely")
        #expect(try report("lonely").findings == [.missing(["libjailbreak.dylib"])])
        #expect(try report("lonely").verdict == .wontLoad)
        // Another tweak has it.
        try library("libjailbreak.dylib", "int b;", in: "helper")
        #expect(try report("lonely", others: ["helper"]).findings == [])

        try library("a.dylib", "void other(void); void a(void) { other(); }", [kit], in: "needs kit")
        #expect(try report("needs kit").findings == [.missing(["Kit.framework/Kit"])])
        #expect(try report("needs kit", files: ["App", "Frameworks/Kit.framework/Kit"]).findings == [])
        #expect(try report("needs kit", files: ["Elsewhere/Kit.framework/Kit"]).verdict == .wontLoad)
        try library(
            "a.dylib",
            "void other(void) __attribute__((weak_import)); void a(void) { if (other) other(); }",
            ["-weak_library", missing],
            in: "optional"
        )
        #expect(try report("optional").findings == [])

        // Only pictures, which is nothing to complain about.
        try folder.write("good/Libraries/Pictures.framework/picture.png", Data("png".utf8))
        #expect(try report("good").findings == [])

        try Programs.compileForMac("int a;", to: folder("mac.dylib"), ["-dynamiclib"])
        try folder.write("mac/Libraries/a.dylib", Data(contentsOf: folder("mac.dylib")))
        try folder.write("program/Libraries/a.dylib", Programs.contents(of: .program))
        try folder.write("junk/Libraries/a.dylib", Data("junk".utf8))
        #expect(try report("mac").findings == [.wrongKind("a.dylib")])
        #expect(try report("program").findings == [.wrongKind("a.dylib")])
        #expect(try report("junk").findings == [.damaged("a.dylib")])

        // Whatever else comes with a tweak only matters when the tweak needs it.
        let helper = try stubLibrary("/usr/lib/libhelper.dylib"), more = try stubLibrary("/usr/lib/libmore.dylib")
        let call = "void other(void); void a(void) { other(); }"
        try library("a.dylib", "int a;", in: "careless")
        try folder.write("careless/Libraries/libhelper.dylib", Data("junk".utf8))
        #expect(try report("careless").findings == [])
        try library("a.dylib", call, [helper], in: "careless")
        #expect(try report("careless").findings == [.damaged("libhelper.dylib")])
        try library("a.dylib", call, [helper], in: "chain")
        try library("libhelper.dylib", call, [more], in: "chain")
        #expect(try report("chain").findings == [.missing(["libmore.dylib"])])
        try folder.write("broken/Libraries/libmore.dylib", Data("junk".utf8))
        #expect(try report("chain", others: ["broken"]).findings == [.missing(["libmore.dylib"])])
        try library("libmore.dylib", "int c;", in: "chain")
        #expect(try report("chain").findings == [])
        // Two that need each other.
        let main = try stubLibrary("@rpath/a.dylib")
        try library("libmore.dylib", call, [main], in: "chain")
        #expect(try report("chain").findings == [])
        try FileManager.default.removeItem(at: folder("good/Libraries/a.dylib"))
        #expect(try report("good").verdict == .wontLoad)

        // What another tweak has can need something in turn, or do what this one does not.
        try library("a.dylib", call, [helper], in: "needs help")
        try library("libhelper.dylib", call, [more], in: "half")
        #expect(try report("needs help", others: ["half"]).findings == [.missing(["libmore.dylib"])])
        try library(
            "libmore.dylib",
            "void MSHookFunction(void); void a(void) { MSHookFunction(); }",
            [substrate],
            in: "rest"
        )
        #expect(try report("needs help", others: ["half", "rest"]).findings == [.hooksFunctions])

        // Of those with the same name, the app gets the first one that would load.
        try library("a.dylib", call, [helper], in: "new")
        try library("libhelper.dylib", "int new;", in: "new")
        #expect(try report("new", others: ["half"]).findings == [])
        #expect(try report("new", after: ["half"]).findings == [
            .missing(["libmore.dylib"]), .replaced("libhelper.dylib", by: "half", isAll: false),
        ])
        #expect(try report("new", after: ["careless"]).findings == [.replaced("a.dylib", by: "careless", isAll: true)])
        #expect(try report("new", after: ["careless"]).verdict == .wontLoad)
        // Part of it still gets loaded.
        try library("b.dylib", "int b;", in: "new")
        #expect(try report("new", loads: ["a.dylib", "b.dylib"], after: ["careless"]).verdict == .mayNotWork)
        try FileManager.default.removeItem(at: folder("new/Libraries/b.dylib"))
        // One that comes too late helps nobody when the tweak itself is broken, and is fine for what it needs.
        #expect(try report("junk", others: ["new"]).findings == [.damaged("a.dylib")])
        #expect(try report("careless", others: ["new"]).findings == [])
        try folder.write("locked/Libraries/libhelper.dylib", Programs.encrypted(Programs.contents(of: .library)))
        #expect(try report("new", after: ["locked"]).findings == [])
        try folder.write("same/Libraries/libhelper.dylib", Data(contentsOf: folder("new/Libraries/libhelper.dylib")))
        #expect(try report("new", after: ["same"]).findings == [])

        // Ours takes the place of this one, so it does not have to be there.
        #expect(try report("good", loads: ["libsubstrate.dylib"]).findings == [])

        // Some only have libraries for others. All of those count then.
        #expect(try report("same", loads: []).findings == [.onlyLibraries])
        #expect(try report("same", loads: []).verdict == .shouldWork)
        #expect(try report("half", loads: []).findings == [.missing(["libmore.dylib"]), .onlyLibraries])
    }

    /// A library that has one of our names gets another one, and whoever asks for it has to find it.
    @Test func findsWhatWasRenamed() {
        func resolve(_ path: String, _ tweaks: Set<String>) -> Dependency {
            Dependency.resolve(path, tweaks: tweaks, app: ["Hooks.dylib"], isSystem: { _ in false })
        }
        #expect(resolve("/usr/lib/Compat.dylib", ["A.dylib", "Tweak-Compat.dylib"]) == .tweak("Tweak-Compat.dylib"))
        #expect(resolve("@rpath/compat.dylib", ["Tweak-compat.dylib"]) == .tweak("Tweak-compat.dylib"))
        #expect(resolve("/usr/lib/Compat.dylib", ["A.dylib"]) == .missing)
        #expect(resolve("@rpath/Hooks.dylib", ["A.dylib"]) == .app("Hooks.dylib"))
    }

    @Test func knowsWhatIsPartOfTheSystem() {
        #expect(TweakReport.isSystem("/usr/lib/libobjc.A.dylib"))
        #expect(!TweakReport.isSystem("/usr/lib/libsubstrate.dylib"))
        #expect(!TweakReport.isSystem("/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"))
    }
}
