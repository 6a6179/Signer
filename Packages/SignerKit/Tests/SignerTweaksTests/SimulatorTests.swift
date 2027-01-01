import Foundation
@testable import SignerCore
import SignerTestSupport
@testable import SignerTweaks
import Testing

private let simulator = ProcessInfo.processInfo.environment["SIGNER_SIMULATOR"]?.split(separator: ":").map(String.init) ?? []

/// Puts a tweak and the launch fixes into an app for the simulator, which `make try-tweaks` then installs. That is as
/// close to a phone as it gets without one: the real UIKit and the real Objective-C runtime, but no check of signatures.
///
/// `SIGNER_SIMULATOR` has the app, the folder with our libraries, the package and the folder for the result, separated by
/// colons.
@Suite(.enabled(if: simulator.count == 4))
struct SimulatorTests {
    @Test func changesTheApp() async throws {
        let paths = simulator.map { URL(filePath: $0) }, output = paths[3]
        let app = output.appending(path: paths[0].lastPathComponent)
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: paths[0], to: app)

        let bundle = try AppBundle(folder: app), profile = try TestApp.profile(), folder = output.appending(path: "tweak")
        let tweak = try Tweak(paths[2], named: paths[2].lastPathComponent, into: folder)
        #expect(tweak.name == "Probe Tweak" && tweak.libraries == ["ProbeTweak.dylib"])

        // What Probe is signed with when it gets to the phone test. See scripts/build-phone-test.sh.
        let old: [String: PropertyList] = [
            "com.apple.developer.icloud-services": .array([.string("CloudKit")]),
            "com.apple.security.application-groups": .array([.string("group.cat.string.signer.probe")]),
            "keychain-access-groups": .array([.string("OLDTEAM123.cat.string.signer.shared")]),
        ]
        let plans = Dictionary(uniqueKeysWithValues: bundle.parts.filter(\.isProgram).map { part in
            (part.path, EntitlementPlan(
                requested: old, profile: profile, bundleID: part.bundleID, mainBundleID: bundle.main.bundleID
            ))
        })
        let edits = try TweakInjector(runtime: paths[1]).add([(tweak, folder)], fixing: plans, to: bundle)
        try await BundleSigner(signer: CodeSigner(), profile: profile).sign(
            AppBundle(folder: app),
            entitlements: [:],
            edits: edits
        )
        #expect(try await BundleCheck.problems(in: app, profile: profile).filter { !$0.contains("entitlements") } == [])
    }
}
