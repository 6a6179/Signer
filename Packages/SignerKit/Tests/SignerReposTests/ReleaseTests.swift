import CryptoKit
import Foundation
@testable import SignerRepos
import SignerTestSupport
import Testing

/// Every release brings a repo along that a script makes. If Signer could not read it, nobody would ever hear about that
/// release or any later one.
struct ReleaseTests {
    private static let project = (0 ..< 5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }

    private func makeRepo(version: String, tag: String) throws -> (text: String, ipa: Data) {
        try Programs.withFolder { folder in
            let app = folder.appending(path: "Payload/Signer.app")
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: [
                "CFBundleIdentifier": "cat.string.signer", "CFBundleShortVersionString": version,
                "CFBundleVersion": "12", "MinimumOSVersion": "26.0",
            ], format: .binary, options: 0).write(to: app.appending(path: "Info.plist"))
            let ipa = folder.appending(path: "Signer-\(version)-unsigned.ipa")
            _ = try Programs.run("/usr/bin/zip", ["-qr", ipa.path, "Payload"], in: folder)
            // What it writes down in the meantime goes into the folder of the test, and so does what it has to say about Xcode.
            let text = try Programs.run("/bin/bash", [
                "-c",
                "export TMPDIR=\"$2\"; scripts/make-repo.sh \"$0\" \"$1\" 2> \"$2/errors\" || { cat \"$2/errors\"; exit 1; }",
                ipa.path, tag, folder.path,
            ], in: Self.project)
            return try (text, Data(contentsOf: ipa))
        }
    }

    @Test func canBeReadBySigner() throws {
        let (text, ipa) = try makeRepo(version: "1.0", tag: "v1.0")
        let repo = try RepoReader.repo(from: Data(text.utf8), at: #require(URL(string: "https://example.com/repo.json")))
        #expect(repo.name == "Signer" && repo.skipped == 0 && repo.apps.count == 1)
        let app = try #require(repo.apps.first), version = try #require(app.versions.first)
        #expect(app.bundleID == "cat.string.signer" && app.versions.count == 1)
        #expect(version.version == "1.0" && version.build == "12" && version.minimumOS == "26.0")
        #expect(version.size == Int64(ipa.count))
        #expect(version.sha256 == SHA256.hash(data: ipa).map { String(format: "%02x", $0) }.joined())
        #expect(version.url.absoluteString
            == "https://github.com/6a6179/Signer/releases/download/v1.0/Signer-1.0-unsigned.ipa")
        #expect(version.date.map { abs($0.timeIntervalSinceNow) < 60 } == true)
        // The notes are for a web page, and get shown as they are.
        #expect(version.notes?.hasPrefix("The first version.") == true && version.notes?.contains("\n• ") == true)
        #expect(version.notes?.contains(/[`*]/) == false)
    }

    /// The two go different ways into a release. If they did not match, everybody would be told to update forever.
    @Test func refusesAnotherVersion() {
        #expect { try makeRepo(version: "0.9", tag: "v1.0") } throws: { String(describing: $0).contains("version 0.9") }
    }
}
