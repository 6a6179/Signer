import Foundation
import Network
import Security
@testable import SignerInstall
import Testing

struct ByteRangeTests {
    @Test(arguments: [
        (nil, ByteRange.whole),
        ("bytes=0-99", .part(0 ..< 100)),
        ("bytes=0-0", .part(0 ..< 1)),
        ("bytes=10-", .part(10 ..< 100)),
        ("bytes=-10", .part(90 ..< 100)),
        ("bytes=-500", .part(0 ..< 100)),
        ("bytes=50-5000", .part(50 ..< 100)),
        ("bytes=99-99", .part(99 ..< 100)),
        ("bytes=100-", .unsatisfiable),
        ("bytes=100-200", .unsatisfiable),
        ("bytes=-0", .unsatisfiable),
        // Not understood, so the whole file goes out, which the standard allows.
        ("bytes=5-1", .whole),
        ("bytes=0-1,5-6", .whole),
        ("bytes=a-b", .whole),
        ("bytes=-", .whole),
        ("bytes=+1-5", .whole),
        ("items=0-5", .whole),
        ("bytes=99999999999999999999-", .whole),
        ("bytes=0-99999999999999999999", .whole),
    ] as [(String?, ByteRange)])
    func parsing(header: String?, expected: ByteRange) {
        #expect(ByteRange(header: header, size: 100) == expected)
    }
}

struct HTTPRequestTests {
    @Test func readsARequest() throws {
        let request =
            try #require(HTTPRequest(head: Data("GET /a/b?c=d HTTP/1.1\r\nHost: x\r\nRANGE:  bytes=0-1 ".utf8)))
        #expect(request.method == "GET")
        #expect(request.path == "/a/b")
        #expect(request.headers == ["host": "x", "range": "bytes=0-1"])
    }

    @Test(arguments: [
        "", "GET", "GET /", "GET / HTTP/2", "GET  / HTTP/1.1", "GET x HTTP/1.1", "GET / HTTP/1.1\r\nnocolon",
        "GET / HTTP/1.1\r\n: empty", "GET / HTTP/1.1\r\nRange: a\r\nrange: b",
    ])
    func refusesNonsense(head: String) {
        #expect(HTTPRequest(head: Data(head.utf8)) == nil)
    }
}

struct SentBytesTests {
    @Test func countsEachByteOnce() {
        var sent = SentBytes()
        sent.add(0 ..< 10)
        sent.add(5 ..< 15)
        sent.add(0 ..< 10)
        sent.add(100 ..< 110)
        sent.add(3 ..< 3)
        #expect(sent.count == 25)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct LoopbackServerTests {
    /// A server with a file of random bytes behind it, big enough to go out in several pieces.
    final class Fixture {
        let folder: URL
        let contents: Data
        let server: LoopbackServer
        let session = URLSession(configuration: .ephemeral)

        init(size: Int = 1_300_001) async throws {
            folder = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var bytes = Data(count: size)
            let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, size, $0.baseAddress!) }
            try #require(status == errSecSuccess)
            contents = bytes
            let file = folder.appending(path: "app.ipa")
            try contents.write(to: file)
            server = try await LoopbackServer(serving: file)
        }

        deinit {
            let server = server
            Task { await server.stop() }
            try? FileManager.default.removeItem(at: folder)
        }

        func request(
            _ url: URL? = nil, method: String = "GET", headers: [String: String] = [:], timeout: TimeInterval = 10,
        ) async throws -> (Data, HTTPURLResponse) {
            var request = URLRequest(url: url ?? server.ipaURL, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpMethod = method
            request.timeoutInterval = timeout
            for (name, value) in headers {
                request.setValue(value, forHTTPHeaderField: name)
            }
            let (data, response) = try await session.data(for: request)
            return try (data, #require(response as? HTTPURLResponse))
        }

        /// For requests that no proper client would send.
        func answer(to text: String) async throws -> String {
            let port = try #require(server.ipaURL.port.flatMap { NWEndpoint.Port(rawValue: UInt16($0)) })
            let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
            connection.start(queue: .global())
            defer { connection.cancel() }
            connection.send(content: Data(text.utf8), completion: .idempotent)
            return try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1000) { data, _, _, error in
                    if let error { return continuation.resume(throwing: error) }
                    continuation.resume(returning: String(decoding: data ?? Data(), as: UTF8.self))
                }
            }
        }
    }

    @Test func servesTheWholeFile() async throws {
        let fixture = try await Fixture()
        let (data, response) = try await fixture.request()
        #expect(response.statusCode == 200)
        #expect(data == fixture.contents)
        #expect(response.value(forHTTPHeaderField: "Accept-Ranges") == "bytes")
        #expect(response.value(forHTTPHeaderField: "Content-Length") == "1300001")
    }

    @Test func headGivesTheSizeAndNoBody() async throws {
        let fixture = try await Fixture()
        let (data, response) = try await fixture.request(method: "HEAD")
        #expect(response.statusCode == 200)
        #expect(response.value(forHTTPHeaderField: "Content-Length") == "1300001")
        #expect(data.isEmpty)
    }

    @Test func servesParts() async throws {
        let fixture = try await Fixture()
        let (data, response) = try await fixture.request(headers: ["Range": "bytes=600000-1200000"])
        #expect(response.statusCode == 206)
        #expect(response.value(forHTTPHeaderField: "Content-Range") == "bytes 600000-1200000/1300001")
        #expect(data == fixture.contents[600_000 ... 1_200_000])

        let (_, past) = try await fixture.request(headers: ["Range": "bytes=1300001-"])
        #expect(past.statusCode == 416)
        #expect(past.value(forHTTPHeaderField: "Content-Range") == "bytes */1300001")
    }

    @Test func aResumeOfAnotherVersionStartsOver() async throws {
        let fixture = try await Fixture()
        let (_, head) = try await fixture.request(method: "HEAD")
        let tag = try #require(head.value(forHTTPHeaderField: "ETag"))
        let range = ["Range": "bytes=10-19"]
        let (_, same) = try await fixture.request(headers: range.merging(["If-Range": tag]) { $1 })
        #expect(same.statusCode == 206)
        let (_, other) = try await fixture.request(headers: range.merging(["If-Range": "\"old\""]) { $1 })
        #expect(other.statusCode == 200)
    }

    @Test func everythingElseIsNotFound() async throws {
        let fixture = try await Fixture(size: 100)
        let root = try #require(URL(string: "/", relativeTo: fixture.server.ipaURL)?.absoluteURL)
        let guesses = [
            root, root.appending(path: "install"), root.appending(path: "app.ipa"),
            fixture.server.ipaURL.deletingLastPathComponent().appending(path: "other.ipa"),
            // The page has nothing on it until there is a link to show.
            fixture.server.pageURL,
        ]
        for url in guesses {
            for method in ["GET", "POST"] {
                let (data, response) = try await fixture.request(url, method: method)
                #expect(response.statusCode == 404)
                #expect(data.isEmpty)
            }
        }
        // Not even that something is wrong with a request, unless it has the right path.
        for nonsense in ["hello\r\n\r\n", "GET / HTTP/2\r\n\r\n", "POST /\(String(repeating: "x", count: 20000))"] {
            #expect(try await fixture.answer(to: nonsense).hasPrefix("HTTP/1.1 404 Not Found\r\n"))
        }
        let (_, posted) = try await fixture.request(method: "POST")
        #expect(posted.statusCode == 405)
    }

    @Test func pageLeadsToTheInstallLink() async throws {
        let fixture = try await Fixture(size: 100)
        let item = InstallItem(bundleID: "a.b", name: "<script>alert(1)</script> & \"Co\"", version: "1")
        let link = try InstallLink(item: item, ipaURL: fixture.server.ipaURL)
        await fixture.server.setPage(for: link)
        let (data, response) = try await fixture.request(fixture.server.pageURL)
        #expect(response.statusCode == 200)
        let html = try #require(String(data: data, encoding: .utf8))
        #expect(!html.contains("<script>alert"))
        let target = link.installURL.absoluteString.replacing("&", with: "&amp;")
        #expect(html.contains("href=\"\(target)\""))
    }

    @Test func saysWhatHappens() async throws {
        let fixture = try await Fixture()
        _ = try await fixture.request(method: "HEAD")
        _ = try await fixture.request(headers: ["Range": "bytes=0-999999"])
        _ = try await fixture.request(headers: ["Range": "bytes=500000-"])

        var events: [LoopbackServer.Event] = []
        for await event in fixture.server.events {
            events.append(event)
            // The two parts overlap, and together they are the file. The report comes shortly after the last byte, so
            // stopping any earlier could cut it off.
            if event == .sent(bytes: 1_300_001, of: 1_300_001) { await fixture.server.stop() }
        }
        #expect(events.first == .requested(method: "HEAD", range: nil))
        #expect(events.contains(.requested(method: "GET", range: "bytes=500000-")))
    }

    @Test func listensOnThisDeviceOnly() async throws {
        let fixture = try await Fixture(size: 100)
        #expect(fixture.server.ipaURL.host() == "127.0.0.1")
        let port = try #require(fixture.server.ipaURL.port)
        // Every other address this Mac has must refuse the connection.
        for address in Host.current().addresses where address != "127.0.0.1" && !address.contains(":") {
            let url = try #require(URL(string: "http://\(address):\(port)/"))
            await #expect(throws: (any Error).self) { _ = try await fixture.request(url, timeout: 1) }
        }
    }

    @Test func stoppingEndsIt() async throws {
        let fixture = try await Fixture(size: 100)
        await fixture.server.stop()
        await #expect(throws: (any Error).self) { _ = try await fixture.request() }
    }

    @Test func manyAtOnce() async throws {
        let fixture = try await Fixture()
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for index in 0 ..< 24 {
                let start = index * 50000
                let expected = fixture.contents[start ..< start + 50000]
                let url = fixture.server.ipaURL
                let session = fixture.session
                group.addTask {
                    var request = URLRequest(url: url)
                    request.setValue("bytes=\(start)-\(start + 49999)", forHTTPHeaderField: "Range")
                    return try await session.data(for: request).0 == expected
                }
            }
            for try await matched in group {
                #expect(matched)
            }
        }
    }

    @Test func needsAFile() async {
        await #expect(throws: LoopbackServer.ServerError.cannotRead) {
            _ = try await LoopbackServer(serving: URL(filePath: "/nonexistent/app.ipa"))
        }
        await #expect(throws: LoopbackServer.ServerError.cannotRead) {
            _ = try await LoopbackServer(serving: FileManager.default.temporaryDirectory)
        }
    }
}
