import Foundation
import SignerArchive
import SignerCore
import SignerTestSupport
import Testing

private let samples = ProcessInfo.processInfo.environment["SIGNER_SAMPLES"]

/// Not a test, but the one place where made-up certificates come from. It writes files for trying the app in the
/// simulator. The password is `test`.
///
///   SIGNER_SAMPLES=~/Desktop/samples swift test --package-path Packages/SignerKit --filter SampleTests
@Suite(.enabled(if: samples != nil))
struct SampleTests {
    @Test func writesSamples() async throws {
        let folder = try URL(filePath: #require(samples), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ name: String, _ data: Data) throws { try data.write(to: folder.appending(path: name)) }

        let identity = try TestIdentity.shared.get()
        try write("Sample.p12", identity.file(password: "test"))
        try write("Any app.mobileprovision", TestApp.profile().file)
        try write("One app.mobileprovision", TestApp.profile(["application-identifier": "TEAM123456.com.mine"]).file)
        try write("Stranger.mobileprovision", Encoder.message(Encoder.profile()))

        let app = folder.appending(path: "Sample.app")
        try TestApp.make(in: app, entitlements: [
            "application-identifier": .string("OLDTEAM123.com.old.app"), "aps-environment": .string("production"),
            "com.apple.developer.icloud-services": .array([.string("CloudKit")]),
            "com.apple.security.application-groups": .array([.string("group.old")]),
            "keychain-access-groups": .array([.string("OLDTEAM123.shared")]),
        ])
        try? FileManager.default.removeItem(at: folder.appending(path: "Sample.ipa"))
        try await IPAArchive.pack(app, into: folder.appending(path: "Sample.ipa"))
        try Programs.write(.simulatorProgram, to: app.appending(path: "App"))
        try? FileManager.default.removeItem(at: folder.appending(path: "Simulator build.ipa"))
        try await IPAArchive.pack(app, into: folder.appending(path: "Simulator build.ipa"))
        try FileManager.default.removeItem(at: app)
    }
}
