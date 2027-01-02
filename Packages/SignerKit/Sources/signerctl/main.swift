import Foundation
import SignerCore
import SignerPipeline
import SignerRepos
import SignerTweaks

// The engine of the app on a Mac, for trying it on real files.
//
//   signerctl inspect App.ipa
//   signerctl sign App.ipa --p12 me.p12 --profile me.mobileprovision --output Signed.ipa [--bundle-id …] [--name …]
//                  [--runtime folder [--tweaks one.deb,two.dylib]]
//   signerctl repo example.com/repo.json
//
// The password of the .p12 is read from SIGNER_PASSWORD, because the arguments of a program are visible to others.
// `--runtime` is the folder with Hooks.dylib and Compat.dylib. With it, an app also gets the launch fixes it needs.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

var arguments = CommandLine.arguments.dropFirst()
let command = arguments.popFirst()
guard let command, let path = arguments.popFirst() else { fail("usage: signerctl inspect|sign|repo …") }

var options: [String: String] = [:]
while let name = arguments.popFirst() {
    guard name.hasPrefix("--"), let value = arguments.popFirst() else { fail("\(name) needs a value") }
    options[String(name.dropFirst(2))] = value
}
@MainActor func file(_ option: String) -> Data {
    guard let path = options[option] else { fail("--\(option) is missing") }
    guard let data = try? Data(contentsOf: URL(filePath: path)) else { fail("cannot read \(path)") }
    return data
}

do {
    let ipa = URL(filePath: path)
    switch command {
    case "inspect":
        let summary = try await AppSummary(ipa: ipa, workspace: FileManager.default.temporaryDirectory)
        print("\(summary.name) \(summary.version) (\(summary.build)), iOS \(summary.minimumOS ?? "?") or later")
        if summary.isEncrypted { print("encrypted by the App Store, cannot be signed") }
        if let obstacle = summary.obstacle { print("cannot run on an iPhone: \(obstacle.rawValue)") }
        for part in summary.parts {
            print("\n\(part.path.isEmpty ? "app" : part.path): \(part.bundleID)")
            guard let entitlements = part.entitlements else { print("  not signed"); continue }
            for key in entitlements.keys.sorted() { print("  \(key)") }
        }
    case "sign":
        guard let output = options["output"].map({ URL(filePath: $0) }) else { fail("--output is missing") }
        let identity = try SigningIdentity(
            p12: file("p12"), password: ProcessInfo.processInfo.environment["SIGNER_PASSWORD"] ?? ""
        )
        let work = FileManager.default.temporaryDirectory.appending(path: "signerctl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let additions = try options["runtime"].map { runtime in
            try SigningJob.Additions(
                runtime: URL(filePath: runtime), tweaks: (options["tweaks"] ?? "").split(separator: ",").map { path in
                    let file = URL(filePath: String(path)), folder = work.appending(path: UUID().uuidString)
                    return try (Tweak(file, named: file.lastPathComponent, into: folder), folder)
                }
            )
        }
        let profile = try ProvisioningProfile(file: file("profile"))
        let summary = try await AppSummary(ipa: ipa, workspace: FileManager.default.temporaryDirectory)
        let job = SigningJob(
            ipa: ipa, changes: AppChanges(bundleID: options["bundle-id"], name: options["name"]).fitting(profile, summary),
            identity: identity, profile: profile, additions: additions
        )
        let result = try await job.run(in: FileManager.default.temporaryDirectory)
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: result.ipa, to: output)
        print("signed \(result.bundleID) \(result.version)")
        for (path, plan) in result.plans.sorted(by: { $0.key < $1.key }) where !plan.lost.isEmpty {
            print("\(path.isEmpty ? "app" : path) loses: \(plan.lost.joined(separator: ", "))")
        }
    case "repo":
        // The address of one, or a file that was downloaded before.
        let repo: Repo
        if let file = try? Data(contentsOf: ipa) {
            repo = try await RepoFetcher.read(file, from: ipa)
        } else {
            guard let address = WebAddress.url(from: path), let answer = try await RepoFetcher().fetch(address) else {
                fail("\(path) is not an address")
            }
            repo = answer.repo
        }
        let versions = repo.apps.reduce(0) { $0 + $1.versions.count }
        print("\(repo.name): \(repo.apps.count) apps, \(versions) versions, \(repo.skipped) entries skipped")
        for app in repo.apps.prefix(options["show"].flatMap { Int($0) } ?? 5) {
            let version = app.latest(for: ProcessInfo.processInfo.operatingSystemVersion) ?? app.versions[0]
            let size = version.size.map { $0.formatted(.byteCount(style: .file)) } ?? "unknown size"
            let date = version.date.map { $0.formatted(.iso8601.year().month().day()) } ?? "no date"
            print("  \(app.name) (\(app.bundleID)) \(version.title), \(date), \(size)"
                + (version.sha256 == nil ? "" : ", with a checksum") + ", \(app.versions.count) versions")
        }
    default:
        fail("unknown command \(command)")
    }
} catch {
    fail(String(describing: error))
}
