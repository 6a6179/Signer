import Foundation
import SignerRepos

/// A repo somebody added. Its file lies next to it, so that there is something to show without a connection.
public struct SavedRepo: Sendable, Codable, Equatable, Identifiable {
    public let id: UUID
    public var address: URL
    public var added: Date
    public var fetched: Date?
    /// The server's name for the version of the file we have.
    public var tag: String?

    public static let fileName = "repo.json"
}

public extension RecordFolder<SavedRepo> {
    func add(_ answer: RepoFetcher.Answer, from address: URL) throws -> SavedRepo {
        let saved = SavedRepo(id: UUID(), address: address, added: .now, fetched: .now, tag: answer.tag)
        try add(saved) { try answer.file.write(to: $0.appending(path: SavedRepo.fileName)) }
        return saved
    }

    /// Nil when it is broken, and has to be fetched again.
    @concurrent
    func contents(of saved: SavedRepo) async -> Repo? {
        guard let file = try? Data(contentsOf: file(SavedRepo.fileName, of: saved.id)) else { return nil }
        return try? await RepoFetcher.read(file, from: saved.address)
    }

    /// Fetches it again. Gives back nil for the repo when it is still the same.
    @concurrent
    func refresh(_ saved: SavedRepo, with fetcher: RepoFetcher) async throws -> (SavedRepo, Repo?) {
        let answer = try await fetcher.fetch(saved.address, unless: saved.tag)
        var saved = saved
        saved.fetched = .now
        if let answer {
            try answer.file.write(to: file(SavedRepo.fileName, of: saved.id), options: .atomic)
            saved.tag = answer.tag
        }
        try save(saved)
        return (saved, answer?.repo)
    }
}
