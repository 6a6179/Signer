import Foundation
import Synchronization

/// Gets the file of a repo.
public struct RepoFetcher: Sendable {
    public struct Answer: Sendable {
        /// As it came, which is what gets stored. A later version of the app may read more out of it.
        public var file: Data
        public var repo: Repo
        /// The server's name for this version of the file.
        public var tag: String?

        public init(file: Data, repo: Repo, tag: String?) {
            self.file = file
            self.repo = repo
            self.tag = tag
        }
    }

    /// The largest ones in use have about 11 MB. Each one gets read on every start, which takes many times its size in
    /// memory.
    static let limit = 24 << 20

    private let session: URLSession
    private let limit: Int

    public init() {
        self.init(configuration: .ephemeral, limit: Self.limit)
    }

    init(configuration: URLSessionConfiguration, limit: Int) {
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 180
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
        self.limit = limit
    }

    /// Nil when the repo is still the one that `tag` belongs to.
    public func fetch(_ address: URL, unless tag: String? = nil) async throws(RepoProblem) -> Answer? {
        var request = URLRequest(url: address)
        if let tag { request.setValue(tag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await session.load(request, upTo: limit)
        if response.statusCode == 304, tag != nil { return nil }
        guard response.statusCode == 200 else { throw .refused(status: response.statusCode) }
        return try await Answer(
            file: data, repo: Self.read(data, from: address), tag: response.value(forHTTPHeaderField: "ETag")
        )
    }

    /// Reads a file that was fetched before.
    public static func read(_ file: Data, from address: URL) async throws(RepoProblem) -> Repo {
        try await Desk.shared.read(file, from: address)
    }

    /// Reading a large one takes hundreds of megabytes for a moment, so they wait in line for that.
    private actor Desk {
        static let shared = Desk()

        func read(_ file: Data, from address: URL) throws(RepoProblem) -> Repo {
            try RepoReader.repo(from: file, at: address)
        }
    }
}
