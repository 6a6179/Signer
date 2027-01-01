import Foundation
@testable import SignerCore
import SignerMachO
import SignerTestSupport
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1)))
struct BundleSignerTests {
    /// A folder that is gone when the test is over, also when it waits for something in between.
    final class Folder {
        let url: URL

        init() throws {
            url = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        func callAsFunction(_ path: String) -> URL { url.appending(path: path) }
    }

    private func plans(for app: AppBundle, _ profile: ProvisioningProfile) -> [String: [String: PropertyList]] {
        Dictionary(uniqueKeysWithValues: app.parts.filter(\.isProgram).map { part in
            (part.path, EntitlementPlan(
                requested: part.entitlements, profile: profile, bundleID: part.bundleID, mainBundleID: app.main.bundleID
            ).granted)
        })
    }

    @Test func findsAllCode() throws {
        let folder = try Folder()
        try TestApp.make(in: folder("App.app"))
        let app = try AppBundle(folder: folder("App.app"))
        #expect(app.parts.map(\.path) == [
            "PlugIns/Widget.appex/Frameworks/Inner.framework", "Extensions/Reporter.appex",
            "Frameworks/Kit.framework", "PlugIns/Widget.appex", "",
        ])
        #expect(app.main.looseCode == ["Frameworks/Bare.framework/Bare", "Frameworks/loose.dylib"])
        #expect(app.main.bundleID == TestApp.bundleID)
        #expect(app.main.entitlements == nil)
    }

    /// The program of a bundle gets written to, so its name must not lead anywhere else.
    @Test(arguments: ["../victim", "../\u{301}victim", "x\u{600}/victim", "..", ".", ""])
    func refusesProgramsElsewhere(name: String) throws {
        let folder = try Folder()
        try TestApp.make(in: folder("App.app"))
        for path in ["victim", "\u{301}victim", "App.app/x\u{600}/victim"] {
            try FileManager.default.createDirectory(
                at: folder(path).deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Programs.contents(of: .program).write(to: folder(path))
        }
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "a.b", "CFBundleExecutable": name], format: .xml, options: 0
        ).write(to: folder("App.app/Info.plist"))
        #expect(throws: AppBundle.Problem.noExecutable(path: "")) { try AppBundle(folder: folder("App.app")) }
    }

    /// Which bundle a file belongs to must not depend on how strange its name is.
    @Test func sortsStrangeNamesIn() throws {
        let folder = try Folder(), kit = "Frameworks/Kit.framework/"
        try TestApp.make(in: folder("App.app"))
        for path in [kit + "\u{301}a", kit + "b\u{600}/c", "\u{301}d"] {
            let file = folder("App.app/" + path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Programs.contents(of: .library).write(to: file)
        }
        let app = try AppBundle(folder: folder("App.app"))
        #expect(app.parts.first { $0.path + "/" == kit }?.looseCode.sorted() == ["b\u{600}/c", "\u{301}a"])
        #expect(app.main.looseCode.contains("\u{301}d") && app.main.looseCode.count == 3)
    }

    /// Signs the same app with Apple's tool, one bundle after the other, and with ours. Everything has to be the same,
    /// except for how much space each leaves for the signature, which is written at the start of a program.
    @Test func signsLikeApple() async throws {
        let folder = try Folder(), theirs = folder("theirs/App.app"), ours = folder("ours/App.app")
        try TestApp.make(in: theirs)
        let profile = try TestApp.profile()
        for path in ["", "PlugIns/Widget.appex", "Extensions/Reporter.appex"] {
            try profile.file.write(to: theirs.appending(path: path + "/embedded.mobileprovision"))
        }
        try FileManager.default.createDirectory(at: folder("ours"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: theirs, to: ours)

        let app = try AppBundle(folder: ours)
        let entitlements = plans(for: app, profile)
        for part in app.parts {
            for name in part.looseCode {
                let label = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
                try Programs.run("/usr/bin/codesign", [
                    "-f", "-s", "-", "-i", label, theirs.appending(path: part.inApp(name)).path,
                ])
            }
            var arguments = ["-f", "-s", "-", "-i", part.bundleID, "--generate-entitlement-der"]
            if part.isProgram {
                let file = folder("entitlements.plist")
                try EntitlementBlobs.propertyList(#require(entitlements[part.path])).dropFirst(8).write(to: file)
                arguments += ["--entitlements", file.path]
            }
            try Programs.run("/usr/bin/codesign", arguments + [theirs.appending(path: part.path).path])
        }

        try await BundleSigner(signer: CodeSigner(), profile: profile).sign(app, entitlements: entitlements)

        let theirItems = try FileTree.items(in: theirs), ourItems = try FileTree.items(in: ours)
        #expect(ourItems.map(\.path) == theirItems.map(\.path))
        let code = Set(app.parts.flatMap { part in ([part.executable] + part.looseCode).map(part.inApp) })
        for item in theirItems where item.kind == .file {
            let theirFile = theirs.appending(path: item.path), ourFile = ours.appending(path: item.path)
            guard code.contains(item.path) else {
                // The list of files is among these. It holds hashes of the code inside, which differ in that one page.
                if item.path.hasSuffix(ResourceSeal.path) {
                    try compareLists(Data(contentsOf: ourFile), Data(contentsOf: theirFile), code, at: item.path)
                } else {
                    #expect(try Data(contentsOf: ourFile) == Data(contentsOf: theirFile), "\(item.path)")
                }
                continue
            }
            let pairs = try zip(MachOFile(contentsOf: ourFile).slices, MachOFile(contentsOf: theirFile).slices)
            for (our, their) in pairs {
                let ourSignature = try #require(try CodeSignature(of: our))
                let theirSignature = try #require(try CodeSignature(of: their))
                #expect(ourSignature.blobs[Slot.entitlements] == theirSignature.blobs[Slot.entitlements])
                #expect(ourSignature.blobs[Slot.entitlementsInDER] == theirSignature.blobs[Slot.entitlementsInDER])
                let mine = try #require(ourSignature.directories.first)
                let apple = try #require(theirSignature.directories.first)
                #expect(mine.identifier == apple.identifier)
                #expect(mine.executableFlags == apple.executableFlags)
                #expect(mine.specialHash(Slot.infoPlist) == apple.specialHash(Slot.infoPlist), "\(item.path)")
                #expect(mine.specialHashes.count == apple.specialHashes.count, "\(item.path)")
                #expect(mine.pageHashes.dropFirst(32) == apple.pageHashes.dropFirst(32), "\(item.path)")
            }
        }
    }

    private func compareLists(_ ours: Data, _ theirs: Data, _ code: Set<String>, at path: String) throws {
        func parts(_ data: Data) throws -> [String: PropertyList] {
            var list = try #require(PropertyList(contents: data)?.dictionaryValue)
            let folder = String(path.dropLast(ResourceSeal.path.count))
            for key in ["files", "files2"] {
                var files = try #require(list[key]?.dictionaryValue)
                // Only that they are listed can be compared for code, and for the lists of bundles inside.
                for name in files.keys where code.contains(folder + name) || name.hasSuffix(ResourceSeal.path) {
                    files[name] = .boolean(true)
                }
                list[key] = .dictionary(files)
            }
            return list
        }
        #expect(try parts(ours) == parts(theirs), "\(path)")
        // Both are written by the same system code, so even the order and the spaces have to agree.
        #expect(ours.count == theirs.count, "\(path)")
    }

    @Test func signsAndChecksAnApp() async throws {
        let folder = try Folder(), url = folder("App.app")
        try TestApp.make(in: url)
        let profile = try TestApp.profile()
        let app = try AppBundle(folder: url)
        let steps = Mutex<[Double]>([])
        try await BundleSigner(signer: CodeSigner(identity: TestIdentity.identity()), profile: profile)
            .sign(app, entitlements: plans(for: app, profile)) { step in steps.withLock { $0.append(step) } }
        let first = try await BundleCheck.problems(in: url, profile: profile)
        #expect(first == [])
        let progress = steps.withLock { $0 }
        #expect(progress.last == 1 && progress.count > 20 && progress.allSatisfy { (0 ... 1).contains($0) })

        // Signing the result again works just as well. Later, since the time is in every signature, and with it every
        // list of files that has code in it changes too.
        let again = try AppBundle(folder: url)
        #expect(again.main.entitlements?["get-task-allow"] == .boolean(true))
        let later = try CodeSigner(identity: TestIdentity.identity(), date: .now + 3600)
        try await BundleSigner(signer: later, profile: profile).sign(again, entitlements: plans(for: again, profile))
        let second = try await BundleCheck.problems(in: url, profile: profile)
        #expect(second == [])

        // And every kind of change afterwards is noticed.
        let changes: [(String, (URL) throws -> Void)] = [
            ("changed file", { try Data("other".utf8).write(to: $0.appending(path: "folder/deep/er/file")) }),
            ("new file", { try Data().write(to: $0.appending(path: "new")) }),
            ("missing file", { try FileManager.default.removeItem(at: $0.appending(path: "Assets.car")) }),
            ("changed Info.plist", { url in
                let file = url.appending(path: "PlugIns/Widget.appex/Info.plist")
                try (Data(contentsOf: file) + Data(" ".utf8)).write(to: file)
            }),
            ("other profile", { try Data("x".utf8).write(to: $0.appending(path: "embedded.mobileprovision")) }),
            ("changed code", { url in
                let file = url.appending(path: "Frameworks/loose.dylib")
                var bytes = try Data(contentsOf: file)
                bytes[20000] ^= 1
                try bytes.write(to: file)
            }),
            ("changed link", { url in
                let link = url.appending(path: "folder/link")
                try FileManager.default.removeItem(at: link)
                try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "elsewhere")
            }),
        ]
        for (name, change) in changes {
            let copy = folder("copy.app")
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: url, to: copy)
            try change(copy)
            let problems = try await BundleCheck.problems(in: copy, profile: profile)
            #expect(problems != [], "\(name) went unnoticed")
        }
    }

    /// iOS does not install these, and only says that it could not.
    @Test func noticesWrongNames() async throws {
        let inside = "PlugIns/Widget.appex/PlugIns/In.appex", end = "its bundle ID does not start with the one of the app it is in"
        for (path, id, problem) in [
            ("Extensions/Reporter.appex", "com.old.app.widget", "two programs have the same bundle ID"),
            ("Extensions/Reporter.appex", "com.other.app", "Extensions/Reporter.appex: \(end)"),
            // What counts is the one right around it.
            (inside, "com.old.app.in", "\(inside): \(end)"),
        ] {
            let folder = try Folder(), url = folder("App.app"), profile = try TestApp.profile()
            try TestApp.make(in: url)
            let bundle = url.appending(path: path), info = ["CFBundleIdentifier": id, "CFBundleExecutable": "Reporter"]
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Programs.contents(of: .program).write(to: bundle.appending(path: "Reporter"))
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: bundle.appending(path: "Info.plist"))
            let app = try AppBundle(folder: url)
            try await BundleSigner(signer: CodeSigner(identity: TestIdentity.identity()), profile: profile)
                .sign(app, entitlements: plans(for: app, profile))
            #expect(try await BundleCheck.problems(in: url, profile: profile) == [problem])
        }
    }

    @Test func stopsWhenAsked() async throws {
        let folder = try Folder(), url = folder("App.app")
        try TestApp.make(in: url)
        let profile = try TestApp.profile(), app = try AppBundle(folder: url)
        let signer = try BundleSigner(signer: CodeSigner(identity: TestIdentity.identity()), profile: profile)
        let entitlements = plans(for: app, profile)
        let task = Task { try await signer.sign(app, entitlements: entitlements) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
