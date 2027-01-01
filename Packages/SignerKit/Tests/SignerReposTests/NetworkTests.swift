import CryptoKit
import Foundation
import SignerInstall
@testable import SignerRepos
import Synchronization
import Testing

/// Answers requests without a network, by the path of the address.
final class FakeServer: URLProtocol, @unchecked Sendable {
    struct Answer: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var pieces: [Data] = []
        var error: URLError.Code?
        /// Never says anything, until the other side gives up.
        var isSilent = false
    }

    private static let answers = Mutex<[String: @Sendable (URLRequest) -> Answer]>([:])

    static func answer(_ path: String, _ answer: @escaping @Sendable (URLRequest) -> Answer) -> URL {
        answers.withLock { $0[path] = answer }
        return URL(string: "https://example.com/\(path)")!
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServer.self]
        return configuration
    }

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = String(request.url?.path().dropFirst() ?? "")
        let answer = Self.answers.withLock { $0[path] }?(request) ?? Answer(status: 404)
        if answer.isSilent { return }
        if let error = answer.error {
            client?.urlProtocol(self, didFailWithError: URLError(error))
            return
        }
        guard let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for piece in answer.pieces { client?.urlProtocol(self, didLoad: piece) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct RepoFetcherTests {
    private let fetcher = RepoFetcher(configuration: FakeServer.configuration, limit: 10000)
    private static let repo = Data(#"{"name": "R", "apps": [{"bundleIdentifier": "a", "version": "1", "downloadURL": "https://a.b/c"}]}"#
        .utf8)

    @Test func getsARepo() async throws {
        let url = FakeServer.answer("good") { request in
            request.value(forHTTPHeaderField: "If-None-Match") == "\"1\"" ? .init(status: 304)
                : .init(headers: ["ETag": "\"1\""], pieces: [Self.repo.prefix(20), Self.repo.dropFirst(20)])
        }
        let answer = try #require(try await fetcher.fetch(url))
        #expect(answer.repo.name == "R")
        #expect(answer.file == Self.repo)
        #expect(answer.tag == "\"1\"")
        #expect(try await RepoFetcher.read(answer.file, from: url) == answer.repo)
        let again = try await fetcher.fetch(url, unless: answer.tag)
        #expect(again == nil)
    }

    @Test func saysWhatWentWrong() async throws {
        let cases: [(String, FakeServer.Answer, RepoProblem)] = [
            ("missing", .init(status: 404), .refused(status: 404)),
            ("offline", .init(error: .notConnectedToInternet), .unreachable(.notConnectedToInternet)),
            ("page", .init(pieces: [Data("<!doctype html>".utf8)]), .webPage),
            // Without a length in the header, so that only counting helps.
            ("endless", .init(pieces: Array(repeating: Data(count: 3000), count: 50)), .tooLarge),
            ("unasked", .init(status: 304), .refused(status: 304)),
        ]
        for (path, answer, problem) in cases {
            let url = FakeServer.answer(path) { _ in answer }
            await #expect(throws: problem, "\(path)") { _ = try await fetcher.fetch(url) }
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct DownloaderTests {
    private final class Folder {
        let url = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    /// Starts like an archive, which is all that anybody looks at here.
    private static let contents = Data([0x50, 0x4B, 0x03, 0x04])
        + Data((0 ..< 3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 >> 8) })

    private func ticket(_ url: URL, sha256: String? = nil) -> Downloader.Ticket {
        let version = Repo.Version(id: 0, version: "1", title: "1", url: url, isBeta: false, sha256: sha256)
        let app = Repo.App(
            bundleID: "a.b", name: "A", isBeta: false, needsPatreon: false, screenshots: [], iPadScreenshots: [],
            versions: [version], entitlements: [], privacy: [:]
        )
        return Downloader.Ticket(app, version, from: URL(string: "https://example.com")!)
    }

    /// The last event of a download.
    private func result(_ downloader: Downloader, of ticket: Downloader.Ticket) async -> Downloader.Event? {
        for await event in downloader.events {
            switch event {
            case .finished(ticket), .failed(ticket, _): return event
            default: continue
            }
        }
        return nil
    }

    private func checksum(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// From a real server, with real chunks.
    @Test func downloadsAndChecks() async throws {
        let folder = Folder(), source = Folder()
        try FileManager.default.createDirectory(at: source.url, withIntermediateDirectories: true)
        let ipa = source.url.appending(path: "a.ipa")
        try Self.contents.write(to: ipa)
        let server = try await LoopbackServer(serving: ipa)

        let downloader = try Downloader(folder: folder.url, configuration: .ephemeral)
        let good = ticket(server.ipaURL, sha256: checksum(Self.contents))
        downloader.start(good)
        #expect(await result(downloader, of: good) == .finished(good))
        #expect(try Data(contentsOf: downloader.file(for: good)) == Self.contents)

        // Somebody swapped the file.
        let bad = ticket(server.ipaURL, sha256: checksum(Data("other".utf8)))
        downloader.start(bad)
        #expect(await result(downloader, of: bad) == .failed(bad, .differentFile))
        #expect(!FileManager.default.fileExists(atPath: downloader.file(for: bad).path))

        let missing = ticket(server.ipaURL.deletingLastPathComponent().appending(path: "other"))
        downloader.start(missing)
        #expect(await result(downloader, of: missing) == .failed(missing, .refused(status: 404)))
        await server.stop()

        let dead = ticket(server.ipaURL)
        downloader.start(dead)
        guard case .failed(dead, .unreachable) = await result(downloader, of: dead) else {
            Issue.record("a server that is gone should be unreachable")
            return
        }

        downloader.remove(good)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty)
    }

    /// When the connection breaks, iOS asks for the rest by itself. The answer to that has a status of its own.
    @Test func takesWhatWasResumed() async throws {
        let folder = Folder()
        let url = FakeServer.answer("resumed") { _ in .init(status: 206, pieces: [Self.contents]) }
        let downloader = try Downloader(folder: folder.url, configuration: FakeServer.configuration)
        let resumed = ticket(url, sha256: checksum(Self.contents))
        downloader.start(resumed)
        #expect(await result(downloader, of: resumed) == .finished(resumed))
        #expect(try Data(contentsOf: downloader.file(for: resumed)) == Self.contents)
    }

    /// Links often lead to a page about the app, or to one that says that it is gone.
    @Test func refusesWhatIsNoApp() async throws {
        let folder = Folder(), downloader = try Downloader(folder: folder.url, configuration: FakeServer.configuration)
        for (index, (contents, problem)) in ([
            ("<!DOCTYPE html><html></html>", .webPage), ("\u{FEFF} \r\n\t<html>", .webPage), ("{ \"apps\": [] }", .notAnApp),
            ("", .notAnApp), ("PK\u{5}\u{6}", .notAnApp), ("P", .notAnApp),
        ] as [(String, Downloader.Problem)]).enumerated() {
            let page = Downloader.Ticket(FakeServer.answer("page-\(index)") { _ in .init(pieces: [Data(contents.utf8)]) })
            downloader.start(page)
            #expect(await result(downloader, of: page) == .failed(page, problem), "\(contents)")
        }
        #expect(try files(in: folder) == [])
    }

    /// `zip -s` writes this in front of an archive that it could have split, but did not have to.
    @Test func takesWhatWasNotSplit() async throws {
        let folder = Folder(), downloader = try Downloader(folder: folder.url, configuration: FakeServer.configuration)
        let whole = Downloader.Ticket(FakeServer.answer("whole") { _ in
            .init(pieces: [Data("PK\u{7}\u{8}PK\u{3}\u{4}".utf8)])
        })
        downloader.start(whole)
        #expect(await result(downloader, of: whole) == .finished(whole))
    }

    /// Nothing is known about an app but its address, so that has to do until it is here.
    @Test(arguments: [
        ("https://example.com/My%20App.ipa", "My App"), ("https://example.com/a/App-1.2.IPA?x=y.z", "App-1.2"),
        ("https://example.com/App-1.2", "App-1.2"), ("https://example.com/", "example.com"),
        ("https://example.com/App-1.2.tipa", "App-1.2"),
        ("https://example.com", "example.com"), ("https://example.com/\(String(repeating: "a", count: 200)).ipa",
                                                 String(repeating: "a", count: 100)),
    ])
    func namesWhatHasNoName(address: String, name: String) throws {
        let ticket = try Downloader.Ticket(#require(URL(string: address)))
        #expect(ticket.name == name && ticket.origin == nil && ticket.sha256 == nil)
        #expect(try JSONDecoder().decode(Downloader.Ticket.self, from: JSONEncoder().encode(ticket)) == ticket)
    }

    @Test func tellsAFullDiskFromABadConnection() {
        let full: [any Error] = [
            URLError(.cannotWriteToFile), POSIXError(.ENOSPC), CocoaError(.fileWriteOutOfSpace),
            URLError(.networkConnectionLost, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)]),
        ]
        for error in full { #expect(Downloader.Problem(error) == .cannotStore(error.localizedDescription)) }
        #expect(Downloader.Problem(URLError(.timedOut)) == .unreachable(.timedOut))
        #expect(Downloader.Problem(URLError(.cancelled)) == .unreachable(.cancelled))
        #expect(Downloader.Problem(POSIXError(.ECONNRESET)) == .unreachable(.unknown))
    }

    /// iOS starts the app for finished downloads, and may be done with telling about them before anybody asks.
    @Test func remembersThatNothingIsLeft() throws {
        let folder = Folder()
        let downloader = try Downloader(folder: folder.url, configuration: .ephemeral)
        downloader.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
        let isDone = Mutex(false)
        downloader.finishBackgroundWork { isDone.withLock { $0 = true } }
        #expect(isDone.withLock { $0 })
    }

    /// The app ends after a download arrived and before anybody took it.
    @Test func picksUpWhereItLeftOff() async throws {
        let folder = Folder(), arrived = try await arrive(in: folder)
        // Halves that mean nothing.
        try Data("junk".utf8).write(to: folder.url.appending(path: "\(UUID()).ipa"))
        try Data("junk".utf8).write(to: folder.url.appending(path: "\(UUID()).json"))
        let alone = try await arrive(in: folder)
        try FileManager.default.removeItem(at: folder.url.appending(path: "\(alone.id).ipa"))

        let downloader = try Downloader(folder: folder.url, configuration: .ephemeral)
        #expect(await result(downloader, of: arrived) == .finished(arrived))
        #expect(try files(in: folder) == ["\(arrived.id).ipa", "\(arrived.id).json"])
    }

    /// Nothing is there to be picked up, and nobody has asked for anything.
    @Test func saysNothingAboutANoteAlone() async throws {
        let folder = Folder(), arrived = try await arrive(in: folder)
        try FileManager.default.removeItem(at: folder.url.appending(path: "\(arrived.id).ipa"))
        let downloader = try Downloader(folder: folder.url, configuration: .ephemeral)
        #expect(try files(in: folder) == [])
        let first = Task { await downloader.events.first { _ in true } }
        try await Task.sleep(for: .milliseconds(200))
        first.cancel()
        #expect(await first.value == nil)
    }

    private func files(in folder: Folder) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted()
    }

    private func arrive(in folder: Folder) async throws -> Downloader.Ticket {
        let url = FakeServer.answer("arrives") { _ in .init(pieces: [Self.contents]) }
        let downloader = try Downloader(folder: folder.url, configuration: FakeServer.configuration)
        let arrived = ticket(url, sha256: checksum(Self.contents))
        downloader.start(arrived)
        #expect(await result(downloader, of: arrived) == .finished(arrived))
        return arrived
    }

    /// Somebody changes their mind after it arrived. It must not be back the next time.
    @Test func forgetsWhatWasCancelled() async throws {
        let folder = Folder(), arrived = try await arrive(in: folder)
        let downloader = try Downloader(folder: folder.url, configuration: .ephemeral)
        #expect(await result(downloader, of: arrived) == .finished(arrived))
        await downloader.cancel(arrived)
        #expect(try files(in: folder) == [])
        // Whoever still looks into it does not bring it back.
        downloader.willOpen(arrived)
        downloader.didOpen(arrived)
        #expect(try files(in: folder) == [])
    }

    /// An app that is made to crash Signer must not get to do that on every start.
    @Test func givesUpOnWhatEndsTheApp() async throws {
        let folder = Folder(), arrived = try await arrive(in: folder)
        for _ in 0 ..< 5 {
            let downloader = try Downloader(folder: folder.url, configuration: .ephemeral)
            #expect(await result(downloader, of: arrived) == .finished(arrived))
            downloader.willOpen(arrived)
            downloader.didOpen(arrived)
        }
        for _ in 0 ..< 3 {
            let downloader = try Downloader(folder: folder.url, configuration: .ephemeral)
            #expect(await result(downloader, of: arrived) == .finished(arrived))
            downloader.willOpen(arrived)
        }
        let downloader = try Downloader(folder: folder.url, configuration: .ephemeral)
        #expect(await result(downloader, of: arrived) == .failed(arrived, .endsTheApp))
        #expect(try files(in: folder) == [])
    }

    @Test func stopsWhenAsked() async throws {
        let folder = Folder()
        let url = FakeServer.answer("silent") { _ in .init(isSilent: true) }
        let downloader = try Downloader(folder: folder.url, configuration: FakeServer.configuration)
        let slow = ticket(url)
        downloader.start(slow)
        #expect(await downloader.running() == [slow])
        await downloader.cancel(slow)
        #expect(await result(downloader, of: slow) == .failed(slow, .cancelled))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty)
    }
}
