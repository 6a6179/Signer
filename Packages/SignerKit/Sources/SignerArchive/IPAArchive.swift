import Foundation
import SignerStrings
import Synchronization
import ZIPFoundation

/// Unpacks IPAs and packs them again.
///
/// An IPA can come from anywhere, so nothing in it is believed: not the paths, not the sizes, not that a file is there
/// only once. Links are made after everything else, so that nothing can be written through one.
public enum IPAArchive {
    public enum Problem: Error, Equatable {
        case unreadable
        case noApp
        case unsafePath(String)
        case duplicate(String)
        case damaged(String)
        case tooManyFiles
        case notEnoughSpace(needed: Int64, free: Int64)
    }

    /// The largest apps there are have about a third of this.
    private static let mostFiles = 300_000
    /// What has to stay free on the device, so that it does not come to a halt with a full disk.
    private static let spareSpace: Int64 = 500 << 20

    private struct Item: @unchecked Sendable {
        /// An entry is a copy of what the archive's table of contents says, and does not change.
        var entry: Entry
        /// Inside the app.
        var path: String
        var size: Int64
    }

    /// Hands every item to one worker.
    private final class Queue: Sendable {
        private let items: Mutex<ArraySlice<Item>>

        init(_ items: [Item]) { self.items = Mutex(items[...]) }

        func next() -> Item? { items.withLock { $0.popFirst() } }
    }

    // MARK: - Unpacking

    /// Unpacks the app into `folder`, which must not have anything in it, and gives back where the app is. Only the app
    /// is unpacked. The other things that can be in an IPA are of no use on a device.
    ///
    /// `only` picks files by their path in the app, for a look at a few of them; links are left out then. An app that is
    /// going to be packed again takes its space twice, which is better known now than after all the work. `free` is how
    /// much space there is; leave it out to look. `progress` goes from 0 to 1, from any thread.
    public static func unpack(
        _ file: URL, into folder: URL, only: (@Sendable (String) -> Bool)? = nil, toPackAgain: Bool = false,
        free: Int64? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> URL {
        var (name, files, links, directories) = try contents(of: file)
        if let only {
            files.removeAll { !only($0.path) }
            links = []
            directories = Set(files.map { $0.path.pathParts.dropLast().joined(separator: "/") }.filter { !$0.isEmpty })
        }
        let app = folder.appending(path: name, directoryHint: .isDirectory)

        var total: Int64 = 0
        for item in files {
            let (sum, overflow) = total.addingReportingOverflow(item.size)
            // More than there is on any device cannot be true.
            guard !overflow, sum < 1 << 50 else { throw Problem.damaged(item.path) }
            total = sum
        }
        let available = free ?? freeSpace(at: folder)
        let needed = total * (toPackAgain ? 2 : 1) + spareSpace
        guard needed <= available else { throw Problem.notEnoughSpace(needed: needed, free: available) }

        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
        for directory in directories.sorted() {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(
                at: app.appending(path: directory), withIntermediateDirectories: true
            )
        }
        let root = Darwin.open(app.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard root >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(root) }

        // The largest first, so that no worker is left alone with a big one at the end.
        let queue = Queue(files.sorted { $0.size > $1.size })
        let done = Mutex<Int64>(0), sum = total
        let advance: @Sendable (Int64) -> Void = { count in
            let now = done.withLock { done in
                done += count
                return done
            }
            progress(min(1, Double(now) / Double(max(1, sum))))
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0 ..< min(4, ProcessInfo.processInfo.activeProcessorCount) {
                group.addTask {
                    // Each worker reads the file through a handle of its own.
                    let archive = try open(file)
                    while let item = queue.next() {
                        try Task.checkCancellation()
                        try extract(item, from: archive, into: root, advance)
                    }
                }
            }
            try await group.waitForAll()
        }

        let archive = try open(file)
        for link in links { try makeLink(link, from: archive, in: app) }
        for link in links { try check(link: link.path, in: app, root) }
        progress(1)
        return app
    }

    private static func open(_ file: URL) throws(Problem) -> Archive {
        guard let archive = try? Archive(url: file, accessMode: .read, pathEncoding: nil) else { throw .unreadable }
        return archive
    }

    private static func contents(
        of file: URL
    ) throws(Problem) -> (name: String, files: [Item], links: [Item], directories: Set<String>) {
        var name: String?
        var files: [Item] = [], links: [Item] = [], directories: Set<String> = []
        for entry in try open(file) {
            let path = path(of: entry)
            var parts = path.pathParts
            if parts.last?.isEmpty == true { parts.removeLast() }
            guard parts.first == "Payload", parts.count >= 2, parts[1].hasSuffix(".app") else {
                // Whatever is not in the app stays packed, so its name does not matter. A name that tries to get out of
                // the archive says enough about the rest of it, though.
                if path.isAbsolutePath || parts.contains("..") { throw .unsafePath(path) }
                continue
            }
            guard parts.allSatisfy(\.isFileName), path.utf8.count < 1024, parts[1] != ".app" else {
                throw .unsafePath(path)
            }
            guard name == nil || name == parts[1] else { throw .noApp }
            name = parts[1]

            let inside = Array(parts.dropFirst(2))
            for end in 0 ..< max(0, inside.count - 1) { directories.insert(inside[...end].joined(separator: "/")) }
            guard !inside.isEmpty else { continue }
            guard let size = Int64(exactly: entry.uncompressedSize) else { throw .damaged(path) }
            let item = Item(entry: entry, path: inside.joined(separator: "/"), size: size)
            switch entry.type {
            case .directory: directories.insert(item.path)
            case .file: files.append(item)
            case .symlink: links.append(item)
            }
            guard files.count + links.count + directories.count <= mostFiles else { throw .tooManyFiles }
        }
        guard let name, !files.isEmpty else { throw .noApp }
        return (name, files, links, directories)
    }

    /// Archives have a mark for names in UTF-8, which many tools forget to set. Without it the standard says that a name
    /// is in the character set of the first PCs, and that turns every accent into something else.
    private static func path(of entry: Entry) -> String {
        let name = entry.path(using: .utf8)
        return name.isEmpty ? entry.path : name
    }

    /// `root` is the folder of the app, opened. The system itself then makes sure that nothing ends up outside of it.
    private static func extract(
        _ item: Item, from archive: Archive, into root: Int32, _ advance: @Sendable (Int64) -> Void
    ) throws {
        // Only the right to run is taken over. The owner can always read and write, whatever the archive says.
        let runs = (item.entry.fileAttributes[.posixPermissions] as? NSNumber).map { $0.uint16Value & 0o111 != 0 } ?? false
        // It has to be a new file. If there is one already, the archive has two of the same name.
        let descriptor = openat(
            root, item.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_RESOLVE_BENEATH, runs ? 0o755 : 0o644
        )
        guard descriptor >= 0 else {
            switch errno {
            case EEXIST, EISDIR: throw Problem.duplicate(item.path)
            case ENOTCAPABLE, ELOOP: throw Problem.unsafePath(item.path)
            default: throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
        }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? output.close() }

        var written: Int64 = 0
        do {
            _ = try archive.extract(item.entry, bufferSize: 1 << 18) { piece in
                try Task.checkCancellation()
                written += Int64(piece.count)
                // The size it claims was checked against the free space. More than that is a lie.
                guard written <= item.size else { throw Problem.damaged(item.path) }
                do { try output.write(contentsOf: piece) } catch { throw CannotWrite(reason: error) }
                advance(Int64(piece.count))
            }
        } catch let error as CannotWrite {
            throw error.reason
        } catch let error where error is Problem || error is CancellationError {
            throw error
        } catch {
            // What is left are the many ways of the zip library to say that the contents make no sense.
            throw Problem.damaged(item.path)
        }
        guard written == item.size else { throw Problem.damaged(item.path) }
    }

    /// Keeps a full disk apart from a broken archive.
    private struct CannotWrite: Error {
        var reason: any Error
    }

    private static func makeLink(_ item: Item, from archive: Archive, in app: URL) throws {
        guard item.size > 0, item.size < 1024 else { throw Problem.damaged(item.path) }
        var data = Data()
        do {
            _ = try archive.extract(item.entry) { piece in
                data.append(piece)
                if data.count > 1024 { throw Problem.damaged(item.path) }
            }
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem.damaged(item.path)
        }
        guard let target = String(data: data, encoding: .utf8), !target.isAbsolutePath, !target.contains("\0") else {
            throw Problem.unsafePath(item.path)
        }
        let place = app.appending(path: item.path)
        guard symlink(target, place.path) == 0 else {
            throw errno == EEXIST ? Problem.duplicate(item.path) : POSIXError(.init(rawValue: errno) ?? .EIO)
        }
    }

    /// A link may only lead to something in the app, and not leave it on the way there either. It can go through other
    /// links, so that only shows once all of them have been made.
    private static func check(link path: String, in app: URL, _ root: Int32) throws {
        try Task.checkCancellation()
        // The system can tell by itself, but only for links that lead to something.
        if faccessat(root, path, F_OK, AT_RESOLVE_BENEATH) != 0, errno == ENOTCAPABLE { throw Problem.unsafePath(path) }
        var place = path.pathParts, rest = [place.removeLast()][...], links = 0
        while let part = rest.popFirst() {
            if part.isEmpty || part == "." { continue }
            guard part != ".." else {
                guard place.popLast() != nil else { throw Problem.unsafePath(path) }
                continue
            }
            place.append(part)
            let step = app.appending(path: place.joined(separator: "/")).path
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: step) else { continue }
            links += 1
            // As many as the system follows before it gives up.
            guard links <= 32 else { throw Problem.unsafePath(path) }
            // Signing puts folders in the place of some links. From there, a way up would lead somewhere else than now.
            guard !rest.contains("..") else { throw Problem.unsafePath(path) }
            place.removeLast()
            rest = target.pathParts[...] + rest
        }
    }

    /// The files in an app, by their path in it.
    public static func paths(in file: URL) throws -> [String] { try contents(of: file).files.map(\.path) }

    /// Reads small files without unpacking anything, by their path in the app. `limit` is for all of them together.
    public static func read(
        _ file: URL, where wanted: (String) -> Bool, limit: Int = 8 << 20
    ) throws -> [String: Data] {
        let archive = try open(file)
        var found: [String: Data] = [:], room = Int64(limit)
        for item in try contents(of: file).files where wanted(item.path) {
            guard item.size <= room else { throw Problem.damaged(item.path) }
            room -= item.size
            guard try found.updateValue(read(item, from: archive), forKey: item.path) == nil else {
                throw Problem.duplicate(item.path)
            }
        }
        return found
    }

    /// The largest of the files that are wanted and have no more than `limit`. Only that one is read.
    public static func readLargest(in file: URL, where wanted: (String) -> Bool, limit: Int) throws -> Data? {
        let items = try contents(of: file).files.filter { $0.size <= limit && wanted($0.path) }
        return try items.max { $0.size < $1.size }.map { try read($0, from: open(file)) }
    }

    private static func read(_ item: Item, from archive: Archive) throws(Problem) -> Data {
        var data = Data()
        do {
            _ = try archive.extract(item.entry) { piece in
                data.append(piece)
                if data.count > item.size { throw Problem.damaged(item.path) }
            }
        } catch {
            throw .damaged(item.path)
        }
        return data
    }

    public static func freeSpace(at folder: URL) -> Int64 {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    // MARK: - Packing

    /// Packs an app into an IPA. The files go in as they are, because iOS unpacks them again right away on the same
    /// device, and compressing would only take time. `free` is how much space there is; leave it out to look.
    public static func pack(
        _ app: URL, into file: URL, free: Int64? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(
            at: app, includingPropertiesForKeys: Array(keys), options: [.producesRelativePathURLs]
        ) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: app.path]) }
        var items: [(path: String, size: Int64)] = []
        var total: Int64 = 0
        while let url = walk.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: keys)
            // Folders come along by themselves with what is in them, except for the empty ones.
            if values.isDirectory == true, values.isSymbolicLink != true {
                guard try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty else { continue }
            }
            let size = Int64(values.fileSize ?? 0)
            items.append((url.relativePath, size))
            total += size
        }
        items.sort { $0.path < $1.path }
        let available = free ?? freeSpace(at: file.deletingLastPathComponent())
        guard total < available else { throw Problem.notEnoughSpace(needed: total, free: available) }

        do {
            let archive = try Archive(url: file, accessMode: .create, pathEncoding: nil)
            var done: Int64 = 0
            for item in items {
                try Task.checkCancellation()
                try autoreleasepool {
                    try archive.addEntry(
                        with: "Payload/\(app.lastPathComponent)/\(item.path)", fileURL: app.appending(path: item.path),
                        compressionMethod: .none, bufferSize: 1 << 20
                    )
                }
                done += item.size
                progress(Double(done) / Double(max(1, total)))
            }
        } catch let error where error is Data.DataError || error is Archive.ArchiveError {
            // With files of our own a full disk is all that can be wrong, and the library has many words for that.
            throw POSIXError(.ENOSPC)
        }
        // The library does not say when only the last bytes had no space any more.
        guard isComplete(file, count: items.count) else { throw POSIXError(.ENOSPC) }
        progress(1)
    }

    /// Whether everything is there that should be. The list of what is in an archive stands at its end.
    static func isComplete(_ file: URL, count: Int) -> Bool {
        (try? open(file))?.reduce(0) { sum, _ in sum + 1 } == count
    }
}
