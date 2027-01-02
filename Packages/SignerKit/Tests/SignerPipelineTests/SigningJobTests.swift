import Foundation
import SignerArchive
import SignerCore
@testable import SignerPipeline
import SignerTestSupport
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1)))
struct SigningJobTests {
    final class Folder {
        let url: URL

        init() throws {
            url = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        func callAsFunction(_ path: String) -> URL { url.appending(path: path) }
    }

    static let entitlements: [String: PropertyList] = [
        "application-identifier": .string("OLDTEAM123.com.old.app"), "aps-environment": .string("production"),
        "com.apple.security.application-groups": .array([.string("group.old")]),
        "keychain-access-groups": .array([.string("OLDTEAM123.shared")]),
    ]

    private func makeIPA(_ folder: Folder) async throws -> URL {
        try TestApp.make(in: folder("App.app"), entitlements: Self.entitlements)
        // An icon, as the compiler for pictures leaves it next to its own file.
        try Data("small".utf8).write(to: folder("App.app/AppIcon60x60@2x.png"))
        try Data("larger one".utf8).write(to: folder("App.app/AppIcon60x60@3x.png"))
        let file = folder("App.app/Info.plist")
        var info = try #require(PropertyList(contents: Data(contentsOf: file))?.dictionaryValue)
        info["CFBundleIcons"] = .dictionary(["CFBundlePrimaryIcon": .dictionary([
            "CFBundleIconFiles": .array([.string("AppIcon60x60")]),
        ])])
        info["MinimumOSVersion"] = .string("16.0")
        try PropertyListSerialization.data(
            fromPropertyList: PropertyList.dictionary(info).foundationValue, format: .binary, options: 0
        ).write(to: file)
        try await IPAArchive.pack(folder("App.app"), into: folder("in.ipa"))
        try FileManager.default.createDirectory(at: folder("work"), withIntermediateDirectories: true)
        return folder("in.ipa")
    }

    @Test func looksIntoAnApp() async throws {
        let folder = try Folder(), ipa = try await makeIPA(folder)
        let summary = try await AppSummary(ipa: ipa, workspace: folder("work"))
        #expect(summary.bundleID == "com.old.app")
        #expect(summary.name == "App")
        #expect(summary.version == "1.0")
        #expect(summary.minimumOS == "16.0")
        #expect(summary.icon == Data("larger one".utf8))
        #expect(!summary.isEncrypted)
        #expect(summary.obstacle == nil)
        #expect(summary.parts.map(\.path) == ["", "PlugIns/Widget.appex", "Extensions/Reporter.appex"])
        #expect(summary.parts[0].entitlements == Self.entitlements)
        #expect(summary.parts[2].entitlements == nil)
        #expect(summary.extensions.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder("work").path).isEmpty)

        let stored = try JSONDecoder().decode(AppSummary.self, from: JSONEncoder().encode(summary))
        #expect(stored == summary)
    }

    /// An app can name as many pictures as it likes, and any of them can be as large as it likes.
    @Test(arguments: [
        ((0 ..< 50).map { "none\($0)" } + ["Late"], ["Late.png": Data("x".utf8)], nil),
        ((0 ..< 49).map { "none\($0)" } + ["Late"], ["Late.png": Data("x".utf8)], "x"),
        ([""], ["screenshot.png": Data("x".utf8)], nil),
        (["Big"], ["Big.png": Data(count: 2 << 20 + 1), "Big-small.png": Data("small".utf8)], "small"),
    ] as [([String], [String: Data], String?)])
    func picksTheIcon(names: [String], files: [String: Data], icon: String?) async throws {
        let folder = try Folder()
        try TestApp.make(in: folder("App.app"))
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "a.b", "CFBundleExecutable": "App", "CFBundleIconFiles": names],
            format: .binary, options: 0
        ).write(to: folder("App.app/Info.plist"))
        for (name, data) in files { try data.write(to: folder("App.app/\(name)")) }
        try await IPAArchive.pack(folder("App.app"), into: folder("a.ipa"))
        #expect(try await AppSummary(ipa: folder("a.ipa"), workspace: folder.url).icon == icon.map { Data($0.utf8) })
    }

    /// All of this gets shown, every time the app starts. Nobody could delete an app that Signer hangs over.
    @Test func keepsTextsShort() async throws {
        // A single letter for Swift, with a million accents on it.
        let folder = try Folder(), long = "x" + String(repeating: "\u{301}", count: 1 << 20)
        _ = try await makeIPA(folder)
        try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "a." + long, "CFBundleExecutable": "App", "CFBundleDisplayName": long,
                "CFBundleShortVersionString": long, "CFBundleVersion": long, "MinimumOSVersion": long,
            ], format: .binary, options: 0
        ).write(to: folder("App.app/Info.plist"))
        try await IPAArchive.pack(folder("App.app"), into: folder("long.ipa"))
        let summary = try await AppSummary(ipa: folder("long.ipa"), workspace: folder("work"))
        let texts = [summary.name, summary.bundleID, summary.version, summary.build, summary.minimumOS ?? ""]
            + summary.parts.flatMap { [$0.name, $0.bundleID] }
        #expect(texts.allSatisfy { $0.unicodeScalars.count <= 300 })
        let result = try await SigningJob(
            ipa: folder("long.ipa"), changes: AppChanges(bundleID: "me.new"), identity: TestIdentity.identity(),
            profile: TestApp.profile()
        ).run(in: folder("work"))
        #expect(result.name.unicodeScalars.count == 300 && result.version.unicodeScalars.count == 300)
    }

    /// The library reads what it knows about an app on every start. An app must not be able to make that take forever.
    @Test func refusesTooMuch() async throws {
        let folder = try Folder()
        func summary(_ app: String) async throws -> AppSummary {
            try await IPAArchive.pack(folder(app), into: folder("\(app).ipa"))
            return try await AppSummary(ipa: folder("\(app).ipa"), workspace: folder.url)
        }
        func text(_ count: Int) -> [String: PropertyList] { ["a": .string(String(repeating: "a", count: count))] }
        // The app has it, and so does its widget.
        try TestApp.make(in: folder("Some.app"), entitlements: text(500_000))
        #expect(try await summary("Some.app").parts.count == 3)
        try TestApp.make(in: folder("Much.app"), entitlements: text(530_000))
        await #expect(throws: AppBundle.Problem.tooMuch) { try await summary("Much.app") }

        try TestApp.make(in: folder("Many.app"))
        for index in 0 ..< 498 {
            let bundle = folder("Many.app/PlugIns/\(index).appex")
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Data("junk".utf8).write(to: bundle.appending(path: "Info.plist"))
        }
        await #expect(throws: AppBundle.Problem.tooMuch) { try await summary("Many.app") }
        try FileManager.default.removeItem(at: folder("Many.app/PlugIns/0.appex"))
        try FileManager.default.removeItem(at: folder("Many.app.ipa"))
        #expect(try await summary("Many.app").parts.count == 3)
    }

    /// Unpacked and packed again, which is good to know before all the work and not after it.
    @Test func asksForTheSpaceTwice() async throws {
        let folder = try Folder(), ipa = try await makeIPA(folder)
        let size = try Int64(#require(ipa.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        var job = try SigningJob(ipa: ipa, identity: TestIdentity.identity(), profile: TestApp.profile())
        job.free = 500 << 20 + size * 3 / 2
        await #expect { _ = try await job.run(in: folder("work")) } throws: { error in
            if case IPAArchive.Problem.notEnoughSpace = error { true } else { false }
        }
        job.free = 500 << 20 + size * 2
        _ = try await job.run(in: folder("work"))
    }

    @Test func signsAnIPA() async throws {
        let folder = try Folder(), ipa = try await makeIPA(folder)
        let profile = try TestApp.profile(["aps-environment": "development"])
        let steps = Mutex<[SigningJob.Progress]>([])
        let job = try SigningJob(
            ipa: ipa, changes: AppChanges(bundleID: "me.new", name: "New"), identity: TestIdentity.identity(),
            profile: profile
        )
        let result = try await job.run(in: folder("work")) { step in steps.withLock { $0.append(step) } }
        #expect(result.bundleID == "me.new")
        #expect(result.name == "New")
        #expect(result.version == "1.0")
        #expect(result.plans[""]?.lost == ["com.apple.security.application-groups"])
        #expect(result.plans[""]?.granted["aps-environment"] == .string("development"))
        // Nothing is left but the result.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder("work").path) == [result.ipa.lastPathComponent])

        let progress = steps.withLock { $0 }
        #expect(progress.last?.fraction == 1)
        #expect(Set(progress.map(\.stage)) == Set(SigningJob.Stage.allCases))

        let info = try IPAInfo(contentsOf: result.ipa)
        #expect(info.bundleID == "me.new")
        #expect(info.profile == profile.file)
        try FileManager.default.createDirectory(at: folder("check"), withIntermediateDirectories: true)
        let app = try await IPAArchive.unpack(result.ipa, into: folder("check"))
        #expect(try await BundleCheck.problems(in: app, profile: profile) == [])
        let widget = try #require(AppBundle(folder: app).parts.first { $0.path == "PlugIns/Widget.appex" })
        #expect(widget.entitlements?["application-identifier"] == .string("TEAM123456.me.new.widget"))
    }

    /// Most apps come signed, by someone else and long ago.
    @Test func signsWhatIsSignedAlready() async throws {
        let folder = try Folder(), ipa = try await makeIPA(folder)
        let profile = try TestApp.profile(), identity = try TestIdentity.identity()
        let first = try await SigningJob(ipa: ipa, identity: identity, profile: profile).run(in: folder("work"))
        // The time in a signature has no fractions.
        try await Task.sleep(for: .seconds(1.1))
        let second = try await SigningJob(
            ipa: first.ipa, changes: AppChanges(bundleID: "me.again"), identity: identity, profile: profile
        ).run(in: folder("work"))
        #expect(second.bundleID == "me.again")
        // Each copy has a tag of its own, and only that one.
        let types = try IPAArchive.read(second.ipa, where: { $0 == "Info.plist" })["Info.plist"]
            .flatMap { PropertyList(contents: $0)?.dictionaryValue?["UTExportedTypeDeclarations"]?.arrayValue }
        #expect(types?.compactMap { $0.dictionaryValue?["UTTypeIdentifier"]?.stringValue } == [second.tag])
        #expect(first.tag != second.tag)
        #expect(second.plans[""]?.lost == [])
    }

    /// Signer signs its own next version, and that one has to be the same app to iOS and to the keychain.
    @Test func signsItsOwnNextVersion() async throws {
        let folder = try Folder(), profile = try TestApp.profile()
        // Fresh from the compiler, as the releases are.
        try TestApp.make(in: folder("App.app"))
        try await IPAArchive.pack(folder("App.app"), into: folder("in.ipa"))
        let signer = InstalledCopy(
            bundleID: TestApp.bundleID, identifier: "TEAM123456.*", keychainGroups: ["TEAM123456.*"]
        )
        let result = try await SigningJob(
            ipa: folder("in.ipa"), identity: TestIdentity.identity(), profile: profile, signer: signer
        ).run(in: folder("work"))
        let signed = try await AppSummary(ipa: result.ipa, workspace: folder("work"))
        #expect(signed.parts[0].entitlements?["application-identifier"] == .string("TEAM123456.*"))
        #expect(signed.parts[0].entitlements?["keychain-access-groups"]?.stringsValue
            == ["TEAM123456.com.old.app", "TEAM123456.*"])
        // To anybody else, this name is a mistake.
        try FileManager.default.createDirectory(at: folder("check"), withIntermediateDirectories: true)
        let app = try await IPAArchive.unpack(result.ipa, into: folder("check"))
        #expect(try await BundleCheck.problems(in: app, profile: profile, signer: signer) == [])
        #expect(try await BundleCheck.problems(in: app, profile: profile) == ["App: its entitlements are for another app"])
    }

    /// Its identifier is a keychain group as well, so nobody else may have it.
    @Test func signsNothingThatPosesAsSigner() async throws {
        let folder = try Folder(), profile = try TestApp.profile(), identity = try TestIdentity.identity()
        try TestApp.make(in: folder("App.app"))
        let clip = folder("App.app/AppClips/Small.app")
        try FileManager.default.createDirectory(at: clip, withIntermediateDirectories: true)
        try Programs.contents(of: .program).write(to: clip.appending(path: "Small"))
        func sign(_ signer: InstalledCopy, _ id: String, clip clipID: String) async throws -> String {
            for (file, id, program) in [
                ("App.app/Info.plist", id, "App"),
                ("App.app/AppClips/Small.app/Info.plist", clipID, "Small")
            ] {
                try PropertyListSerialization.data(
                    fromPropertyList: ["CFBundleIdentifier": id, "CFBundleExecutable": program], format: .xml, options: 0
                ).write(to: folder(file))
            }
            try? FileManager.default.removeItem(at: folder("in.ipa"))
            try await IPAArchive.pack(folder("App.app"), into: folder("in.ipa"))
            return try await SigningJob(ipa: folder("in.ipa"), identity: identity, profile: profile, signer: signer)
                .run(in: folder("work")).bundleID
        }
        let signer = InstalledCopy(bundleID: "cat.string.signer", identifier: "TEAM123456.cat.string.signer")
        await #expect(throws: SigningJob.Problem.posesAsSigner(bundleID: "cat.string.signer")) {
            try await sign(signer, "cat.string", clip: "cat.string.signer")
        }
        #expect(try await sign(signer, "cat.string", clip: "cat.string.clip") == "cat.string")
        // The next version of Signer may have a small app of its own, and that one is not Signer.
        #expect(try await sign(signer, "cat.string.signer", clip: "cat.string.signer.clip") == "cat.string.signer")
        let wild = InstalledCopy(bundleID: "cat.string.signer", identifier: "TEAM123456.*")
        await #expect(throws: SigningJob.Problem.posesAsSigner(bundleID: "*")) { try await sign(wild, "*", clip: "*.clip") }
    }

    /// With a profile for one app, all apps have the same identifier. Signer can be one of them, as long as that is not the
    /// name it goes by itself.
    @Test func sharesAProfileWithSigner() async throws {
        let folder = try Folder(), ipa = try await makeIPA(folder), identity = try TestIdentity.identity()
        let one = try TestApp.profile(["application-identifier": "TEAM123456.com.fixed"])
        let group = "TEAM123456.cat.string.signer"
        let signer = InstalledCopy(
            bundleID: "cat.string.signer",
            identifier: "TEAM123456.com.fixed",
            keychainGroups: [group]
        )
        let result = try await SigningJob(ipa: ipa, identity: identity, profile: one, signer: signer)
            .run(in: folder("work"))
        #expect(result.bundleID == "com.old.app")
        #expect(Set(result.plans.values.map(\.identifier)) == ["TEAM123456.com.fixed"])
        #expect(!result.plans.values.contains { $0.keychainGroups.contains(group) })

        for copy in [
            InstalledCopy(bundleID: "com.fixed", identifier: "TEAM123456.com.fixed"),
            InstalledCopy(bundleID: "cat.signer", identifier: "TEAM123456.other", keychainGroups: ["TEAM123456.com.fixed"]),
        ] {
            await #expect {
                try await SigningJob(ipa: ipa, identity: identity, profile: one, signer: copy).run(in: folder("work"))
            } throws: { if case SigningJob.Problem.posesAsSigner = $0 { true } else { false } }
        }

        // Its next version keeps its bundle ID, its identifier and its group.
        let next = try await SigningJob(
            ipa: ipa, changes: AppChanges(bundleID: signer.bundleID), identity: identity, profile: one, signer: signer
        ).run(in: folder("work"))
        #expect(next.bundleID == signer.bundleID && next.plans[""]?.identifier == signer.identifier)
        #expect(next.plans[""]?.keychainGroups.first == group)

        // Also when it has the app ID for itself, and its extensions have no other one to get.
        let own = InstalledCopy(bundleID: "com.fixed", identifier: "TEAM123456.com.fixed")
        let after = try await SigningJob(
            ipa: ipa, changes: AppChanges(bundleID: own.bundleID), identity: identity, profile: one, signer: own
        ).run(in: folder("work"))
        #expect(after.plans.count == 3 && Set(after.plans.values.map(\.identifier)) == [own.identifier])

        // To some parts of iOS this can be the same name.
        for copy in [signer, own] {
            let name = copy.bundleID.uppercased()
            await #expect(throws: SigningJob.Problem.posesAsSigner(bundleID: name)) {
                try await SigningJob(
                    ipa: ipa, changes: AppChanges(bundleID: name), identity: identity, profile: TestApp.profile(),
                    signer: copy
                ).run(in: folder("work"))
            }
        }
    }

    /// The three kinds of profiles there are: for everything, for everything of one company, and for one app.
    @Test func fitsAnAppToAProfile() async throws {
        let folder = try Folder(), ipa = try await makeIPA(folder)
        let summary = try await AppSummary(ipa: ipa, workspace: folder("work"))

        let any = try TestApp.profile()
        #expect(AppChanges().fitting(any, summary) == AppChanges())
        #expect(SigningPreview(summary, AppChanges(), any).uncovered == [])

        let company = try TestApp.profile(["application-identifier": "TEAM123456.com.mine.*"])
        let moved = AppChanges().fitting(company, summary)
        #expect(moved == AppChanges(bundleID: "com.mine.app"))
        #expect(SigningPreview(summary, moved, company).uncovered == [])
        #expect(AppChanges(bundleID: "com.mine.other").fitting(company, summary).bundleID == "com.mine.other")
        // What is borrowed from the old name has to be good for a new one.
        for (old, new) in [("a.My_App", "com.mine.My-App"), ("a.ü", "com.mine.-"), ("...", "com.mine.app")] {
            #expect(AppChanges(bundleID: old).fitting(company, summary).bundleID == new)
        }
        let long = AppChanges(bundleID: "a." + String(repeating: "x", count: 300)).fitting(company, summary).bundleID
        #expect(long?.count == 155 && long.map(AppChanges.isValid) == true)

        let single = try TestApp.profile(["application-identifier": "TEAM123456.com.mine"])
        let alone = AppChanges(name: "N").fitting(single, summary)
        #expect(alone == AppChanges(name: "N"))
        let preview = SigningPreview(summary, alone, single)
        #expect(preview.uncovered == [] && preview.isKnown)
        #expect(preview.lost == ["aps-environment", "com.apple.security.application-groups"])
        // What it promises has to be what happens.
        let result = try await SigningJob(ipa: ipa, changes: alone, identity: TestIdentity.identity(), profile: single)
            .run(in: folder("work"))
        #expect(result.plans.count == 3)
        #expect(Set(result.plans.values.flatMap(\.lost)).sorted() == preview.lost)
        #expect(result.plans.values.allSatisfy { $0.identifier == "TEAM123456.com.mine" })
        let uncovered = SigningPreview(summary, AppChanges(bundleID: "me.new"), company).uncovered
        #expect(uncovered.sorted() == ["me.new", "me.new.reporter", "me.new.widget"])
    }

    /// Whoever looks at an app before it gets signed sees the names it is going to have.
    @Test func knowsTheNamesBefore() async throws {
        let folder = try Folder()
        _ = try await makeIPA(folder)
        for (path, id) in [
            ("PlugIns/A.appex", "org.other.share"), ("PlugIns/B.appex", "org.second.share"),
            ("AppClips/C.app", "com.old.app.Clip"), ("Watch/W.app", "org.other.wrist"),
            ("Watch/W.app/PlugIns/H.appex", "org.other.wrist.hand"),
        ] {
            let bundle = folder("App.app/" + path)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Programs.contents(of: .program).write(to: bundle.appending(path: "P"))
            try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": id, "CFBundleExecutable": "P"], format: .xml, options: 0
            ).write(to: bundle.appending(path: "Info.plist"))
        }
        try await IPAArchive.pack(folder("App.app"), into: folder("more.ipa"))
        let summary = try await AppSummary(ipa: folder("more.ipa"), workspace: folder("work"))
        let changes = AppChanges(bundleID: "me.new"), profile = try TestApp.profile()
        let ids = changes.bundleIDs(of: summary.parts.map { ($0.path, $0.bundleID) })
        #expect(ids["Watch/W.app/PlugIns/H.appex"] == "me.new.wrist.hand" && Set(ids.values).count == ids.count)
        let result = try await SigningJob(ipa: folder("more.ipa"), changes: changes, identity: TestIdentity.identity(),
                                          profile: profile).run(in: folder("work"))
        let signed = try await AppSummary(ipa: result.ipa, workspace: folder("work"))
        #expect(Dictionary(uniqueKeysWithValues: signed.parts.map { ($0.path, $0.bundleID) }) == ids)

        // With a profile for one app, the small app and the one for the watch have to go.
        let single = try TestApp.profile(["application-identifier": "TEAM123456.com.mine"])
        let alone = AppChanges().fitting(single, summary)
        #expect(!alone.removesExtensions && alone.removesWatchApp && alone.removesClips == true)
        #expect(SigningPreview(summary, alone, single).uncovered == [])
        let small = try await SigningJob(
            ipa: folder("more.ipa"), changes: alone, identity: TestIdentity.identity(), profile: single
        ).run(in: folder("work"))
        #expect(small.plans.keys.allSatisfy { !$0.hasPrefix("Watch") && !$0.hasPrefix("AppClips") } && small.plans
            .count == 5)
    }

    @Test func saysWhatIsWrongBeforeItStarts() throws {
        let identity = try TestIdentity.identity()
        #expect(throws: SigningJob.Problem.profileDoesNotCover(bundleID: "com.other", pattern: "com.mine.*")) {
            try SigningJob.check(
                identity: identity, profile: TestApp.profile(["application-identifier": "TEAM123456.com.mine.*"]),
                bundleIDs: ["com.mine.app", "com.other"]
            )
        }
        let stranger = try ProvisioningProfile(file: Encoder.message(Encoder.profile()))
        #expect(throws: SigningJob.Problem.certificateNotInProfile) {
            try SigningJob.check(identity: identity, profile: stranger, bundleIDs: [])
        }
        // Both of them end at some point, and which one it was makes a difference for what to ask for.
        let end = try TestApp.profile().expires
        #expect(throws: SigningJob.Problem.profileExpired(end)) {
            try SigningJob.check(identity: identity, profile: TestApp.profile(), bundleIDs: [], at: end)
        }
        #expect(throws: SigningJob.Problem.certificateExpired(identity.certificate.expires)) {
            try SigningJob.check(
                identity: identity, profile: TestApp.profile(), bundleIDs: [], at: identity.certificate.expires
            )
        }
    }

    /// A common mistake, and iOS only says that the app "could not be installed".
    @Test(arguments: [(Programs.Kind.simulatorProgram, AppBundle.Obstacle.simulator), (.macProgram, .otherSystem)])
    func refusesAppsForOtherSystems(kind: Programs.Kind, obstacle: AppBundle.Obstacle) async throws {
        let folder = try Folder()
        _ = try await makeIPA(folder)
        try Programs.write(kind, to: folder("App.app/App"))
        try await IPAArchive.pack(folder("App.app"), into: folder("other.ipa"))
        let summary = try await AppSummary(ipa: folder("other.ipa"), workspace: folder("work"))
        #expect(summary.obstacle == obstacle)
        let job = try SigningJob(ipa: folder("other.ipa"), identity: TestIdentity.identity(), profile: TestApp.profile())
        await #expect(throws: SigningJob.Problem.cannotRun(obstacle)) { _ = try await job.run(in: folder("work")) }
    }

    @Test func leavesNothingBehindWhenItFails() async throws {
        let folder = try Folder(), ipa = try await makeIPA(folder)
        let job = try SigningJob(
            ipa: ipa, identity: TestIdentity.identity(),
            profile: TestApp.profile(["application-identifier": "TEAM123456.com.mine.*"])
        )
        await #expect(throws: SigningJob.Problem.self) { _ = try await job.run(in: folder("work")) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder("work").path).isEmpty)
    }

    /// Stops it at different moments. It has to end with a cancellation each time, and clean up.
    @Test(arguments: [0, 5, 20, 60, 120])
    func stopsWhenAsked(milliseconds: Int) async throws {
        let folder = try Folder(), ipa = try await makeIPA(folder)
        let job = try SigningJob(ipa: ipa, identity: TestIdentity.identity(), profile: TestApp.profile())
        let work = folder("work")
        let task = Task { try await job.run(in: work) }
        try await Task.sleep(for: .milliseconds(milliseconds))
        task.cancel()
        switch await task.result {
        case let .success(result): try FileManager.default.removeItem(at: result.ipa)
        case let .failure(error): #expect(error is CancellationError)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder("work").path).isEmpty)
    }
}
