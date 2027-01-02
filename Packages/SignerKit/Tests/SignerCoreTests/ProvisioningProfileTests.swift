import Foundation
@testable import SignerCore
import SignerTestSupport
import Testing

struct ProvisioningProfileTests {
    @Test func readsAProfile() throws {
        let file = try Encoder.message(Encoder.profile())
        let profile = try ProvisioningProfile(file: file)
        #expect(profile.name == "Test profile")
        #expect(profile.teamID == "TEAM123456")
        #expect(profile.expires == Date(timeIntervalSince1970: 1_900_000_000))
        #expect(profile.devices == ["device-1", "device-2"])
        #expect(profile.certificates == [Data([1, 2, 3])])
        #expect(profile.entitlements["get-task-allow"] == .boolean(true))
        #expect(profile.kind == .development)
        #expect(profile.file == file)
    }

    @Test func readsOpenEndedEncodings() throws {
        let contents = try Encoder.profile()
        let pieces: (Data) -> Data = { data in
            let middle = data.count / 2
            return Encoder.openEnded(
                0x24, Encoder.element(0x04, data.prefix(middle)) + Encoder.element(0x04, data.dropFirst(middle)),
            )
        }
        let file = Encoder.message(contents, octets: pieces, wrap: Encoder.openEnded)
        #expect(try ProvisioningProfile(file: file).name == "Test profile")
    }

    /// With a profile that leaves out the device Signer is on, its next version could never be installed.
    @Test func knowsWhichOneIsGoodForTheSameDevices() throws {
        func profile(_ devices: [String]?) throws -> ProvisioningProfile {
            try ProvisioningProfile(file: Encoder.message(Encoder.profile(["ProvisionedDevices": devices])))
        }
        let current = try profile(["a", "b"]), everyone = try profile(nil)
        #expect(current.reaches(devicesOf: current) && everyone.reaches(devicesOf: current))
        #expect(try profile(["c", "b", "a"]).reaches(devicesOf: current))
        #expect(try !profile(["a", "c"]).reaches(devicesOf: current) && !profile([]).reaches(devicesOf: current))
        #expect(!current.reaches(devicesOf: everyone) && everyone.reaches(devicesOf: everyone))
    }

    /// Signer must not need Developer Mode all of a sudden, only because its next version got signed with another one.
    @Test func knowsWhichOneAsksForMore() throws {
        func profile(_ changes: [String: Any?]) throws -> ProvisioningProfile {
            try ProvisioningProfile(file: Encoder.message(Encoder.profile(changes)))
        }
        let distribution: [String: Any] = ["application-identifier": "TEAM123456.a.b", "get-task-allow": false]
        let development = try profile([:]), adHoc = try profile(["Entitlements": distribution])
        let enterprise = try profile([
            "Entitlements": distribution, "ProvisionedDevices": nil, "ProvisionsAllDevices": true,
        ])
        #expect(development.asksForMore(than: adHoc) && development.asksForMore(than: enterprise))
        #expect(enterprise.asksForMore(than: adHoc) && enterprise.asksForMore(than: development))
        for other in [development, adHoc, enterprise] {
            #expect(!adHoc.asksForMore(than: other) && !other.asksForMore(than: other))
        }
    }

    @Test func tellsTheKindsApart() throws {
        func kind(_ changes: [String: Any?]) throws -> ProvisioningProfile.Kind {
            try ProvisioningProfile(file: Encoder.message(Encoder.profile(changes))).kind
        }
        let distribution: [String: Any] = ["application-identifier": "TEAM123456.a.b", "get-task-allow": false]
        #expect(try kind([:]) == .development)
        #expect(try kind(["Entitlements": distribution]) == .adHoc)
        #expect(try kind(["Entitlements": distribution, "ProvisionedDevices": nil]) == .appStore)
        #expect(try kind([
            "Entitlements": distribution, "ProvisionedDevices": nil, "ProvisionsAllDevices": true,
        ]) == .enterprise)
    }

    @Test(arguments: [
        ("TEAM123456.*", "com.example.app", true),
        ("TEAM123456.com.example.*", "com.example.app", true),
        ("TEAM123456.com.example.*", "com.example.", false),
        ("TEAM123456.com.example.*", "com.examples.app", false),
        ("TEAM123456.com.example.app", "com.example.app", true),
        ("TEAM123456.com.example.app", "com.example.app.widget", false),
        ("TEAM123456.com.example.app", "com.example.App", false),
    ])
    func coversTheRightApps(identifier: String, bundleID: String, covered: Bool) throws {
        let entitlements: [String: Any] = ["application-identifier": identifier]
        let profile = try ProvisioningProfile(file: Encoder.message(Encoder.profile(["Entitlements": entitlements])))
        #expect(profile.covers(bundleID) == covered)
        #expect(profile.signs(bundleID) == (covered || !identifier.hasSuffix("*")))
    }

    @Test func refusesWhatIsNotAProfile() throws {
        let good = try Encoder.message(Encoder.profile())
        for file in [
            Data(),
            Data("hello".utf8),
            good.prefix(100),
            good.prefix(good.count - 40),
            Encoder.message(Data()),
        ] {
            #expect(throws: ProvisioningProfile.Problem.notAProfile) { try ProvisioningProfile(file: file) }
        }
        for key in ["UUID", "TeamIdentifier", "ExpirationDate", "Entitlements"] {
            let file = try Encoder.message(Encoder.profile([key: nil]))
            #expect(throws: ProvisioningProfile.Problem.missing(key)) { try ProvisioningProfile(file: file) }
        }
    }

    /// Certificates come from strangers. The names get shown, so they are cut, and those that count for something have to
    /// be as short as Apple's.
    @Test func keepsNamesShort() throws {
        let long = "a" + String(repeating: "\u{301}", count: 100_000)
        let profile = try ProvisioningProfile(file: Encoder.message(Encoder.profile(["Name": long, "TeamName": long])))
        #expect(profile.name.unicodeScalars.count == 300 && profile.teamName?.unicodeScalars.count == 300)
        for (key, value) in [
            ("UUID", long), ("TeamIdentifier", [long]), ("ApplicationIdentifierPrefix", [long]),
            ("Entitlements", ["application-identifier": long]),
        ] as [(String, Any)] {
            #expect(throws: ProvisioningProfile.Problem.notAProfile) {
                try ProvisioningProfile(file: Encoder.message(Encoder.profile([key: value])))
            }
        }
    }

    /// Whatever the bytes are, reading them ends with an answer and not with a crash.
    @Test func survivesDamage() throws {
        let good = try [UInt8](Encoder.message(Encoder.profile()))
        for position in 0 ..< 90 {
            for value in [0x00, 0x04, 0x24, 0x30, 0x7F, 0x80, 0x84, 0xA0, 0xFF] as [UInt8] {
                var bytes = good
                bytes[position] = value
                _ = try? ProvisioningProfile(file: Data(bytes))
            }
        }
    }
}

struct PropertyListTests {
    @Test func keepsBooleansAndNumbersApart() throws {
        let source: [String: Any] = [
            "yes": true, "one": 1, "half": 0.5, "list": ["a", false] as [Any], "data": Data([1]),
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: source, format: .binary, options: 0)
        let expected = PropertyList.dictionary([
            "yes": .boolean(true), "one": .integer(1), "half": .real(0.5),
            "list": .array([.string("a"), .boolean(false)]), "data": .data(Data([1])),
        ])
        #expect(PropertyList(contents: data) == expected)
        #expect(PropertyList(expected.foundationValue) == expected)
    }

    @Test func knowsItsSize() {
        // Two bytes make up the accent, which is no character of its own.
        let list = PropertyList.array([.string("e\u{301}"), .data(Data(count: 7)), .boolean(true)])
        #expect(list.size == 10 + 13 + 17 + 10 && PropertyList.dictionary(["key": list, "a": .integer(1)])
            .size == 10 + 53 + 11)
    }

    /// Ten times the same list, in which there is ten times the same list, and so on. That takes a few bytes to write
    /// down, and all of the memory there is to write out.
    @Test func refusesToGrowWithoutEnd() throws {
        // A little too much. Should this get through, the rest must not even be tried.
        let refused = PropertyList(Array(repeating: Array(repeating: 0, count: 1000), count: 600)) == nil
        try #require(refused)

        let levels = 12
        var file = Data("bplist00".utf8), places: [UInt8] = []
        for level in 0 ... levels {
            places.append(UInt8(file.count))
            file += level < levels ? Data([0xAA]) + Data(repeating: UInt8(level + 1), count: 10) : Data([0x09])
        }
        func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt64(value).bigEndian) { Data($0) } }
        file += Data(places) + Data(count: 6) + Data([1, 1]) + number(places.count) + number(0) + number(file.count)
        #expect((try? PropertyListSerialization.propertyList(from: file, format: nil)) != nil)
        #expect(PropertyList(contents: file) == nil)

        // The same with one large piece that is mentioned many times.
        let piece = Data(count: 1 << 20)
        #expect(PropertyList(Array(repeating: piece, count: 50)) != nil)
        #expect(PropertyList(Array(repeating: piece, count: 70)) == nil)
        let text = String(repeating: "t", count: 1 << 20)
        #expect(PropertyList(Array(repeating: text, count: 50)) != nil)
        #expect(PropertyList(Array(repeating: text, count: 70)) == nil)
        let long = [String(repeating: "k", count: 1 << 20): 1]
        #expect(PropertyList(Array(repeating: long, count: 50)) != nil)
        #expect(PropertyList(Array(repeating: long, count: 70)) == nil)
        // Nothing that anybody would really have is that large.
        #expect(PropertyList(Dictionary(uniqueKeysWithValues: (0 ..< 100_000).map { ("\($0)", ["value": $0]) })) != nil)
    }

    /// The system reads up to 512 lists in each other. Going through those takes more of the stack than there may be.
    @Test func refusesDeepNesting() {
        func nested(_ levels: Int) -> Data {
            Data(("<plist>" + String(repeating: "<array>", count: levels) + "<true/>"
                    + String(repeating: "</array>", count: levels) + "</plist>").utf8)
        }
        #expect(PropertyList(contents: nested(99)) != nil)
        #expect(PropertyList(contents: nested(100)) == nil && PropertyList(contents: nested(500)) == nil)
    }

    /// Reading a file takes many times the memory of its size.
    @Test func readsNoLargeFiles() throws {
        try Programs.withFolder { folder in
            let file = folder.appending(path: "Info.plist"), start = "<plist><array><string>", end = "</string></array></plist>"
            try Data((start + "a" + end).utf8).write(to: file)
            #expect(PropertyList(contentsOf: file) == .array([.string("a")]))
            try Data((start + String(repeating: "a", count: 8 << 20) + end).utf8).write(to: file)
            #expect(PropertyList(contentsOf: file) == nil)
            #expect(PropertyList(contentsOf: folder) == nil)
            #expect(PropertyList(contentsOf: folder.appending(path: "missing")) == nil)
        }
    }
}
