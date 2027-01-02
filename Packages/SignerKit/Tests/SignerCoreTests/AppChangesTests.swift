import Foundation
@testable import SignerCore
import SignerTestSupport
import Testing

struct AppChangesTests {
    private func changed(_ changes: AppChanges, _ check: (AppBundle, URL) throws -> Void) throws {
        try Programs.withFolder { folder in
            let url = folder.appending(path: "App.app")
            try TestApp.make(in: url)
            let app = try changes.apply(to: AppBundle(folder: url))
            // What it gives back is what a fresh look at the folder finds.
            let fresh = try AppBundle(folder: url)
            #expect(app.parts.map(\.path) == fresh.parts.map(\.path))
            #expect(app.parts.map(\.info) == fresh.parts.map(\.info))
            try check(app, url)
        }
    }

    @Test func renamesEverythingThatIsNamedAfterTheApp() throws {
        try changed(AppChanges(bundleID: "me.new")) { app, url in
            let ids = Dictionary(uniqueKeysWithValues: app.parts.map { ($0.path, $0.bundleID) })
            #expect(ids == [
                "": "me.new", "PlugIns/Widget.appex": "me.new.widget", "Extensions/Reporter.appex": "me.new.reporter",
                // Frameworks have names of their own.
                "Frameworks/Kit.framework": "org.kit", "PlugIns/Widget.appex/Frameworks/Inner.framework": "org.inner",
            ])
            let widget = try #require(app.parts.first { $0.path == "PlugIns/Widget.appex" })
            #expect(widget.info["NSExtension"] == .dictionary([
                "NSExtensionAttributes": .dictionary(["WKAppBundleIdentifier": .string("me.new.watch")]),
            ]))
            let reporter = try #require(app.parts.first { $0.path == "Extensions/Reporter.appex" })
            #expect(reporter.info["EXAppExtensionAttributes"] == .dictionary([
                "EXExtensionPointIdentifier": .string("me.new.point"),
            ]))
            let points = try PropertyList(contents: Data(contentsOf: url.appending(path: "Extensions/App.appexpt")))
            #expect(points?.dictionaryValue?.keys.sorted() == ["com.apple.point", "me.new.point"])
            // The app may have the old name of its task written into it, so that one has to stay.
            #expect(app.main.info["BGTaskSchedulerPermittedIdentifiers"]?.stringsValue
                == ["com.old.app.refresh", "refresh", "me.new.refresh"])
        }
    }

    /// Adds programs to the test app, each with what is in its Info.plist, and applies the changes.
    private func changed(
        _ changes: AppChanges, adding programs: [String: [String: Any]], _ check: (AppBundle, URL) throws -> Void
    ) throws {
        try Programs.withFolder { folder in
            let url = folder.appending(path: "App.app")
            try TestApp.make(in: url)
            for (path, values) in programs {
                let bundle = url.appending(path: path)
                try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
                try Programs.contents(of: .program).write(to: bundle.appending(path: "Program"))
                try PropertyListSerialization.data(
                    fromPropertyList: values.merging(["CFBundleExecutable": "Program"]) { $1 }, format: .xml, options: 0
                ).write(to: bundle.appending(path: "Info.plist"))
            }
            _ = try changes.apply(to: AppBundle(folder: url))
            try check(AppBundle(folder: url), url)
        }
    }

    /// Somebody changed the ID of the app and forgot about the rest. iOS does not install that. Everything has to be
    /// named after the app it is in, no two may have the same name, and in `Extensions` only one more may follow.
    @Test(arguments: [(nil, "com.old.app"), ("me.new", "me.new")])
    func repairsWhatIsNamedAfterAnotherApp(bundleID: String?, prefix: String) throws {
        try changed(AppChanges(bundleID: bundleID), adding: [
            "PlugIns/A.appex": ["CFBundleIdentifier": "org.other.app.share"],
            "PlugIns/B.appex": ["CFBundleIdentifier": "org.second.share"],
            "PlugIns/C.appex": ["CFBundleIdentifier": "com.old.app.two.names"],
            "Extensions/D.appex": ["CFBundleIdentifier": "com.old.app.also.two"],
            "Watch/Wrist.app": [
                "CFBundleIdentifier": "org.other.app.wrist", "WKCompanionAppBundleIdentifier": "org.other.app",
            ],
            "Watch/Wrist.app/PlugIns/Hand.appex": [
                "CFBundleIdentifier": "org.other.app.wrist.hand",
                "NSExtension": ["NSExtensionAttributes": ["WKAppBundleIdentifier": "org.other.app.wrist"]],
            ],
            "Watch/Wrist.app/PlugIns/Finger.appex": ["CFBundleIdentifier": "org.third.finger"],
        ]) { app, _ in
            let programs = app.parts.filter(\.isProgram)
            #expect(Dictionary(uniqueKeysWithValues: programs.map { ($0.path, $0.bundleID) }) == [
                "": prefix, "PlugIns/Widget.appex": "\(prefix).widget", "Extensions/Reporter.appex": "\(prefix).reporter",
                "PlugIns/A.appex": "\(prefix).share", "PlugIns/B.appex": "\(prefix).share2",
                "PlugIns/C.appex": "\(prefix).two.names", "Extensions/D.appex": "\(prefix).two",
                "Watch/Wrist.app": "\(prefix).wrist", "Watch/Wrist.app/PlugIns/Hand.appex": "\(prefix).wrist.hand",
                "Watch/Wrist.app/PlugIns/Finger.appex": "\(prefix).wrist.finger",
            ])
            let watch = try #require(programs.first { $0.path == "Watch/Wrist.app" })
            #expect(watch.info["WKCompanionAppBundleIdentifier"] == .string(prefix))
            let hand = try #require(programs.first { $0.path.hasSuffix("Hand.appex") })
            #expect(hand.info["NSExtension"] == .dictionary([
                "NSExtensionAttributes": .dictionary(["WKAppBundleIdentifier": .string("\(prefix).wrist")]),
            ]))
        }
    }

    /// A small app for people who do not have the real one needs a name of its own as well. The watch app keeps what is
    /// in it, because it does not work without.
    @Test func removesExtensionsAndNothingElse() throws {
        var changes = AppChanges()
        changes.removesExtensions = true
        try changed(changes, adding: [
            "AppClips/Small.app": ["CFBundleIdentifier": "com.old.app.Clip"],
            "AppClips/Small.app/PlugIns/In.appex": ["CFBundleIdentifier": "com.old.app.Clip.in"],
            "Watch/Wrist.app": ["CFBundleIdentifier": "com.old.app.wrist"],
            "Watch/Wrist.app/PlugIns/Hand.appex": ["CFBundleIdentifier": "com.old.app.wrist.hand"],
        ]) { app, url in
            #expect(app.parts.filter(\.isProgram).map(\.path)
                == ["Watch/Wrist.app/PlugIns/Hand.appex", "Watch/Wrist.app", ""])
            #expect(!FileManager.default.fileExists(atPath: url.appending(path: "AppClips").path))
        }
    }

    private static func siri(_ id: String, _ intents: [String], _ point: String = "intents-service") -> [String: Any] {
        ["CFBundleIdentifier": id, "NSExtension": [
            "NSExtensionPointIdentifier": "com.apple.\(point)", "NSExtensionAttributes": ["IntentsSupported": intents],
        ] as [String: Any]]
    }

    /// iOS does not install an app that knows less about Siri than its watch app does.
    @Test(arguments: [
        // What the app on the phone says itself, and what the extensions there do. Then what is left on the watch.
        ([], [], [], false), (["A"], [], [], false), ([], ["A", "B"], ["A"], true), (["A"], ["B"], ["A"], true),
        (["A", "B", "C"], [], ["A"], true),
    ] as [([String], [String], [String], Bool)])
    func keepsSiriOnTheWatchInLine(app own: [String], phone: [String], watch: [String], isKept: Bool) throws {
        var programs: [String: [String: Any]] = [
            "Watch/W.app": ["CFBundleIdentifier": "com.old.app.watch", "INIntentsSupported": ["A"]],
            "Watch/W.app/PlugIns/S.appex": Self.siri("com.old.app.watch.siri", ["A", "B"]),
            "Watch/W.app/PlugIns/K.appex": ["CFBundleIdentifier": "com.old.app.watch.kit"],
        ]
        if !phone.isEmpty { programs["PlugIns/P.appex"] = Self.siri("com.old.app.siri", phone) }
        programs[""] = ["CFBundleIdentifier": "com.old.app", "INIntentsSupported": own]
        try changed(AppChanges(), adding: programs) { app, _ in
            let left = Set(app.parts.map(\.path))
            #expect(left.contains("Watch/W.app/PlugIns/S.appex") == isKept && left.contains("Watch/W.app/PlugIns/K.appex"))
            let wrist = try #require(app.parts.first { $0.path == "Watch/W.app" })
            #expect((wrist.info["INIntentsSupported"]?.stringsValue ?? []) == (own.contains("A") ? ["A"] : watch))
        }
        // The one on the phone goes, and then the one on the watch has to go as well.
        var changes = AppChanges()
        changes.removesExtensions = true
        try changed(changes, adding: programs) { app, _ in
            let isCovered = Set(own).isSuperset(of: ["A", "B"])
            #expect(app.parts.contains { $0.path == "Watch/W.app/PlugIns/S.appex" } == isCovered)
            #expect(app.parts.contains { $0.path == "Watch/W.app/PlugIns/K.appex" })
        }
    }

    /// What only shows something for Siri does not count, and everything in the extension that goes is gone as well.
    @Test func removesSiriCompletely() throws {
        let gone = "Watch/W.app/PlugIns/S.appex"
        try Programs.withFolder { folder in
            let url = folder.appending(path: "App.app")
            try TestApp.make(in: url)
            for (path, values) in [
                ("Watch/W.app", ["CFBundleIdentifier": "com.old.app.watch"]),
                ("PlugIns/UI.appex", Self.siri("com.old.app.ui", ["A"], "intents-ui-service")),
                (gone, Self.siri("com.old.app.watch.siri", ["A"])),
                (gone + "/Frameworks/X.framework", ["CFBundleIdentifier": "org.x"]),
            ] as [(String, [String: Any])] {
                let bundle = url.appending(path: path)
                try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
                try Programs.contents(of: .program).write(to: bundle.appending(path: "Program"))
                try PropertyListSerialization.data(
                    fromPropertyList: values.merging(["CFBundleExecutable": "Program"]) { $1 }, format: .xml, options: 0
                ).write(to: bundle.appending(path: "Info.plist"))
            }
            let app = try AppChanges().apply(to: AppBundle(folder: url))
            #expect(try app.parts.map(\.path) == AppBundle(folder: url).parts.map(\.path))
            #expect(!app.parts.contains { $0.path.hasPrefix(gone) } && app.parts.contains { $0.path == "PlugIns/UI.appex" })
        }
    }

    @Test func keepsTheRestAsItIs() throws {
        try changed(AppChanges()) { app, url in
            #expect(app.main.bundleID == TestApp.bundleID)
            #expect(app.main.info["UISupportedDevices"] == nil)
            #expect(app.main.info["CFBundleName"] == .string("App"))
            let untouched = try String(contentsOf: url.appending(path: "PkgInfo"), encoding: .utf8)
            #expect(untouched == "APPL????")
        }
    }

    @Test func changesTheNameInEveryLanguage() throws {
        var changes = AppChanges(name: "Salt & Straw")
        changes.version = "9.9"
        try changed(changes) { app, url in
            #expect(app.main.name == "Salt & Straw")
            #expect(app.main.info["CFBundleShortVersionString"] == .string("9.9"))
            let english = try PropertyList(contents: Data(contentsOf: url.appending(path: "en.lproj/InfoPlist.strings")))
            #expect(english == .dictionary(["NSCameraUsageDescription": .string("why")]))
            let table = try PropertyList(contents: Data(contentsOf: url.appending(path: "InfoPlist.loctable")))
            #expect(table == .dictionary(["de": .dictionary(["Other": .string("x")])]))
        }
    }

    @Test func removesExtensions() throws {
        var changes = AppChanges()
        changes.removesExtensions = true
        try changed(changes) { app, url in
            #expect(app.parts.map(\.path) == ["Frameworks/Kit.framework", ""])
            #expect(!FileManager.default.fileExists(atPath: url.appending(path: "Extensions").path))
        }
    }

    @Test(arguments: [
        "",
        "one",
        "a..b",
        ".a.b",
        "a.b.",
        "a b.c",
        "a.b/c",
        "a.ü",
        "../a.b",
        "a.*",
        String(repeating: "a.", count: 90) + "a"
    ])
    func refusesBadBundleIDs(id: String) throws {
        #expect(!AppChanges.isValid(bundleID: id))
        try Programs.withFolder { folder in
            try TestApp.make(in: folder)
            let app = try AppBundle(folder: folder)
            #expect(throws: AppChanges.Problem.invalidBundleID(id)) { try AppChanges(bundleID: id).apply(to: app) }
        }
    }

    @Test func takesGoodBundleIDs() {
        for id in ["a.b", "com.example.App-2", "1.2.3"] { #expect(AppChanges.isValid(bundleID: id)) }
    }
}

struct EntitlementPlanTests {
    private func plan(
        _ requested: [String: PropertyList]?, _ profile: [String: Any] = [:], bundleID: String = "me.new",
        signer: InstalledCopy? = nil
    ) throws -> EntitlementPlan {
        try EntitlementPlan(
            requested: requested, profile: TestApp.profile(profile), bundleID: bundleID, mainBundleID: "me.new",
            signer: signer
        )
    }

    @Test func alwaysNamesTheAppAndItsTeam() throws {
        let plan = try plan([:], bundleID: "me.new.widget")
        #expect(plan.granted == [
            "application-identifier": .string("TEAM123456.me.new.widget"),
            "com.apple.developer.team-identifier": .string("TEAM123456"), "get-task-allow": .boolean(true),
            // The app's own group, so that the two can share what they store.
            "keychain-access-groups": .array([.string("TEAM123456.me.new")]),
        ])
        #expect(plan.lost.isEmpty)
        #expect(plan.isKnown)
    }

    @Test func movesKeychainGroupsToTheNewTeam() throws {
        let old = PropertyList.array([
            .string("OLDTEAM123.com.old.app"), .string("OLDTEAM123.shared"), .string("com.apple.token"),
        ])
        let plan = try plan(["keychain-access-groups": old])
        #expect(plan.granted["keychain-access-groups"]?.stringsValue == [
            "TEAM123456.me.new", "TEAM123456.com.old.app", "TEAM123456.shared", "com.apple.token",
        ])
        #expect(plan.oldKeychainGroups == ["OLDTEAM123.com.old.app", "OLDTEAM123.shared", "com.apple.token"])
    }

    /// Two developers can have had groups of the same name, and an app can be signed by the same one again.
    @Test func namesEveryGroupOnce() throws {
        let plan = try plan(["keychain-access-groups": .array([
            .string("OLDTEAM123.me.new"), .string("OLDTEAM123.shared"), .string("OTHER12345.shared"),
        ])])
        #expect(plan.keychainGroups == ["TEAM123456.me.new", "TEAM123456.shared"])
        let same = try self.plan(["keychain-access-groups": .array([.string("TEAM123456.shared")])])
        #expect(same.keychainGroups == ["TEAM123456.me.new", "TEAM123456.shared"] && same.oldKeychainPrefixes == [])
    }

    /// Nobody checks what an app asks for before it gets signed. With one of these it could read the keys of the
    /// certificates.
    @Test func keepsOthersOutOfTheKeychainOfTheSigner() throws {
        let asked = ["OLDTEAM123", "TEAM123456"].flatMap { ["\($0).cat.signer", "\($0).*", "\($0).more"] }
        let request = ["keychain-access-groups": PropertyList.array(
            (asked + ["OLDTEAM123.shared", "com.apple.token"]).map(PropertyList.string)
        )]
        let signer = InstalledCopy(
            bundleID: "cat.signer", identifier: "TEAM123456.cat.signer",
            keychainGroups: ["TEAM123456.*", "TEAM123456.more", "com.apple.token"]
        )
        for bundleID in ["me.new", "me.new.widget"] {
            let plan = try plan(request, bundleID: bundleID, signer: signer)
            #expect(plan.keychainGroups == ["TEAM123456.me.new", "TEAM123456.shared", "com.apple.token"])
        }
        // Some signers leave the star in the identifier as well, and it is a group like any other.
        let wild = InstalledCopy(bundleID: "cat.signer", identifier: "TEAM123456.*")
        #expect(try !plan(request, signer: wild).keychainGroups.contains("TEAM123456.*"))
    }

    /// In a signature, the star is no pattern but the name of one group, and whoever else copies it is in there too.
    @Test func asksForNoGroupWithAStar() throws {
        let old = ["TEAM123456.*", "OLDTEAM123.*", "TEAM123456.shared"]
        let plan = try plan(["keychain-access-groups": .array(old.map(PropertyList.string))])
        #expect(plan.keychainGroups == ["TEAM123456.me.new", "TEAM123456.shared"])
        #expect(try EntitlementPlan(
            requested: nil, profile: TestApp.profile(["application-identifier": "TEAM123456.com.fixed"]), bundleID: "*",
            mainBundleID: "*"
        ).keychainGroups == [])
        // Nothing in the app is named like that, so there is nothing to fix.
        #expect(plan.oldKeychainPrefixes == [])
    }

    /// With a profile for one app, everything has the identifier that is in it, and nobody else's keychain group.
    @Test func sharesTheIdentifierOfAProfileForOneApp() throws {
        let one = ["application-identifier": "TEAM123456.com.fixed"]
        for bundleID in ["me.new", "me.new.widget"] {
            let plan = try plan(nil, one, bundleID: bundleID)
            #expect(plan.identifier == "TEAM123456.com.fixed")
            #expect(plan.keychainGroups == ["TEAM123456.me.new"])
        }
        // A signer that is one of them keeps its own group for itself, and its next version gets the same again.
        let request = ["keychain-access-groups": PropertyList.array([
            .string("TEAM123456.cat.signer"), .string("OLDTEAM123.cat.signer"), .string("TEAM123456.com.fixed"),
        ])]
        let signer = InstalledCopy(
            bundleID: "cat.signer", identifier: "TEAM123456.com.fixed", keychainGroups: ["TEAM123456.cat.signer"]
        )
        #expect(try plan(request, one, signer: signer).keychainGroups == ["TEAM123456.me.new", "TEAM123456.com.fixed"])
        let itself = InstalledCopy(bundleID: "me.new", identifier: signer.identifier, keychainGroups: ["TEAM123456.me.new"])
        let next = try plan(nil, one, signer: itself)
        #expect(next.identifier == itself.identifier && next.keychainGroups == itself.keychainGroups)
    }

    @Test func knowsWhatIsItsOwn() {
        func copy(_ identifier: String, _ groups: [String] = []) -> InstalledCopy {
            InstalledCopy(bundleID: "cat.signer", identifier: identifier, keychainGroups: groups)
        }
        let own = "TEAM123456.cat.signer", shared = "TEAM123456.com.fixed", star = "TEAM123456.*"
        #expect(copy(own).hasOwnIdentifier && !copy(shared).hasOwnIdentifier && !copy(star).hasOwnIdentifier)
        #expect(copy(own).ownGroups == [own] && copy(own).keyGroup == own)
        #expect(copy(shared, [own]).ownGroups == [own] && copy(shared, [own]).keyGroup == own)
        // As Feather signs it.
        #expect(copy(shared, [star, "com.apple.token"]).ownGroups == [star])
        #expect(copy(shared, [star, "com.apple.token"]).keyGroup == shared)
        #expect(copy(star, [star]).ownGroups == [star] && copy(star, [star]).keyGroup == star)
        #expect(copy(shared, [shared]).ownGroups == [])
        for name in ["cat.Signer", "CAT.SIGNER", "cat.\u{17F}igner", "c\u{E1}t.signer", "cat.\u{FF53}igner"] {
            #expect(copy(shared).isImitated(by: name))
        }
        for name in ["cat.signer", "cat.signer2", "cat.signe", ""] { #expect(!copy(shared).isImitated(by: name)) }
    }

    /// iOS refuses a new version that is called anything else, and without its groups it does not find its keys.
    @Test(arguments: ["TEAM123456.me.new", "TEAM123456.*"]) func replacesTheSigner(identifier: String) throws {
        let signer = InstalledCopy(
            bundleID: "me.new", identifier: identifier, keychainGroups: ["TEAM123456.*", "com.apple.token"]
        )
        let plan = try plan(nil, signer: signer), widget = try self.plan(nil, bundleID: "me.new.widget", signer: signer)
        #expect(plan.granted["application-identifier"] == .string(identifier))
        #expect(widget.granted["application-identifier"] == .string("TEAM123456.me.new.widget"))
        for plan in [plan, widget] {
            #expect(plan.keychainGroups == ["TEAM123456.me.new", "TEAM123456.*", "com.apple.token"])
        }
    }

    /// A profile for a single app, or from somebody else, does not allow what the signer is called. iOS does not install
    /// the result over it, and there is nothing to be done about that here.
    @Test(arguments: [("TEAM123456.*", "TEAM123456.me.new"), ("OTHER12345.me.new", "TEAM123456.*")])
    func doesNotReplaceTheSigner(identifier: String, allowed: String) throws {
        let signer = InstalledCopy(bundleID: "me.new", identifier: identifier, keychainGroups: ["OTHER12345.more"])
        let plan = try plan(nil, ["application-identifier": allowed], signer: signer)
        #expect(plan.granted["application-identifier"] == .string("TEAM123456.me.new"))
        #expect(plan.keychainGroups == ["TEAM123456.me.new"])
        #expect(try !signer.isReplaced(by: "me.new", with: TestApp.profile(["application-identifier": allowed])))
    }

    /// The screens work this out again and again. An app can ask for as many groups as it likes.
    @Test(.timeLimit(.minutes(1))) func isQuickWithManyGroups() throws {
        let groups = PropertyList.array((0 ..< 100_000).map { .string("OLDTEAM123.\($0)") })
        let keys = ["keychain-access-groups", "com.apple.security.application-groups"]
        let plan = try plan([keys[0]: groups, keys[1]: groups], [keys[1]: ["OLDTEAM123.*"]])
        #expect(plan.keychainGroups.count == 100_001 && plan.lostGroups.isEmpty)
        #expect(plan.oldKeychainPrefixes == ["OLDTEAM123."])
    }

    @Test func saysWhatGetsLost() throws {
        let plan = try plan([
            "aps-environment": .string("production"),
            "com.apple.security.application-groups": .array([.string("group.old")]),
            "com.apple.developer.associated-domains": .array([.string("applinks:example.com")]),
            "com.apple.developer.siri": .boolean(true), "beta-reports-active": .boolean(true),
        ], ["aps-environment": "development", "com.apple.developer.associated-domains": "*"])
        #expect(plan.lost == ["com.apple.developer.siri", "com.apple.security.application-groups"])
        #expect(plan.lostGroups == ["group.old"])
        #expect(plan.granted["aps-environment"] == .string("development"))
        #expect(plan.granted["com.apple.developer.associated-domains"] == .array([.string("applinks:example.com")]))
    }

    @Test func usesTheGroupsOfTheProfile() throws {
        let plan = try plan(
            ["com.apple.security.application-groups": .array([.string("group.old")])],
            ["com.apple.security.application-groups": ["group.mine"]]
        )
        #expect(plan.granted["com.apple.security.application-groups"] == .array([.string("group.mine")]))
        #expect(plan.lostGroups == ["group.old"])
        #expect(plan.lost.isEmpty)
    }

    @Test func fillsInWildcards() throws {
        let key = "com.apple.developer.ubiquity-kvstore-identifier"
        let plan = try plan([key: .string("OLDTEAM123.com.old.app")], [key: "TEAM123456.*"])
        #expect(plan.granted[key] == .string("TEAM123456.me.new"))
    }

    /// An IPA fresh from a compiler says nothing about what the app needs. Then it gets what there is, and nothing with
    /// a star in it, because iOS takes those literally.
    @Test func givesEverythingWhenNothingIsKnown() throws {
        let plan = try plan(nil, [
            "aps-environment": "development", "com.apple.developer.siri": true,
            "com.apple.developer.associated-domains": "*",
            "com.apple.security.application-groups": ["group.mine"], "wild": ["a.*"],
        ])
        #expect(!plan.isKnown)
        #expect(plan.lost.isEmpty)
        #expect(plan.granted["aps-environment"] == .string("development"))
        #expect(plan.granted["com.apple.developer.siri"] == .boolean(true))
        #expect(plan.granted["com.apple.security.application-groups"] == .array([.string("group.mine")]))
        #expect(plan.granted["wild"] == nil)
        #expect(plan.granted["com.apple.developer.associated-domains"] == nil)
    }
}
