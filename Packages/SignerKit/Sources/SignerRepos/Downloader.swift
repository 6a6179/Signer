import CryptoKit
import Foundation
import SignerStrings
import Synchronization

/// Downloads apps. iOS carries on while Signer is suspended, and starts it again when they are done.
///
/// A download that is running says itself what it is. One that has arrived has a small file next to it that does, until
/// somebody picks it up, so nothing gets lost when the app ends in between.
public final class Downloader: NSObject, Sendable {
    /// What is being downloaded. It travels with the download itself.
    public struct Ticket: Sendable, Codable, Equatable, Identifiable {
        public var id = UUID()
        public var url: URL
        /// For people to read.
        public var name: String
        /// Nil for an address that somebody typed in. Nothing else is known about the app then.
        public var origin: Repo.Origin?
        public var iconURL: URL?
        public var size: Int64?
        public var sha256: String?

        public init(_ app: Repo.App, _ version: Repo.Version, from repo: URL) {
            url = version.url
            name = app.name
            origin = Repo.Origin(
                repo: repo, bundleID: app.bundleID, name: app.name, version: version.version, build: version.build
            )
            iconURL = app.iconURL
            size = version.size
            sha256 = version.sha256
        }

        public init(_ url: URL) {
            self.url = url
            let file = (WebAddress.isApp(url) ? url.deletingPathExtension() : url).lastPathComponent
            name = (["", "/"].contains(file) ? url.host() ?? "" : file).cut(to: 100)
        }
    }

    public enum Problem: Error, Equatable, Sendable {
        case unreachable(URLError.Code)
        case refused(status: Int)
        /// The file is not the one that the repo describes.
        case differentFile
        /// The address of a page for people, not of the app.
        case webPage
        case notAnApp
        case cancelled
        /// Most of the time this means that there is no space left.
        case cannotStore(String)
        /// The app ended every time it looked into this one.
        case endsTheApp

        /// The system tells about a full disk in many ways, and about most of them as if it were the connection.
        init(_ error: any Error) {
            let all = [error as NSError] + (error as NSError).underlyingErrors.map { $0 as NSError }
            let isAboutStoring = all.contains { error in
                switch error.domain {
                case NSPOSIXErrorDomain: error.code == Int(ENOSPC)
                case NSCocoaErrorDomain: CocoaError.Code(rawValue: error.code) == .fileWriteOutOfSpace
                case NSURLErrorDomain:
                    [.cannotCreateFile, .cannotOpenFile, .cannotCloseFile, .cannotWriteToFile, .cannotMoveFile]
                        .contains(URLError.Code(rawValue: error.code))
                default: false
                }
            }
            self = isAboutStoring ? .cannotStore(error.localizedDescription)
                : .unreachable((error as? URLError)?.code ?? .unknown)
        }
    }

    public enum Event: Sendable, Equatable {
        /// `expected` is nil when neither the server nor the repo says how large the file is.
        case progress(Ticket, received: Int64, expected: Int64?)
        /// The download is complete and its contents are being compared with what the repo promised.
        case checking(Ticket)
        /// The file is at `file(for:)` until `remove` is called.
        case finished(Ticket)
        case failed(Ticket, Problem)
    }

    /// Has to be listened to by one loop for as long as the app runs.
    public let events: AsyncStream<Event>

    private let continuation: AsyncStream<Event>.Continuation
    private let folder: URL
    private let state = Mutex(State())

    private struct State {
        var session: URLSession?
        /// Why a download is about to end in an error, when we know better than the error.
        var reasons: [UUID: Problem] = [:]
        /// Set while iOS waits for us to be done with what it started the app for.
        var whenIdle: (@Sendable () -> Void)?
        /// We were done before anybody asked.
        var isIdle = false
    }

    /// `folder` belongs to the downloader alone.
    public init(folder: URL, configuration: URLSessionConfiguration) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
        super.init()
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        state.withLock { $0.session = session }
        // What arrived just before the app ended, and nobody has picked up yet.
        for note in stored() {
            if note.attempts < Self.mostAttempts {
                check(note.ticket)
            } else {
                remove(note.ticket)
                continuation.yield(.failed(note.ticket, .endsTheApp))
            }
        }
    }

    public func file(for ticket: Ticket) -> URL { folder.appending(path: "\(ticket.id.uuidString).ipa") }
    private func note(for ticket: Ticket) -> URL { folder.appending(path: "\(ticket.id.uuidString).json") }

    /// What is next to a finished download.
    private struct Note: Codable {
        var ticket: Ticket
        /// How often somebody started to look into it, and never said that this went well.
        var attempts = 0
    }

    /// iOS may end the app at any time, so once or twice means nothing.
    private static let mostAttempts = 3

    // MARK: - Starting and stopping

    public func start(_ ticket: Ticket) {
        guard let session = state.withLock({ $0.session }), let text = try? JSONEncoder().encode(ticket) else { return }
        let task = session.downloadTask(with: ticket.url)
        task.taskDescription = String(decoding: text, as: UTF8.self)
        task.resume()
        continuation.yield(.progress(ticket, received: 0, expected: ticket.size))
    }

    /// Also forgets what has arrived already, or it would be back when the app starts the next time.
    public func cancel(_ ticket: Ticket) async {
        remove(ticket)
        guard let session = state.withLock({ $0.session }) else { return }
        for task in await session.allTasks where Self.ticket(of: task)?.id == ticket.id {
            state.withLock { $0.reasons[ticket.id] = .cancelled }
            task.cancel()
        }
    }

    /// Downloads that were started before, maybe by an earlier run of the app, and are not finished.
    public func running() async -> [Ticket] {
        guard let session = state.withLock({ $0.session }) else { return [] }
        return await session.allTasks.filter { $0.state == .running || $0.state == .suspended }.compactMap(Self.ticket)
    }

    /// Forgets a finished download, along with its file if that is still there.
    public func remove(_ ticket: Ticket) {
        for url in [note(for: ticket), file(for: ticket)] { try? FileManager.default.removeItem(at: url) }
    }

    /// To be called before looking into a finished download. Nobody knows what is in one, and if it ends the app, it must
    /// not do that on every start from then on.
    public func willOpen(_ ticket: Ticket) { count(ticket) { $0 + 1 } }

    /// To be called when that went well and there is still something to wait for.
    public func didOpen(_ ticket: Ticket) { count(ticket) { _ in 0 } }

    private func count(_ ticket: Ticket, _ change: (Int) -> Int) {
        guard var note = read(note(for: ticket)) else { return }
        note.attempts = change(note.attempts)
        try? write(note)
    }

    private func read(_ file: URL) -> Note? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Note.self, from: $0) }
    }

    private func write(_ note: Note) throws {
        try JSONEncoder().encode(note).write(to: self.note(for: note.ticket), options: .atomic)
    }

    /// `done` is called when everything that iOS woke the app for has been stored.
    public func finishBackgroundWork(_ done: @escaping @Sendable () -> Void) {
        let isIdle = state.withLock { state in
            defer { state.isIdle = false }
            if !state.isIdle { state.whenIdle = done }
            return state.isIdle
        }
        if isIdle { done() }
    }

    private static func ticket(of task: URLSessionTask) -> Ticket? {
        task.taskDescription.flatMap { try? JSONDecoder().decode(Ticket.self, from: Data($0.utf8)) }
    }

    private func stored() -> [Note] {
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        let notes = names.filter { $0.hasSuffix(".json") }.compactMap { read(folder.appending(path: $0)) }
            .filter { names.contains(file(for: $0.ticket).lastPathComponent) }
        // Whatever has no other half is what is left of a crash.
        let known = Set(notes.flatMap { [note(for: $0.ticket), file(for: $0.ticket)] }.map(\.lastPathComponent))
        for name in names.subtracting(known) { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
        return notes
    }

    /// Whether it is what was promised, and an app at all.
    private func check(_ ticket: Ticket) {
        continuation.yield(.checking(ticket))
        Task.detached(priority: .userInitiated) { [self] in
            do {
                if let expected = ticket.sha256, try Self.hash(file(for: ticket)) != expected {
                    throw Problem.differentFile
                }
                let handle = try FileHandle(forReadingFrom: file(for: ticket))
                defer { try? handle.close() }
                let start = try handle.read(upToCount: 300) ?? Data()
                // Every IPA is a ZIP archive, and all of those start like this. The second one is from `zip -s`, which
                // could have split it.
                guard start.starts(with: "PK\u{3}\u{4}".utf8) || start.starts(with: "PK\u{7}\u{8}".utf8)
                else { throw start.isWebPage ? Problem.webPage : .notAnApp }
                continuation.yield(.finished(ticket))
            } catch {
                remove(ticket)
                continuation.yield(.failed(
                    ticket, error as? Problem ?? .cannotStore(error.localizedDescription)
                ))
            }
        }
    }

    static func hash(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let piece = try autoreleasepool(invoking: { try handle.read(upToCount: 1 << 20) }), !piece.isEmpty {
            hash.update(data: piece)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension Downloader: URLSessionDownloadDelegate {
    public func urlSession(
        _: URLSession, downloadTask task: URLSessionDownloadTask, didWriteData _: Int64,
        totalBytesWritten received: Int64, totalBytesExpectedToWrite expected: Int64
    ) {
        guard let ticket = Self.ticket(of: task) else { return }
        continuation.yield(.progress(ticket, received: received, expected: expected > 0 ? expected : ticket.size))
    }

    public func urlSession(_: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let ticket = Self.ticket(of: task) else { return }
        // Pages that say "not found" get downloaded as well. And 206 is what the last answer says when the connection
        // broke, and iOS asked for the rest on its own.
        if let status = (task.response as? HTTPURLResponse)?.statusCode, ![200, 206].contains(status) {
            state.withLock { $0.reasons[ticket.id] = .refused(status: status) }
            return
        }
        // The file is only there until this returns.
        do {
            try write(Note(ticket: ticket))
            try FileManager.default.moveItem(at: location, to: file(for: ticket))
        } catch {
            remove(ticket)
            state.withLock { $0.reasons[ticket.id] = .cannotStore(error.localizedDescription) }
        }
    }

    public func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let ticket = Self.ticket(of: task) else { return }
        if let reason = state.withLock({ $0.reasons.removeValue(forKey: ticket.id) }) {
            // It can have arrived in the moment before.
            if reason == .cancelled { remove(ticket) }
            continuation.yield(.failed(ticket, reason))
        } else if let error {
            continuation.yield(.failed(ticket, Problem(error)))
        } else {
            check(ticket)
        }
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        state.withLock { state in
            defer { state.whenIdle = nil }
            state.isIdle = state.whenIdle == nil
            return state.whenIdle
        }?()
    }
}
