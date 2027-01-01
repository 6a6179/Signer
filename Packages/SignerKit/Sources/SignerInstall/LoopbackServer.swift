import Dispatch
import Foundation
import Network
import Security

/// Serves one signed app to this device and to nobody else.
///
/// It listens on 127.0.0.1 only, on a port the system picks, and everything it has sits under a long random path. Other
/// devices cannot connect at all, and another app on this device that finds the port gets nothing but 404.
public actor LoopbackServer {
    public enum Event: Sendable, Equatable {
        /// Someone opened the page with the install button.
        case openedPage
        /// iOS asked for the app, which it only does after the install prompt was accepted.
        case requested(method: String, range: String?)
        case sent(bytes: Int64, of: Int64)
        /// The server stopped by itself and has to be started again.
        case failed(String)
    }

    public enum ServerError: Error, Equatable {
        case cannotRead
        case cannotListen(String)
    }

    public nonisolated let ipaURL: URL
    public nonisolated let pageURL: URL
    /// Everything that happens, in order. It ends when the server stops.
    public nonisolated let events: AsyncStream<Event>

    private let file: URL
    private let size: Int64
    private let tag: String
    private var page = Data()
    private let ipaPath: String
    private let pagePath: String

    private let queue: DispatchSerialQueue
    private let listener: NWListener
    private let report: AsyncStream<Event>.Continuation
    private var connections: [Int: NWConnection] = [:]
    private var nextConnection = 0
    private var sent = SentBytes()

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    private static let mostConnections = 32
    private static let largestHead = 16 * 1024
    private static let chunk = 512 * 1024
    private static let patience: Duration = .seconds(20)

    /// Starts serving `file`. The addresses are known when this returns.
    public init(serving file: URL) async throws(ServerError) {
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
        guard values?.isRegularFile == true, let size = values?.fileSize, size > 0 else { throw .cannotRead }
        self.file = file
        self.size = Int64(size)
        tag = "\"\(size)-\(Int(values?.contentModificationDate?.timeIntervalSince1970 ?? 0))\""

        let queue = DispatchSerialQueue(label: "signer.loopback-server")
        self.queue = queue
        (events, report) = AsyncStream.makeStream(of: Event.self)

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let port: UInt16
        do {
            listener = try NWListener(using: parameters)
            port = try await Self.start(listener, on: queue)
        } catch {
            throw .cannotListen(String(describing: error))
        }

        let secret = Self.randomPath()
        ipaPath = "/\(secret)/app.ipa"
        pagePath = "/\(secret)/"
        ipaURL = URL(string: "http://127.0.0.1:\(port)\(ipaPath)")!
        pageURL = URL(string: "http://127.0.0.1:\(port)\(pagePath)")!

        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            assumeIsolated { $0.accept(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, case let .failed(error) = state else { return }
            assumeIsolated { $0.fail(String(describing: error)) }
        }
    }

    /// The page behind `pageURL`, for when iOS does not react to the link itself and it has to be opened from Safari.
    public func setPage(for link: InstallLink) {
        page = InstallPage.html(for: link)
    }

    public func stop() {
        listener.cancel()
        for connection in connections.values {
            connection.cancel()
        }
        connections = [:]
        report.finish()
    }

    // MARK: - Listening

    /// Waits until the listener has a port. It takes connections from here on, which wait for `newConnectionHandler`.
    private static func start(_ listener: NWListener, on queue: DispatchSerialQueue) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            nonisolated(unsafe) var waiting: CheckedContinuation<UInt16, any Error>? = continuation
            listener.newConnectionHandler = { $0.cancel() }
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready:
                    if let port = listener?.port?.rawValue {
                        waiting?.resume(returning: port); waiting = nil
                    }
                case let .failed(error), let .waiting(error):
                    waiting?.resume(throwing: error); waiting = nil
                case .cancelled:
                    waiting?.resume(throwing: CancellationError()); waiting = nil
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    private static func randomPath() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "the system has no random numbers to give")
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func fail(_ reason: String) {
        report.yield(.failed(reason))
        stop()
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        guard connections.count < Self.mostConnections else { connection.cancel(); return }
        let id = nextConnection
        nextConnection += 1
        connections[id] = connection
        connection.start(queue: queue)
        Task {
            // Hanging up is normal: iOS often reads the headers and starts again with a range.
            try? await answer(connection)
            connection.cancel()
            connections[id] = nil
        }
    }

    /// Answers one request. The connection closes afterwards, so there is never a second one to keep apart.
    private func answer(_ connection: NWConnection) async throws {
        // Whoever does not know the path learns nothing here, not even whether the request made sense.
        guard let request = try await readRequest(from: connection),
              request.path == ipaPath || request.path == pagePath && !page.isEmpty
        else { return try await send(status: "404 Not Found", to: connection) }
        guard request.method == "GET" || request.method == "HEAD" else {
            return try await send(status: "405 Method Not Allowed", headers: ["Allow: GET, HEAD"], to: connection)
        }
        let withBody = request.method == "GET"

        if request.path == pagePath {
            report.yield(.openedPage)
            let headers = ["Content-Type: text/html; charset=utf-8", "Cache-Control: no-store"]
            try await send(status: "200 OK", headers: headers, body: page, includingBody: withBody, to: connection)
        } else {
            report.yield(.requested(method: request.method, range: request.headers["range"]))
            try await sendFile(request, includingBody: withBody, to: connection)
        }
    }

    private func readRequest(from connection: NWConnection) async throws -> HTTPRequest? {
        // Whoever connects and says nothing gets cut off, so that it cannot use up the connections.
        let timeout = Task {
            try await Task.sleep(for: Self.patience)
            connection.cancel()
        }
        defer { timeout.cancel() }

        let end = Data("\r\n\r\n".utf8)
        var received = Data()
        while received.count <= Self.largestHead {
            if let range = received.range(of: end) {
                return HTTPRequest(head: received[..<range.lowerBound])
            }
            guard let more = try await connection.receiveSome(upTo: Self.largestHead) else { return nil }
            received.append(more)
        }
        return nil
    }

    private func sendFile(_ request: HTTPRequest, includingBody: Bool, to connection: NWConnection) async throws {
        var headers = [
            "Content-Type: application/octet-stream",
            "Accept-Ranges: bytes",
            "ETag: \(tag)",
        ]
        // A resumed download names the version it already has a part of. If that is another one it needs all of this.
        let sameVersion = request.headers["if-range"].map { $0 == tag } ?? true
        let range = sameVersion ? ByteRange(header: request.headers["range"], size: size) : .whole

        let wanted: Range<Int64>
        let status: String
        switch range {
        case .whole:
            wanted = 0 ..< size
            status = "200 OK"
        case let .part(part):
            wanted = part
            status = "206 Partial Content"
            headers.append("Content-Range: bytes \(part.lowerBound)-\(part.upperBound - 1)/\(size)")
        case .unsatisfiable:
            headers.append("Content-Range: bytes */\(size)")
            return try await send(status: "416 Range Not Satisfiable", headers: headers, to: connection)
        }

        guard includingBody else {
            let length = wanted.upperBound - wanted.lowerBound
            return try await connection.sendAll(Self.head(status, headers, length: length), last: true)
        }
        guard let handle = try? FileHandle(forReadingFrom: file) else {
            return try await send(status: "500 Internal Server Error", to: connection)
        }
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(wanted.lowerBound))

        let length = wanted.upperBound - wanted.lowerBound
        try await connection.sendAll(Self.head(status, headers, length: length), last: false)
        var position = wanted.lowerBound
        while position < wanted.upperBound {
            let count = Int(min(Int64(Self.chunk), wanted.upperBound - position))
            guard let data = try handle.read(upToCount: count), !data.isEmpty else {
                // The file got shorter underneath us. Cutting the connection is the only honest answer left.
                report.yield(.failed("the signed app changed while it was being sent"))
                return
            }
            let next = position + Int64(data.count)
            try await connection.sendAll(data, last: next == wanted.upperBound)
            sent.add(position ..< next)
            position = next
            report.yield(.sent(bytes: sent.count, of: size))
        }
    }

    private func send(
        status: String, headers: [String] = [], body: Data = Data(), includingBody: Bool = true,
        to connection: NWConnection,
    ) async throws {
        let head = Self.head(status, headers, length: Int64(body.count))
        try await connection.sendAll(includingBody ? head + body : head, last: true)
    }

    private static func head(_ status: String, _ headers: [String], length: Int64) -> Data {
        let lines = ["HTTP/1.1 \(status)"] + headers + ["Content-Length: \(length)", "Connection: close", "", ""]
        return Data(lines.joined(separator: "\r\n").utf8)
    }
}

private extension NWConnection {
    /// Nil when the other side has nothing more to say.
    func receiveSome(upTo limit: Int) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, _, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Returns once the network stack has taken the data, which is what keeps a slow reader from filling up memory.
    ///
    /// Every piece is a complete message of its own. The last one goes out as another kind of message, which closes the
    /// connection, and it would wait forever behind a message that was never finished.
    func sendAll(_ data: Data, last: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            send(
                content: data,
                contentContext: last ? .finalMessage : .defaultMessage,
                isComplete: true,
                completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                },
            )
        }
    }
}
