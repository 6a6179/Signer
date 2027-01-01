import Foundation
@testable import SignerInstall
import Testing

struct InstallLinkTests {
    static let ipa = URL(string: "http://127.0.0.1:50123/0a1b2c/app.ipa")!

    /// What the system does with the link: take the address out of it, then read the values out of that address.
    static func unwrap(_ link: InstallLink) throws -> [String: String] {
        let outer = try #require(URLComponents(url: link.installURL, resolvingAgainstBaseURL: false))
        #expect(outer.scheme == "itms-services")
        let items = try #require(outer.queryItems)
        #expect(items.map(\.name) == ["action", "url"])
        #expect(items[0].value == "download-manifest")
        let manifest = try #require(items[1].value)
        #expect(manifest == link.manifestURL.absoluteString)
        let inner = try #require(URLComponents(string: manifest)?.queryItems)
        return Dictionary(uniqueKeysWithValues: inner.map { ($0.name, $0.value ?? "") })
    }

    @Test(arguments: [
        "Probe", "Salt & Straw", "C++ Shell", "50% Off", "a=b&fetchurl=http://evil.example/x.ipa", "Who? #1",
        "Quote \" and ' here", "日本語アプリ", "Party 🎉👩‍👩‍👧", "back\\slash / slash", "new\nline", "",
    ])
    func everyNameSurvives(name: String) throws {
        let item = InstallItem(bundleID: "cat.string.probe", name: name, version: "1.2 (beta+3)")
        let values = try Self.unwrap(InstallLink(item: item, ipaURL: Self.ipa))
        #expect(values == [
            "bundleid": "cat.string.probe", "name": name, "version": "1.2 (beta+3)",
            "fetchurl": Self.ipa.absoluteString,
        ])
    }

    @Test(arguments: [
        "http://example.com/genPlist",
        "https://example.com/x?a=b",
        "https://example.com/x#y",
        "ftp://a/b",
    ])
    func refusesUnusableServices(address: String) throws {
        let service = try #require(URL(string: address))
        #expect(throws: InstallLink.LinkError.unusableManifestService) {
            try InstallLink(
                item: InstallItem(bundleID: "a.b", name: "A", version: "1"), ipaURL: Self.ipa, manifestService: service,
            )
        }
    }
}

struct ManifestTests {
    let link = try! InstallLink(
        item: InstallItem(bundleID: "a.b", name: "Salt & Straw", version: "1.0"), ipaURL: InstallLinkTests.ipa,
    )

    func manifest(
        url: String = InstallLinkTests.ipa.absoluteString, id: String = "a.b", version: String = "1.0",
        title: String = "Salt & Straw", copies: Int = 1,
    ) throws -> Data {
        let item: [String: Any] = [
            "assets": [["kind": "software-package", "url": url]],
            "metadata": ["bundle-identifier": id, "bundle-version": version, "kind": "software", "title": title],
        ]
        return try PropertyListSerialization.data(
            fromPropertyList: ["items": Array(repeating: item, count: copies)], format: .xml, options: 0,
        )
    }

    @Test func acceptsTheRightManifest() throws {
        try Manifest.validate(manifest(), for: link)
    }

    @Test func refusesEverythingElse() throws {
        let wrong = try [
            manifest(url: "http://127.0.0.1:1/other.ipa"), manifest(id: "a.c"), manifest(version: "2.0"),
            manifest(title: "Salt "), manifest(copies: 2), manifest(copies: 0), Data(), Data("<html>".utf8),
        ]
        for data in wrong {
            #expect(throws: Manifest.Problem.self) { try Manifest.validate(data, for: link) }
        }
    }

    /// Talks to the real service, so it only runs when asked to: SIGNER_LIVE=1 swift test --filter liveService
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SIGNER_LIVE"] == "1"))
    func liveService() async throws {
        for name in ["Example", "Salt & Straw <3 \"50%\" + 🎉"] {
            let item = InstallItem(bundleID: "com.example.test", name: name, version: "1.0")
            try await Manifest.check(InstallLink(item: item, ipaURL: InstallLinkTests.ipa))
        }
    }
}
