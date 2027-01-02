import Foundation

/// Records that each have a folder of their own, with a JSON file about it and whatever else belongs to it.
///
/// One broken record costs nothing but itself, and nothing gets deleted because it could not be read.
public struct RecordFolder<Record: Codable & Sendable & Identifiable>: Sendable where Record.ID == UUID {
    private let folder: URL

    /// Apps are large and can be had again, so a backup should not contain them.
    public init(_ folder: URL, isBackedUp: Bool = false) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var folder = folder, values = URLResourceValues()
        values.isExcludedFromBackup = !isBackedUp
        try folder.setResourceValues(values)
        self.folder = folder
    }

    /// Where a file that belongs to a record is, whether it exists or not.
    public func file(_ name: String, of id: UUID) -> URL {
        folder.appending(path: id.uuidString, directoryHint: .isDirectory).appending(path: name)
    }

    /// How many bytes there are in all the files of a record.
    public func size(of id: UUID) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        let files = FileManager.default.enumerator(
            at: folder.appending(path: id.uuidString, directoryHint: .isDirectory), includingPropertiesForKeys: Array(keys)
        )
        return (files?.compactMap { $0 as? URL } ?? []).reduce(0) { sum, file in
            let values = try? file.resourceValues(forKeys: keys)
            return sum + Int64(values?.isRegularFile == true ? values?.fileSize ?? 0 : 0)
        }
    }

    private func note(of id: UUID) -> URL { file("record.json", of: id) }

    /// Everything there is, and how many records could not be read. Clears away what an interrupted change left behind.
    public func load() -> (records: [Record], unreadable: Int) {
        var records: [Record] = [], unreadable = 0
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard !name.hasPrefix(Self.unfinished) else {
                try? FileManager.default.removeItem(at: folder.appending(path: name))
                continue
            }
            guard let id = UUID(uuidString: name) else { continue }
            if let data = try? Data(contentsOf: note(of: id)), let record = try? JSONDecoder().decode(
                   Record.self,
                   from: data
               ),
               record.id == id {
                records.append(record)
            } else {
                unreadable += 1
            }
        }
        return (records, unreadable)
    }

    /// `prepare` puts the record's files into its new folder. If anything goes wrong it is as if nothing had happened.
    public func add(_ record: Record, prepare: (URL) throws -> Void = { _ in }) throws {
        let new = folder.appending(path: Self.unfinished + record.id.uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
            try prepare(new)
            try JSONEncoder().encode(record).write(to: new.appending(path: "record.json"))
            try FileManager.default.moveItem(at: new, to: folder.appending(path: record.id.uuidString))
        } catch {
            try? FileManager.default.removeItem(at: new)
            throw error
        }
    }

    /// Gives a record new files. `prepare` puts them into its new folder, and can take what it still needs from the old
    /// one, as long as it leaves that as it is. The two folders change places in one step, so there is never a mix.
    public func replace(_ record: Record, prepare: (_ new: URL, _ old: URL) throws -> Void) throws {
        let old = folder.appending(path: record.id.uuidString, directoryHint: .isDirectory)
        let new = folder.appending(path: Self.unfinished + UUID().uuidString, directoryHint: .isDirectory)
        // Afterwards the old one is in there.
        defer { try? FileManager.default.removeItem(at: new) }
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try prepare(new, old)
        try JSONEncoder().encode(record).write(to: new.appending(path: "record.json"))
        guard renamex_np(new.path, old.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
    }

    public func save(_ record: Record) throws {
        try JSONEncoder().encode(record).write(to: note(of: record.id), options: .atomic)
    }

    public func remove(_ id: UUID) throws {
        // Out of sight in one step. If deleting all of it does not finish, `load` does the rest.
        let old = folder.appending(path: Self.unfinished + UUID().uuidString)
        try FileManager.default.moveItem(at: folder.appending(path: id.uuidString), to: old)
        try? FileManager.default.removeItem(at: old)
    }

    private static var unfinished: String { ".unfinished-" }
}
