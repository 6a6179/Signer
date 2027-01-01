import Darwin
import Foundation
import SignerArchive
@testable import SignerCore
import SignerMachO
import SignerPipeline
import SignerTestSupport
import SignerTweaks
import Synchronization
import Testing

private func paths(_ name: String) -> [String] {
    (ProcessInfo.processInfo.environment[name] ?? "").split(separator: ":").map(String.init)
}

private let realApps = paths("SIGNER_IPAS")

/// Real apps have more surprises in them than made-up ones. They cannot be part of the project, so this only runs on
/// request, with the paths of some IPAs separated by colons:
///
///   SIGNER_IPAS="One.ipa:Two.ipa" swift test --package-path Packages/SignerKit --filter RealAppTests
///
/// With `SIGNER_RUNTIME`, the folder that has Hooks.dylib and Compat.dylib, they get the launch fixes as well, and with
/// `SIGNER_TWEAKS` those tweaks. The IPAs are only read. What comes out is signed by a made-up developer and thrown away.
@Suite(.enabled(if: !realApps.isEmpty))
struct RealAppTests {
    @Test(arguments: realApps)
    func getsSigned(path: String) async throws {
        try await inFolder { folder in
            let ipa = URL(filePath: path)
            do {
                for (part, plan) in try await sign(ipa, in: folder).plans.sorted(by: { $0.key < $1.key }) {
                    print("REAL   \(part.isEmpty ? "app" : part) loses \(plan.lost)")
                }
            } catch let SigningJob.Problem.cannotRun(obstacle) {
                print("REAL \(ipa.lastPathComponent): cannot run, \(obstacle)")
            }
        }
    }

    /// Without a developer, so that there is nothing left for Apple's tool to complain about but our mistakes.
    @Test(arguments: realApps)
    func satisfiesApplesTool(path: String) async throws {
        try await inFolder { folder in
            var app = try await AppBundle(folder: IPAArchive.unpack(URL(filePath: path), into: folder))
            var edits: [String: BundleSigner.Edit] = [:]
            if let additions = try Self.additions(in: folder) {
                let plans = try Dictionary(uniqueKeysWithValues: app.parts.filter(\.isProgram).map { part in
                    try (part.path, EntitlementPlan(
                        requested: part.entitlements, profile: TestApp.profile(), bundleID: part.bundleID,
                        mainBundleID: app.main.bundleID
                    ))
                })
                edits = try TweakInjector(runtime: additions.runtime).add(additions.tweaks, fixing: plans, to: app)
                app = try AppBundle(folder: app.folder)
                print("REAL \(app.main.name): changed \(edits.keys.sorted())")
            }
            try await BundleSigner(signer: CodeSigner(), profile: TestApp.profile())
                .sign(app, entitlements: [:], edits: edits)
            for part in app.parts {
                // It only reads, which was checked by comparing the files before and after.
                let output = try Programs.run("/usr/bin/codesign", ["--verify", "--strict", "-vvv", part.folder.path])
                print("REAL \(app.main.name)/\(part.path): \(output.split(separator: "\n").last ?? "fine")")
                for name in part.looseCode {
                    try Programs.run(
                        "/usr/bin/codesign", ["--verify", "--strict", part.folder.appending(path: name).path]
                    )
                }
            }
        }
    }

    static func additions(in folder: URL) throws -> SigningJob.Additions? {
        guard let runtime = paths("SIGNER_RUNTIME").first else { return nil }
        return try SigningJob.Additions(runtime: URL(filePath: runtime), tweaks: paths("SIGNER_TWEAKS").map { path in
            let file = URL(filePath: path), target = folder.appending(path: "tweak-\(UUID().uuidString)")
            return try (Tweak(file, named: file.lastPathComponent, into: target), target)
        })
    }

    @discardableResult
    func sign(_ ipa: URL, in folder: URL) async throws -> SigningJob.Result {
        let clock = ContinuousClock(), start = clock.now, stages = Mutex<[(SigningJob.Stage, ContinuousClock.Instant)]>([])
        let result = try await SigningJob(
            ipa: ipa, changes: AppChanges(bundleID: "me.test.real"), identity: TestIdentity.identity(),
            profile: TestApp.profile(), additions: Self.additions(in: folder)
        ).run(in: folder) { step in
            stages.withLock { if $0.last?.0 != step.stage { $0.append((step.stage, clock.now)) } }
        }
        func seconds(_ time: Duration) -> String {
            time.formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 1)))
        }
        print("REAL \(ipa.lastPathComponent): \(seconds(clock.now - start)), at most \(peakMemory() >> 20) MB of memory")
        let starts = stages.withLock { $0 }
        for (index, (stage, start)) in starts.enumerated() {
            print("REAL   \(stage) \(seconds((index + 1 < starts.count ? starts[index + 1].1 : clock.now) - start))")
        }
        return result
    }

    private func inFolder(_ work: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await work(folder.resolvingSymlinksInPath())
    }

    private func peakMemory() -> Int64 {
        var info = rusage_info_v4()
        return withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) == 0
            } ? Int64(pointer.pointee.ri_lifetime_max_phys_footprint) : -1
        }
    }
}

private let gigabytes = ProcessInfo.processInfo.environment["SIGNER_GIGABYTES"].flatMap { Int($0) } ?? 0

/// How long a huge app takes and how much memory. Phones have little to spare, and iOS ends whoever takes too much.
/// Only on request, and only worth something in a release build:
///
///   SIGNER_GIGABYTES=3 swift test -c release -Xswiftc -enable-testing --package-path Packages/SignerKit --filter HugeAppTests
@Suite(.enabled(if: gigabytes > 0))
struct HugeAppTests {
    @Test func staysSmall() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }

        let app = folder.appending(path: "App.app")
        try TestApp.make(in: app)
        // Half of it cannot be made smaller, like videos. The other half can, like most of what is in games.
        var generator = SystemRandomNumberGenerator()
        let noise = Data((0 ..< 1 << 20).map { _ in UInt8.random(in: 0 ... 255, using: &generator) })
        let text = Data((0 ..< 1 << 20).map { UInt8(truncatingIfNeeded: ($0 * $0) >> 11 & 0x3F) })
        for part in 0 ..< gigabytes * 2 {
            let file = app.appending(path: "part\(part).bin")
            files.createFile(atPath: file.path, contents: nil)
            let output = try FileHandle(forWritingTo: file)
            for index in 0 ..< 512 {
                var piece = part.isMultiple(of: 2) ? noise : text
                piece[0] = UInt8(truncatingIfNeeded: index)
                try output.write(contentsOf: piece)
            }
            try output.close()
        }
        // And very many small ones.
        for index in 0 ..< 20000 {
            let directory = app.appending(path: "small/\(index % 100)")
            if index < 100 { try files.createDirectory(at: directory, withIntermediateDirectories: true) }
            try noise.prefix(500 + index % 4000).write(to: directory.appending(path: "\(index)"))
        }
        let ipa = folder.appending(path: "Huge.ipa")
        try await IPAArchive.pack(app, into: ipa)
        try files.removeItem(at: app)
        try await RealAppTests().sign(ipa, in: folder)
    }
}
