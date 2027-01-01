import Foundation
@testable import SignerRepos
import Testing

struct RepoReaderTests {
    static let address = URL(string: "https://example.com/repo.json")!

    private func read(_ json: String) throws -> Repo {
        try RepoReader.repo(from: Data(json.utf8), at: Self.address)
    }

    /// Made up, with the same fields as a real one.
    private static let complete = """
    {
      "name": "Example", "identifier": "com.example.repo", "subtitle": "Some apps", "description": "All of them.",
      "website": "https://example.com", "tintColor": "#171717", "featuredApps": ["com.example.two", "com.gone"],
      "apps": [
        {
          "name": "One", "bundleIdentifier": "com.example.one", "developerName": "Me", "subtitle": "The\\r\\n\\n \\tfirst",
          "localizedDescription": "It does things.", "iconURL": "https://example.com/one.png", "category": "utilities",
          "beta": true, "screenshots": ["https://example.com/1.png", {"imageURL": "https://example.com/2.png", "width": 2556, "height": 1179}],
          "versions": [
            {
              "version": "2.0", "buildVersion": "7", "marketingVersion": "2.0 / Tweak 3", "date": "2026-12-16T00:00:00-06:00",
              "localizedDescription": "New.", "downloadURL": "https://example.com/one-2.ipa", "size": 1234,
              "minOSVersion": "27.0", "sha256": "\(String(repeating: "AB", count: 32))"
            },
            {"version": "1.10", "buildVersion": "6", "date": "2026-11-01", "downloadURL": "http://example.com/one-1.10.ipa", "size": "99"},
            {"version": "1.9", "date": "2026-10-01", "downloadURL": "https://example.com/one%201.9%20[old].ipa"}
          ],
          "appPermissions": {
            "entitlements": ["aps-environment"], "privacy": {"NSCameraUsageDescription": "To see."}
          },
          "version": "2.0", "versionDate": "2026-12-16", "versionDescription": "New.", "downloadURL": "https://example.com/one-2.ipa"
        },
        {
          "name": "Two", "bundleIdentifier": "com.example.two", "version": 1.5, "versionDate": "2023-2-17",
          "versionDescription": "Better", "localizedDescription": "About Two", "downloadURL": "https://example.com/two.ipa",
          "screenshotURLs": ["https://example.com/old.png"], "patreon": {"pledge": 3},
          "appPermissions": {
            "entitlements": [{"name": "get-task-allow"}],
            "privacy": [{"name": "LocalNetwork", "usageDescription": "To find."}]
          }
        }
      ],
      "news": []
    }
    """

    @Test func readsEverything() throws {
        let repo = try read(Self.complete)
        #expect(repo.name == "Example")
        #expect(repo.skipped == 0)
        #expect(repo.apps.map(\.name) == ["One", "Two"])
        #expect(repo.featuredApps.map(\.name) == ["Two"])

        let one = repo.apps[0]
        #expect(one.developer == "Me")
        // It gets one line on the screen.
        #expect(one.subtitle == "The first")
        #expect(one.isBeta && !one.needsPatreon)
        #expect(one.screenshots.map(\.width) == [nil, 2556])
        #expect(one.entitlements == ["aps-environment"])
        #expect(one.privacy == ["NSCameraUsageDescription": "To see."])
        #expect(one.versions.map(\.version) == ["2.0", "1.10", "1.9"])
        #expect(one.versions.map(\.id) == [0, 1, 2])
        #expect(one.versions[0].title == "2.0 / Tweak 3")
        #expect(one.versions[0].notes == "New.")
        #expect(one.versions[0].sha256 == String(repeating: "ab", count: 32))
        #expect(one.versions[1].url.absoluteString == "https://example.com/one-1.10.ipa")
        #expect(one.versions[1].size == 99)
        #expect(one.versions[2].url.absoluteString == "https://example.com/one%201.9%20%5Bold%5D.ipa")

        let two = repo.apps[1]
        #expect(two.versions.map(\.version) == ["1.5"])
        #expect(two.versions[0].notes == "Better")
        #expect(two.about == "About Two")
        #expect(two.needsPatreon)
        #expect(two.screenshots.count == 1)
        #expect(two.entitlements == ["get-task-allow"])
        #expect(two.privacy == ["NSLocalNetworkUsageDescription": "To find."])
    }

    /// Most repos say something short about an app, and nearly all of the others something long.
    @Test func hasALineForLists() throws {
        var app = try read(Self.complete).apps[0]
        #expect(app.line == "The first")
        app.subtitle = nil
        #expect(app.line == "It does things.")
        app.about = "One\r\n\n \ttwo\nthree"
        #expect(app.line == "One two three")
        app.about = String(repeating: "a", count: 150)
        #expect(app.line == app.about)
        app.about = String(repeating: "word\n", count: 1000)
        #expect(app.line == Array(repeating: "word", count: 30).joined(separator: " ") + "…")
        app.about = "x" + String(repeating: "\u{301}", count: 5000)
        #expect(app.line.map { $0.unicodeScalars.count <= 151 } == true)
        app.about = nil
        #expect(app.line == nil)
    }

    /// Everything in a repo ends up on the screen at some point, so nothing in it can be as long as it likes.
    @Test(arguments: [true, false])
    func keepsPermissionsShort(asList: Bool) throws {
        // The last character is a letter with thousands of accents.
        let long = "x" + String(repeating: "\u{301}", count: 5000)
        let names = (0 ..< 300).map { "NS\(1000 + $0)" + long }
        let privacy: Any = asList ? names.map { ["name": $0, "usageDescription": long] }
            : Dictionary(uniqueKeysWithValues: names.map { ($0, long) })
        let data = try JSONSerialization.data(withJSONObject: ["apps": [[
            "bundleIdentifier": "a", "version": "1", "downloadURL": "https://a.b/c.ipa",
            "appPermissions": ["privacy": privacy, "entitlements": names],
        ]]])
        let app = try #require(RepoReader.repo(from: data, at: Self.address).apps.first)
        #expect(app.privacy.count == 100)
        #expect(app.privacy.allSatisfy { $0.key.unicodeScalars.count <= 320 && $0.value.unicodeScalars.count == 1000 })
        #expect(app.entitlements.allSatisfy { $0.unicodeScalars.count <= 300 })
    }

    @Test func saysWhichSystemItWouldTake() throws {
        var app = try read(Self.complete).apps[0]
        func version(_ minimum: String?, _ maximum: String?) -> Repo.Version {
            var version = app.versions[0]
            (version.minimumOS, version.maximumOS) = (minimum, maximum)
            return version
        }
        let system = OperatingSystemVersion(majorVersion: 26, minorVersion: 5, patchVersion: 0)
        #expect(version("27.0", "28.0").obstacle(on: system) == .needs("27.0"))
        #expect(version("15.0", "18.0").obstacle(on: system) == .lastSupported("18.0"))
        #expect(version("15.0", nil).obstacle(on: system) == nil)
        // Of several versions, the one that comes closest counts. A newer iOS can be had, an older one cannot.
        app.versions = [version("28.0", nil), version("27.0", nil), version("27.5", nil)]
        #expect(app.obstacle(on: system) == .needs("27.0"))
        app.versions = [version(nil, "17.0"), version(nil, "18.0"), version(nil, "16.0")]
        #expect(app.obstacle(on: system) == .lastSupported("18.0"))
        app.versions.append(version("27.0", nil))
        #expect(app.obstacle(on: system) == .needs("27.0"))
    }

    /// As in the manual, where commas are left behind.
    @Test func readsWhatIsAlmostJSON() throws {
        let repo = try read("\u{FEFF}" + """
        {"apps": [{"bundleIdentifier": "a.b", "version": "1", "downloadURL": "https://a.b/c.ipa",},], "news": [],}
        """)
        #expect(repo.name == "example.com")
        #expect(repo.apps.map(\.name) == ["a.b"])
    }

    @Test func leavesOutWhatMakesNoSense() throws {
        let repo = try read("""
        {"name": 7, "featuredApps": "none", "apps": [
          null, 5, [], {}, {"name": "No ID", "downloadURL": "https://a.b/c.ipa", "version": "1"},
          {"bundleIdentifier": "no.versions", "versions": []},
          {"bundleIdentifier": "bad.links", "versions": [
            {"version": "1", "downloadURL": "file:///etc/passwd"}, {"version": "1", "downloadURL": "itms-services://?x"},
            {"version": "1", "downloadURL": "javascript:alert(1)"}, {"version": "1", "downloadURL": ""}, {"version": "1"}
          ]},
          {"bundleIdentifier": "only.tv", "versions": [{"version": "1", "platform": "tvOS", "downloadURL": "https://a.b/c.ipa"}]},
          {"bundleIdentifier": "good", "name": "  ", "size": -5, "version": "1", "downloadURL": "https://a.b/c.ipa",
           "minOSVersion": "iOS 15", "sha256": "none", "versionDate": "yesterday", "screenshots": {"iphone": 3, "ipad": ["https://a.b/i.png"]}}
        ]}
        """)
        #expect(repo.name == "7")
        #expect(repo.skipped == 8)
        let good = try #require(repo.apps.first)
        #expect(repo.apps.count == 1)
        #expect(good.name == "good")
        let version = good.versions[0]
        #expect(version.size == nil && version.minimumOS == nil && version.sha256 == nil && version.date == nil)
        #expect(good.iPadScreenshots.count == 1 && good.screenshots.isEmpty)
    }

    /// The screens go through all of them, so there is an end to how many are kept. Those are the newest ones.
    @Test(arguments: [true, false])
    func keepsTheNewestVersions(asList: Bool) throws {
        func version(_ day: Int) -> [String: Any] {
            let date = Date(timeIntervalSince1970: Double(day) * 86400).formatted(.iso8601.year().month().day())
            return ["version": "\(day)", "downloadURL": "https://a.b/c.ipa", "date": date]
        }
        let days = asList ? Array((0 ..< 900).reversed()) : Array(0 ..< 900)
        let apps: [[String: Any]] = asList ? [["bundleIdentifier": "a", "versions": days.map(version)]]
            : days.map { version($0).merging(["bundleIdentifier": "a"]) { first, _ in first } }
        let data = try JSONSerialization.data(withJSONObject: ["apps": apps])
        let versions = try #require(RepoReader.repo(from: data, at: Self.address).apps.first).versions
        #expect(versions.map(\.version) == (400 ..< 900).reversed().map(String.init))
        #expect(versions.map(\.id) == Array(0 ..< 500))
    }

    /// One of the largest repos names each app again for every version of it.
    @Test func putsVersionsOfTheSameAppTogether() throws {
        let entries = [
            ("X", "1", "2026-01-01"),
            ("X", "3", "2026-03-01"),
            ("Y", "9", "2026-01-01"),
            ("X", "2", "2026-02-01")
        ]
        let repo = try read("{\"apps\": [" + entries.map {
            "{\"bundleIdentifier\": \"a\", \"name\": \"\($0.0)\", \"version\": \"\($0.1)\", \"versionDate\": \"\($0.2)\", \"downloadURL\": \"https://a.b/\($0.1).ipa\"}"
        }.joined(separator: ",") + "]}")
        #expect(repo.apps.map(\.name) == ["X", "Y"])
        #expect(repo.apps[0].versions.map(\.version) == ["3", "2", "1"])
        #expect(repo.apps[0].versions.map(\.id) == [0, 1, 2])
    }

    @Test(arguments: [
        ("<!DOCTYPE html><html></html>", RepoProblem.webPage), ("\n  <html>", .webPage), ("", .notARepo),
        ("404: Not Found", .notARepo), ("[]", .notARepo), ("{\"apps\": {}}", .notARepo), ("source[c29tZXRoaW5n]", .notARepo),
        (String(repeating: "[", count: 100_000), .notARepo),
    ])
    func refusesOtherFiles(text: String, problem: RepoProblem) {
        #expect(throws: problem) { try read(text) }
    }

    @Test(arguments: [
        ("2026-12-16T00:00:00-06:00", 1_797_400_800.0), ("2026-12-16T06:00:00Z", 1_797_400_800),
        ("2026-12-16T06:00:00.1234567Z", 1_797_400_800), ("2026-12-16T11:30:00+0530", 1_797_400_800),
        ("2026-12-16T06:00", 1_797_400_800), ("2026-12-16", 1_797_379_200), ("2023-2-17", 1_676_592_000),
        ("1970-01-01", 0), ("2024-02-29", 1_709_164_800), ("2000-03-01T00:00:00Z", 951_868_800),
    ])
    func readsDates(text: String, seconds: Double) {
        #expect(RepoReader.date(text) == Date(timeIntervalSince1970: seconds))
    }

    @Test(arguments: [
        "",
        "yesterday",
        "2026",
        "2026-13-01",
        "2026-01-32",
        "2026-01-01T25:00:00Z",
        "2026-01-01T1",
        "-1-2-3",
        "T",
        "1-1-1"
    ])
    func refusesOtherDates(text: String) {
        #expect(RepoReader.date(text) == nil)
    }

    /// Against the system's own calendar.
    @Test func countsDaysCorrectly() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        for day in stride(from: 0, to: 50000, by: 13) {
            let date = Date(timeIntervalSince1970: Double(day) * 86400)
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            #expect(RepoReader.date("\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)") == date)
        }
    }

    @Test func picksTheVersionThatRuns() throws {
        let app = try read(Self.complete).apps[0]
        let old = OperatingSystemVersion(majorVersion: 26, minorVersion: 5, patchVersion: 0)
        let new = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        #expect(app.latest(for: old)?.version == "1.10")
        #expect(app.latest(for: new)?.version == "2.0")

        #expect(app.update(over: "1.9", build: nil, for: old)?.version == "1.10")
        #expect(app.update(over: "1.9", build: nil, for: new)?.version == "2.0")
        #expect(app.update(over: "1.10", build: "6", for: old) == nil)
        #expect(app.update(over: "2.0", build: "7", for: new) == nil)
        // No longer in the list, so only the numbers are left to go by.
        #expect(app.update(over: "1.2", build: nil, for: new)?.version == "2.0")
        #expect(app.update(over: "2.0.0", build: nil, for: new) == nil)
        #expect(app.update(over: "3", build: nil, for: new) == nil)
    }

    /// After a version that was only for testing comes the real one. It has the same number and a later build.
    @Test func noticesALaterBuild() throws {
        let app = try read(Self.complete).apps[0]
        let system = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        #expect(app.update(over: "2.0", build: "6", for: system)?.build == "7")
        #expect(app.update(over: "2.0.0", build: "6.12", for: system)?.build == "7")
        for (version, build) in [("2.0", "7.0"), ("2.0", "8"), ("2.0", "10"), ("2.1", "1"), ("2.0.1", "6")] {
            #expect(app.update(over: version, build: build, for: system) == nil, "\(version) (\(build))")
        }
        // Without a build, there is nothing to tell them apart by.
        #expect(!Repo.Version.isLater(("2", nil), than: ("2", "1")) && !Repo.Version.isLater(("2", "3"), than: ("2", nil)))
    }

    @Test func knowsTheLastSystemAVersionRunsOn() throws {
        var version = try read(Self.complete).apps[0].versions[2]
        version.maximumOS = "26.3"
        func runs(_ major: Int, _ minor: Int, _ patch: Int) -> Bool {
            version.runs(on: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch))
        }
        #expect(runs(26, 3, 0) && runs(26, 3, 1) && runs(18, 7, 9))
        #expect(!runs(26, 4, 0) && !runs(27, 0, 0) && !runs(26, 30, 0))
    }

    @Test func survivesDamage() {
        let whole = Data(Self.complete.utf8)
        var generator = SystemRandomNumberGenerator()
        for _ in 0 ..< 300 {
            var damaged = whole
            for _ in 0 ..< 3 { damaged[Int.random(in: 0 ..< whole.count, using: &generator)] = UInt8.random(
                in: 0 ... 255,
                using: &generator
            ) }
            _ = try? RepoReader.repo(from: damaged, at: Self.address)
            _ = try? RepoReader.repo(
                from: damaged.prefix(Int.random(in: 0 ..< whole.count, using: &generator)),
                at: Self.address
            )
        }
    }
}

struct WebAddressTests {
    @Test(arguments: [
        ("example.com/repo.json", "https://example.com/repo.json"),
        ("  https://example.com/repo.json\n", "https://example.com/repo.json"),
        ("http://example.com:80/a", "https://example.com/a"),
        ("HTTPS://Example.com/a?b=c", "HTTPS://Example.com/a?b=c"),
        ("altstore://source?url=https://example.com/apps.json", "https://example.com/apps.json"),
        ("sidestore://source?url=https%3A%2F%2Fexample.com%2Fa%3Fb%3Dc", "https://example.com/a?b=c"),
        ("feather://source/https://example.com/apps.json", "https://example.com/apps.json"),
        ("feather://source/https%3A%2F%2Fexample.com%2Fapps.json", "https://example.com/apps.json"),
        ("signer://source?url=http://example.com/apps.json", "https://example.com/apps.json"),
        ("altstore://install?url=https%3A%2F%2Fexample.com%2FMy%2520App.ipa", "https://example.com/My%20App.ipa"),
        ("feather://install/https://example.com/a.ipa", "https://example.com/a.ipa"),
        ("example.com/a.ipa", "https://example.com/a.ipa"),
        ("https://github.com/a/b/releases/download/1.0/a.ipa", "https://github.com/a/b/releases/download/1.0/a.ipa"),
        ("https://github.com/a/b/blob/main/x/apps.json", "https://raw.githubusercontent.com/a/b/main/x/apps.json"),
        ("https://github.com/a/b", "https://github.com/a/b"),
        ("<https://example.com/a.ipa>", "https://example.com/a.ipa"),
        ("“https://example.com/a.ipa”", "https://example.com/a.ipa"),
        ("\"https://example.com/a.ipa\"", "https://example.com/a.ipa"),
        ("'https://example.com/a.ipa'", "https://example.com/a.ipa"),
        ("bücher.example", "https://xn--bcher-kva.example"),
        // What is encoded already stays as it is, whatever is next to it.
        ("example.com/My App [2].ipa", "https://example.com/My%20App%20%5B2%5D.ipa"),
        ("https://example.com/My%20App%20[2].ipa", "https://example.com/My%20App%20%5B2%5D.ipa"),
        ("https://example.com/Über%20uns.ipa", "https://example.com/%C3%9Cber%20uns.ipa"),
        ("https://example.com/a.ipa?key=a%2Bb&c[]=1", "https://example.com/a.ipa?key=a%2Bb&c%5B%5D=1"),
        ("https://example.com?key=a%2Bb&c[]=1", "https://example.com?key=a%2Bb&c%5B%5D=1"),
        ("https://example.com/a%20[2].ipa#b", "https://example.com/a%20%5B2%5D.ipa#b"),
        ("https://example.com#a%20[2]", "https://example.com#a%20%5B2%5D"),
        ("https://example.com/100% my%20app.ipa", "https://example.com/100%25%20my%20app.ipa"),
        ("https://bücher.example/a%20[2].ipa", "https://xn--bcher-kva.example/a%20%5B2%5D.ipa"),
        ("signer://install?url=https://example.com/a%20[2].ipa", "https://example.com/a%20%5B2%5D.ipa"),
        ("https://github.com/a/b/blob/c/d%20[2].ipa", "https://raw.githubusercontent.com/a/b/c/d%20%5B2%5D.ipa"),
        // Two addresses, but only one that somebody asked for.
        ("https://example.com/My App?from=https://example.org", "https://example.com/My%20App?from=https://example.org"),
    ])
    func findsTheAddress(text: String, address: String) {
        #expect(WebAddress.url(from: text)?.absoluteString == address)
        // It is shown before it is used, and gets read again then.
        #expect(WebAddress.url(from: address)?.absoluteString == address)
    }

    @Test(arguments: [
        "", "   ", "repo", "https://", "ftp://example.com/a", "file:///etc/passwd", "altstore://source", "a b.c/d e",
        "https://example.com\nhttps://example.org", "altstore://source?url=javascript:alert(1)", "localhost/a",
        "https://example.com/a.ipa https://example.org/b.ipa", "example.com/a.ipa http://example.org", "Look: https://a.b/c",
        "<>", "https://exa mple.com/a",
    ])
    func refusesTheRest(text: String) {
        #expect(WebAddress.url(from: text) == nil)
    }

    @Test func tellsAppsByTheirNames() throws {
        for (address, isApp) in [("a.ipa", true), ("a.TIPA?b=c.json", true), ("ipa", false), ("a.json?b=c.ipa", false)] {
            #expect(try WebAddress.isApp(#require(URL(string: "https://example.com/" + address))) == isApp, "\(address)")
        }
    }
}
