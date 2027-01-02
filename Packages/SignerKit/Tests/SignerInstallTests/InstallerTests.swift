import Foundation
@testable import SignerInstall
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1)))
struct InstallerTests {
    /// Plays the part of iOS.
    private final class Phone: Sendable {
        struct State {
            var record: InstalledApps.Record?
            var progress: InstallProgress?
            var tags: Set<String> = []
            var notes: [String] = []
            var steps: [Installer.Step] = []
        }

        let state = Mutex(State())
        private let answer: @Sendable (Phone, URL) async -> Bool

        /// `answer` is what happens when the link is opened.
        init(_ record: InstalledApps.Record? = nil, answer: @escaping @Sendable (Phone, URL) async -> Bool) {
            self.answer = answer
            state.withLock { $0.record = record }
        }

        var steps: [Installer.Step] { state.withLock { $0.steps } }

        func installer(_ patience: Installer.Patience = .init(), manifest: Manifest.Problem? = nil) -> Installer {
            var patience = patience
            patience.betweenLooks = .milliseconds(5)
            return Installer(system: Installer.System(
                open: { url in await self.answer(self, url) },
                record: { _ in self.state.withLock { $0.record } },
                progress: { _ in self.state.withLock { $0.progress } },
                isInstalled: { tag in self.state.withLock { $0.tags.contains(tag) } },
                checkManifest: { _ throws(Manifest.Problem) in if let manifest { throw manifest } }
            ), patience: patience)
        }

        func note(_ step: Installer.Step) { state.withLock { $0.steps.append(step) } }

        func download(_ link: URL) async -> Data? {
            // The link names the manifest, and the manifest the app.
            let manifest = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "url" }?
                .value
            let ipa = manifest.flatMap { URLComponents(string: $0) }?.queryItems?.first { $0.name == "fetchurl" }?.value
            guard let url = ipa.flatMap({ URL(string: $0) }) else { return nil }
            return try? await URLSession(configuration: .ephemeral).data(from: url).0
        }
    }

    private static let item = InstallItem(bundleID: "a.b", name: "A & B", version: "1")
    private static let contents = Data((0 ..< 1_300_001).map { UInt8(truncatingIfNeeded: $0 &* 13) })

    private func run(_ installer: Installer, _ phone: Phone, by route: Installer.Route = .link) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "app.ipa")
        try Self.contents.write(to: file)
        try await installer.install(file, as: Self.item, tag: "tag", by: route) { text in
            phone.state.withLock { $0.notes.append(text) }
        } report: { phone.note($0) }
    }

    private static func record(_ path: String) -> InstalledApps.Record {
        var record = InstalledApps.Record()
        record.isInstalled = true
        record.path = path
        return record
    }

    /// What iOS says about other apps on a real device: that they are not there.
    private static let secrecy = { var record = InstalledApps.Record(); record.isInstalled = false; return record }()

    struct Ending: Sendable {
        var record: InstalledApps.Record?
        var progress: InstallProgress?
        var tags: Set<String> = []
    }

    /// Each of these is enough, and a copy in a new folder only counts once iOS is no longer at it.
    @Test(arguments: [
        Ending(record: secrecy, progress: .over(1)), Ending(record: secrecy, tags: ["tag"]),
        Ending(progress: .over(0.9), tags: ["tag"]), Ending(progress: .running(0.9), tags: ["tag"]),
        Ending(record: record("/new")),
    ])
    func installs(ending: Ending) async throws {
        let phone = Phone(Self.record("/old")) { phone, link in
            Task {
                phone.state.withLock { $0.progress = .running(0.1) }
                #expect(await phone.download(link) == Self.contents)
                phone.state.withLock { $0.progress = .running(0.7); $0.record = ending.record }
                try await Task.sleep(for: .milliseconds(60))
                #expect(!phone.steps.contains(.installed))
                phone.state.withLock { $0.progress = ending.progress; $0.tags = ending.tags }
            }
            return true
        }
        try await run(phone.installer(), phone)
        #expect(phone.steps.prefix(3) == [.preparing, .waiting(isLate: false), .sending(0)])
        #expect(phone.steps.suffix(2) == [.installing, .installed])
    }

    /// The old copy is still there, iOS says nothing, it ended too early or is stuck. None of that is a success.
    @Test(arguments: [
        Ending(record: record("/old")), Ending(), Ending(record: secrecy, progress: .over(0)),
        Ending(record: secrecy, progress: .over(0.95)), Ending(progress: .running(0.9)), Ending(progress: .running(1)),
    ])
    func neverClaimsWhatIOSDidNotSay(ending: Ending) async throws {
        let record = ending.record, progress = ending.progress
        let phone = Phone(record) { phone, link in
            Task {
                phone.state.withLock { $0.progress = progress == nil ? nil : .running(0.1) }
                _ = await phone.download(link)
                phone.state.withLock { $0.progress = progress }
            }
            return true
        }
        try await run(phone.installer(.init(
            forTheRest: .milliseconds(100), forASurprise: .milliseconds(50)
        )), phone)
        #expect(phone.steps.last == .unconfirmed)
        #expect(!phone.steps.contains(.installed))
        #expect(phone.state.withLock { $0.notes.last }?.contains("this copy isn't there") == true)
    }

    /// The same copy again, or an install by somebody else that was over before this one began.
    @Test func knowsOldNewsWhenItSeesThem() async throws {
        let phone = Phone { phone, link in
            Task { _ = await phone.download(link) }
            return true
        }
        phone.state.withLock { $0.tags = ["tag"]; $0.progress = .over(1) }
        try await run(phone.installer(.init(forTheRest: .milliseconds(100))), phone)
        #expect(phone.steps.last == .unconfirmed)
    }

    /// iOS takes its progress away at the end. What it said last is still in the one from before.
    @Test func remembersTheLastWord() {
        let watch = InstallWatch(), progress = Progress(totalUnitCount: 100)
        #expect(watch.look(nil) == nil)
        progress.completedUnitCount = 60
        #expect(watch.look(progress) == .running(0.6))
        progress.completedUnitCount = 100
        #expect(watch.look(nil) == .over(1) && watch.look(nil)?.isComplete == true)
        progress.completedUnitCount = 0
        #expect(watch.look(nil) == .over(0) && watch.look(nil)?.isComplete == false)
        #expect(InstallWatch().look(nil) == nil && InstallProgress.running(1).isComplete == false)
    }

    /// Something else may install the same app while nobody has accepted our prompt.
    @Test func noticesWhenNothingHappens() async throws {
        let phone = Phone { phone, _ in
            phone.state.withLock { $0.record = Self.record("/someone else's") }
            return true
        }
        // Far apart, because a busy computer can take its time.
        let patience = Installer.Patience(untilLate: .milliseconds(50), forAnAnswer: .seconds(2))
        await #expect(throws: Installer.Problem.noAnswer) { try await run(phone.installer(patience), phone) }
        #expect(phone.steps == [.preparing, .waiting(isLate: false), .waiting(isLate: true)])
    }

    @Test func goesThroughSafari() async throws {
        let phone = Phone { phone, page in
            Task {
                let html = try? await URLSession(configuration: .ephemeral).data(from: page).0
                #expect(html.map { String(decoding: $0, as: UTF8.self) }?.contains("itms-services://") == true)
                let link = page.appending(path: "app.ipa")
                _ = try? await URLSession(configuration: .ephemeral).data(from: link)
                phone.state.withLock { $0.record = Self.record("/new") }
            }
            return page.scheme == "http" && page.host() == "127.0.0.1"
        }
        try await run(phone.installer(), phone, by: .safari)
        #expect(phone.steps.last == .installed)
    }

    @Test func saysWhatWentWrong() async throws {
        let closed = Phone { _, _ in false }
        await #expect(throws: Installer.Problem.linkRefused) { try await run(closed.installer(), closed) }

        let manifest = Manifest.Problem.refused(status: 500)
        let unused = Phone { _, _ in Issue.record("nothing should be opened"); return true }
        await #expect(throws: Installer.Problem.manifest(manifest)) {
            try await run(unused.installer(manifest: manifest), unused)
        }
        let missing = URL(filePath: "/nonexistent.ipa")
        await #expect(throws: Installer.Problem.self) {
            try await unused.installer().install(missing, as: Self.item, by: .link) { _ in }
        }
    }

    @Test func stopsWhenAsked() async throws {
        let phone = Phone { _, _ in true }
        let task = Task { try await run(phone.installer(), phone) }
        while !phone.steps.contains(.waiting(isLate: false)) { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
