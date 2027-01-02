import Foundation
import Security
import SignerArchive
@testable import SignerCore
@testable import SignerLibrary
import SignerPipeline
import SignerRepos
import SignerTestSupport
import SignerTweaks
import Synchronization
import Testing

private final class Folder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func callAsFunction(_ path: String) -> URL { url.appending(path: path) }

    func names(_ path: String = "") throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.appending(path: path).path).sorted()
    }
}

struct RecordFolderTests {
    private struct Note: Codable, Sendable, Identifiable, Equatable {
        var id = UUID()
        var text: String
    }

    @Test func keepsRecords() throws {
        let folder = try Folder(), store = try RecordFolder<Note>(folder("notes"))
        var first = Note(text: "one")
        let second = Note(text: "two")
        try store.add(first) { try Data("file".utf8).write(to: $0.appending(path: "file")) }
        try store.add(second)
        first.text = "changed"
        try store.save(first)

        let loaded = try RecordFolder<Note>(folder("notes")).load()
        #expect(Set(loaded.records.map(\.text)) == ["changed", "two"])
        #expect(loaded.unreadable == 0)
        #expect(try Data(contentsOf: store.file("file", of: first.id)) == Data("file".utf8))

        try store.remove(first.id)
        #expect(store.load().records == [second])
        #expect(try folder.names("notes") == [second.id.uuidString])
        // A folder that iOS leaves out of backups.
        #expect(try folder("notes").resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func replacesFilesInOneStep() throws {
        let folder = try Folder(), store = try RecordFolder<Note>(folder("notes"))
        var note = Note(text: "one")
        try store.add(note) { new in
            for name in ["file", "extra", "keep"] { try Data(name.utf8).write(to: new.appending(path: name)) }
        }
        let before = try folder.names("notes/\(note.id)")

        note.text = "two"
        #expect(throws: CocoaError.self) {
            try store.replace(note) { new, _ in
                try Data("new".utf8).write(to: new.appending(path: "file"))
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        #expect(store.load().records.map(\.text) == ["one"])
        #expect(try folder.names("notes/\(note.id)") == before && folder.names("notes").count == 1)

        try store.replace(note) { new, old in
            try Data("new".utf8).write(to: new.appending(path: "file"))
            try FileManager.default.copyItem(at: old.appending(path: "keep"), to: new.appending(path: "keep"))
        }
        #expect(store.load().records == [note])
        #expect(try folder.names("notes/\(note.id)") == ["file", "keep", "record.json"])
        #expect(try Data(contentsOf: store.file("file", of: note.id)) == Data("new".utf8))
        #expect(try folder.names("notes").count == 1)
        // There has to be one to replace.
        #expect(throws: POSIXError.self) { try store.replace(Note(text: "other")) { _, _ in } }
        #expect(try folder.names("notes").count == 1)
    }

    @Test func countsEverythingInARecord() throws {
        let folder = try Folder(), store = try RecordFolder<Note>(folder("notes")), note = Note(text: "one")
        try Data(count: 5000).write(to: folder("outside"))
        try store.add(note) { new in
            try Data(count: 1000).write(to: new.appending(path: "file"))
            try FileManager.default.createDirectory(at: new.appending(path: "Tweaks/a"), withIntermediateDirectories: true)
            try Data(count: 500).write(to: new.appending(path: "Tweaks/a/library"))
            try FileManager.default.createSymbolicLink(
                at: new.appending(path: "link"), withDestinationURL: folder("outside")
            )
        }
        let own = try Data(contentsOf: store.file("record.json", of: note.id)).count
        #expect(store.size(of: note.id) == Int64(1500 + own))
        #expect(store.size(of: UUID()) == 0)
    }

    /// The app can end at any moment. If there were one without a record, it could end in that one.
    @Test func alwaysHasARecord() throws {
        let folder = try Folder(), store = try RecordFolder<Note>(folder("notes")), note = Note(text: "one")
        try store.add(note)
        let path = store.file("record.json", of: note.id).path
        let isDone = Mutex(false), misses = Mutex(0), looks = Mutex(0), ended = DispatchSemaphore(value: 0)
        // A thread of its own, because a busy computer lets everything else wait.
        Thread.detachNewThread {
            while !isDone.withLock({ $0 }) {
                // Once can also mean that the old folder was deleted while the system was on its way into it.
                if access(path, F_OK) != 0, access(path, F_OK) != 0 { misses.withLock { $0 += 1 } }
                looks.withLock { $0 += 1 }
            }
            ended.signal()
        }
        var count = 0
        while count < 100 || looks.withLock({ $0 }) < 5000 {
            try store.replace(note) { _, _ in }
            count += 1
        }
        isDone.withLock { $0 = true }
        ended.wait()
        #expect(misses.withLock { $0 } == 0)
    }

    /// Another signer once lost everything somebody had because a single file could not be read.
    @Test func neverDeletesWhatItCannotRead() throws {
        let folder = try Folder(), store = try RecordFolder<Note>(folder("notes"))
        let good = Note(text: "good"), broken = Note(text: "broken")
        try store.add(good)
        try store.add(broken)
        try Data("{".utf8).write(to: store.file("record.json", of: broken.id))
        let loaded = store.load()
        #expect(loaded.records == [good])
        #expect(loaded.unreadable == 1)
        #expect(try folder.names("notes").count == 2)
    }

    @Test func leavesNothingHalfDone() throws {
        let folder = try Folder(), store = try RecordFolder<Note>(folder("notes"))
        #expect(throws: CocoaError.self) {
            try store.add(Note(text: "x")) { folder in
                try Data(count: 10).write(to: folder.appending(path: "a"))
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        #expect(try folder.names("notes").isEmpty)
        // As if the app had ended in the middle.
        try FileManager.default.createDirectory(at: folder("notes/.unfinished-1"), withIntermediateDirectories: true)
        #expect(store.load().records.isEmpty)
        #expect(try folder.names("notes").isEmpty)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct LibraryAppTests {
    @Test func takesAnAppIn() async throws {
        let folder = try Folder()
        try TestApp.make(in: folder("App.app"), entitlements: ["aps-environment": .string("production")])
        try await IPAArchive.pack(folder("App.app"), into: folder("in.ipa"))
        try FileManager.default.createDirectory(at: folder("work"), withIntermediateDirectories: true)
        let store = try RecordFolder<LibraryApp>(folder("apps"))
        let origin = Repo.Origin(
            repo: URL(string: "https://example.com")!, bundleID: "com.old.app", name: "App", version: "1.0", build: nil
        )
        let app = try await store.add(LibraryApp.arrival(folder("in.ipa"), from: origin, workspace: folder("work")))
        #expect(app.name == "App")
        #expect(app.bundleID == TestApp.bundleID)
        #expect(app.size > 1_000_000)
        #expect(store.load().records == [app])
        #expect(!FileManager.default.fileExists(atPath: folder("in.ipa").path))
        #expect(try IPAInfo(contentsOf: store.file(LibraryApp.originalName, of: app.id)).bundleID == TestApp.bundleID)
    }

    @Test func refusesWhatIsNoApp() async throws {
        let folder = try Folder()
        try Data("PK nothing".utf8).write(to: folder("in.ipa"))
        let store = try RecordFolder<LibraryApp>(folder("apps"))
        await #expect(throws: (any Error).self) {
            _ = try await store.add(LibraryApp.arrival(folder("in.ipa"), workspace: folder("")))
        }
        #expect(store.load().records.isEmpty)
    }
}

struct LibraryTweaksTests {
    private let folder: Folder
    private let store: RecordFolder<LibraryApp>

    init() throws {
        folder = try Folder()
        store = try RecordFolder<LibraryApp>(folder("apps"))
    }

    private func arrival() async throws -> LibraryApp.Arrival {
        let work = folder(UUID().uuidString), app = work.appending(path: "App.app"), ipa = work.appending(path: "in.ipa")
        try TestApp.make(in: app)
        try await IPAArchive.pack(app, into: ipa)
        return try await LibraryApp.arrival(ipa, workspace: work)
    }

    private func tweak(_ name: String) throws -> (Tweak, URL) {
        let file = folder("\(UUID().uuidString).dylib"), target = folder("taken-apart-\(UUID().uuidString)")
        try Programs.write(.library, to: file)
        return try (Tweak(file, named: name, into: target), target)
    }

    private func files(_ app: LibraryApp) throws -> Set<String> { try Set(folder.names("apps/\(app.id)/Tweaks")) }

    @Test func keepsTweaksWithTheApp() async throws {
        var app = try await store.add(arrival())
        let (first, one) = try tweak("One.dylib"), (second, two) = try tweak("Two.dylib"),
            (newer, three) = try tweak("One.dylib")
        try store.add(first, from: one, to: &app)
        try store.add(second, from: two, to: &app)
        #expect(app.additions.tweaks == [first, second])
        #expect(store.load().records == [app])
        #expect(try files(app) == [first.id.uuidString, second.id.uuidString])

        // A newer version takes the place of the older one.
        app.additions.paused = [first.id]
        #expect(app.additions.active == [second])
        try store.add(newer, from: three, to: &app)
        #expect(app.additions.tweaks == [newer, second] && app.additions.active == [newer, second])
        #expect(try files(app) == [newer.id.uuidString, second.id.uuidString])

        try store.remove(second.id, from: &app)
        #expect(store.load().records == [app] && app.additions.tweaks == [newer])
        #expect(try files(app) == [newer.id.uuidString])

        // The same with another name.
        var (renamed, six) = try tweak("One.dylib")
        renamed.name = "Uno"
        try store.add(renamed, from: six, to: &app)
        #expect(app.additions.tweaks == [renamed])

        // Those that only have libraries for others have nothing in common.
        var (orion, four) = try tweak("Orion.dylib"), (cephei, five) = try tweak("Cephei.dylib")
        orion.libraries = []
        cephei.libraries = []
        try store.add(orion, from: four, to: &app)
        try store.add(cephei, from: five, to: &app)
        #expect(app.additions.tweaks == [renamed, orion, cephei])
    }

    /// Whatever somebody set for an app is still there with its next version. What was signed is not.
    @Test func keepsSettingsForTheNextVersion() async throws {
        var app = try await store.add(arrival())
        let (tweak, folder) = try tweak("One.dylib")
        try store.add(tweak, from: folder, to: &app)
        app.changes = AppChanges(name: "Mine", version: "9")
        app.additions.hasFixes = false
        app.signed = LibraryApp.Signed(
            date: .now, bundleID: "a", name: "a", version: "9", certificate: UUID(), expires: .now, size: 1
        )
        try Data("signed".utf8).write(to: store.file(LibraryApp.signedName, of: app.id))
        try store.save(app)

        let update = try await store.replace(app, with: arrival())
        #expect(store.load().records == [update])
        #expect(update.id == app.id && update.added > app.added && update.signed == nil)
        #expect(update.changes == AppChanges(name: "Mine") && update.additions == app.additions)
        #expect(!FileManager.default.fileExists(atPath: store.file(LibraryApp.signedName, of: app.id).path))
        #expect(try IPAInfo(contentsOf: store.file(LibraryApp.originalName, of: app.id)).bundleID == TestApp.bundleID)
        let library = store.folder(of: tweak.id, in: app.id).appending(path: "Libraries/One.dylib")
        #expect(try Data(contentsOf: library) == Programs.contents(of: .library))
    }

    @Test func readsRecordsFromBefore() async throws {
        let app = try await store.add(arrival()), file = store.file("record.json", of: app.id)
        var record = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        record["savedAdditions"] = nil
        try JSONSerialization.data(withJSONObject: record).write(to: file)
        let loaded = store.load()
        #expect(loaded.unreadable == 0 && loaded.records.first?.additions == LibraryApp.Additions())
    }
}

struct IncomingFileTests {
    @Test func looksInside() async throws {
        let folder = try Folder()
        let profile = try TestApp.profile()
        let files: [(Data, IncomingFile?)] = try [
            (Data([0x50, 0x4B, 3, 4, 0, 0]), .app), (Data("PK\u{7}\u{8}PK\u{3}\u{4}".utf8), .app),
            (Data("PK\u{5}\u{6}".utf8), nil), (profile.file, .profile(profile)),
            // A .p12, with its length written in each of the ways there are.
            (Data([0x30, 0x82, 1, 2, 2, 1, 3]), .identity(Data([0x30, 0x82, 1, 2, 2, 1, 3]))),
            (Data([0x30, 0x80, 2, 1, 3]), .identity(Data([0x30, 0x80, 2, 1, 3]))),
            (Data([0x30, 0x10, 2, 1, 3]), .identity(Data([0x30, 0x10, 2, 1, 3]))),
            // Only the certificate, without a key.
            (TestIdentity.shared.get().certificate, nil), (Data([0x30]), nil),
            (Programs.contents(of: .library), .library), (Programs.contents(of: .fatLibrary), .library),
            (Data("!<arch>\ndebian-binary".utf8), .debianPackage), (Data("hello".utf8), nil), (Data(), nil),
        ]
        for (index, (data, kind)) in files.enumerated() {
            let file = folder("file \(index).txt")
            try data.write(to: file)
            #expect(IncomingFile(file) == kind, "\(index)")
        }
        #expect(IncomingFile(folder("missing")) == nil)
        try FileManager.default.createDirectory(at: folder("Kit.framework"), withIntermediateDirectories: true)
        #expect(IncomingFile(folder("Kit.framework")) == .library)
        #expect(IncomingFile(folder("missing.framework")) == nil)

        let copy = try await IncomingFile.copy(folder("file 0.txt"), into: folder("inbox"))
        #expect(copy.pathExtension == "txt")
        #expect(try Data(contentsOf: copy) == files[0].0)
    }
}

struct StoredCertificateTests {
    /// In place of the keychain.
    private final class Secrets: SecretStore {
        let all = Mutex<[UUID: CertificateSecret]>([:])
        func save(_ secret: CertificateSecret, for id: UUID) { all.withLock { $0[id] = secret } }
        func secret(for id: UUID) -> CertificateSecret? { all.withLock { $0[id] } }
        func remove(_ id: UUID) { all.withLock { $0[id] = nil } }
    }

    @Test func takesACertificateIn() throws {
        let folder = try Folder(), secrets = Secrets(), profile = try TestApp.profile()
        let store = try RecordFolder<StoredCertificate>(folder("certificates"))
        let secret = try CertificateSecret(file: TestIdentity.shared.get().file(password: "secret"), password: "secret")
        let stored = try store.add(secret, profile: profile, secrets: secrets)
        #expect(store.load().records == [stored])
        #expect(stored.authorities.count == 2)
        #expect(try secrets.secret(for: stored.id)?.identity(for: profile).certificate.encoded == stored.certificate)
        // The key and the password are in the store for secrets and nowhere else.
        let written = try Data(contentsOf: store.file("record.json", of: stored.id))
        #expect(written.range(of: Data("secret".utf8)) == nil)
        #expect(written.range(of: Data(secret.file.base64EncodedString().prefix(60).utf8)) == nil)

        try store.remove(stored.id, secrets: secrets)
        #expect(store.load().records.isEmpty)
        #expect(secrets.all.withLock { $0.isEmpty })
    }

    @Test func refusesWhatCannotSign() throws {
        let folder = try Folder(), secrets = Secrets()
        let store = try RecordFolder<StoredCertificate>(folder("certificates"))
        let file = try TestIdentity.shared.get().file(password: "secret")
        let stranger = try ProvisioningProfile(file: Encoder.message(Encoder.profile()))
        #expect(throws: SigningIdentity.Problem.wrongPassword) {
            try store.add(CertificateSecret(file: file, password: "other"), profile: TestApp.profile(), secrets: secrets)
        }
        #expect(throws: SigningJob.Problem.certificateNotInProfile) {
            try store.add(CertificateSecret(file: file, password: "secret"), profile: stranger, secrets: secrets)
        }
        #expect(store.load().records.isEmpty)
        #expect(secrets.all.withLock { $0.isEmpty })
    }

    /// What the system answers was tried by hand, with real certificates and with a made-up one that was revoked. A
    /// test would leave traces in the system's own list of answers.
    @Test func understandsTheAnswers() {
        #expect(StandingCheck.standing(isTrusted: true, wasChecked: true, error: nil) == .good)
        #expect(StandingCheck.standing(isTrusted: false, wasChecked: false, error: errSecCertificateRevoked) == .revoked)
        #expect(StandingCheck.standing(isTrusted: true, wasChecked: false, error: nil) == nil)
        #expect(StandingCheck.standing(isTrusted: false, wasChecked: false, error: errSecCertificateExpired) == nil)
    }
}

struct DaysTests {
    /// Written the way people there would say it.
    private func days(from start: String, to end: String, in zone: String) throws -> Int {
        let zone = try #require(TimeZone(identifier: zone))
        let style = Date.ISO8601FormatStyle(timeZone: zone).year().month().day().time(includingFractionalSeconds: false)
        return try Date(end, strategy: style).days(after: Date(start, strategy: style), in: zone)
    }

    @Test func countsDaysLikeACalendar() throws {
        #expect(try days(from: "2026-12-31T00:00:00", to: "2026-12-31T23:59:59", in: "Europe/Berlin") == 0)
        #expect(try days(from: "2026-12-31T23:59:59", to: "2027-01-01T00:00:00", in: "Europe/Berlin") == 1)
        #expect(try days(from: "2026-12-31T00:00:00", to: "2027-01-01T23:59:59", in: "Europe/Berlin") == 1)
        #expect(try days(from: "2026-12-31T15:00:00", to: "2027-12-31T14:59:00", in: "Asia/Tokyo") == 365)
        #expect(try days(from: "2028-02-28T12:00:00", to: "2028-03-01T00:00:00", in: "Asia/Tokyo") == 2)
        #expect(try days(from: "2027-01-02T12:00:00", to: "2026-12-31T23:00:00", in: "Asia/Tokyo") == -2)
    }

    /// The days with 23 and 25 hours, also where that hour is the one around midnight or the change is only half of one.
    @Test(arguments: [
        "Europe/Berlin", "America/Los_Angeles", "America/Santiago", "America/Havana", "Asia/Beirut", "Africa/Cairo",
        "Australia/Lord_Howe", "Pacific/Chatham", "Pacific/Kiritimati", "UTC",
    ])
    func countsEveryDayOfAYearOnce(zone: String) throws {
        let zone = try #require(TimeZone(identifier: zone))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 12)))
        for day in 0 ... 730 {
            let noon = try #require(calendar.date(byAdding: .day, value: day, to: start))
            let first = calendar.startOfDay(for: noon)
            let next = try #require(calendar.dateInterval(of: .day, for: noon)?.end)
            #expect(noon.days(after: start, in: zone) == day)
            #expect(first.days(after: start, in: zone) == day)
            #expect(next.addingTimeInterval(-1).days(after: start, in: zone) == day)
            #expect(next.days(after: first, in: zone) == 1)
        }
    }
}

struct SavedRepoTests {
    @Test func keepsTheFile() async throws {
        let folder = try Folder(), store = try RecordFolder<SavedRepo>(folder("repos"), isBackedUp: true)
        let address = URL(string: "https://example.com/repo.json")!
        let file = Data(#"{"name": "R", "apps": [{"bundleIdentifier": "a", "version": "1", "downloadURL": "https://a.b/c"}]}"#
            .utf8)
        let answer = try await RepoFetcher.Answer(file: file, repo: RepoFetcher.read(file, from: address), tag: "1")
        let saved = try store.add(answer, from: address)
        #expect(store.load().records == [saved])
        #expect(await store.contents(of: saved) == answer.repo)
        try Data("junk".utf8).write(to: store.file(SavedRepo.fileName, of: saved.id))
        #expect(await store.contents(of: saved) == nil)
    }
}
