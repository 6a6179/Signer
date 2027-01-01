import Foundation
@testable import SignerArchive
import Testing
import ZIPFoundation

@Suite(.timeLimit(.minutes(1)))
struct IPAArchiveTests {
    final class Folder {
        let url: URL

        init() throws {
            url = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        func callAsFunction(_ path: String) -> URL { url.appending(path: path) }
    }

    /// The kind of an entry is a plain enumeration, which the library does not say in Swift's terms.
    struct Piece: @unchecked Sendable {
        var path: String
        var data: Data
        var type = Entry.EntryType.file
        var permissions: UInt16 = 0o644

        init(_ path: String, _ text: String = "x", type: Entry.EntryType = .file, permissions: UInt16 = 0o644) {
            self.path = path
            data = Data(text.utf8)
            self.type = type
            self.permissions = permissions
        }
    }

    private func write(_ pieces: [Piece], to url: URL) throws {
        let archive = try Archive(url: url, accessMode: .create, pathEncoding: nil)
        for piece in pieces {
            try archive.addEntry(
                with: piece.path, type: piece.type, uncompressedSize: Int64(piece.data.count),
                permissions: piece.permissions, compressionMethod: .deflate
            ) { position, size in piece.data.subdata(in: Int(position) ..< Int(position) + size) }
        }
    }

    private let info = Piece("Payload/A.app/Info.plist")

    /// For Swift this is one name without a slash, because the marks next to the slashes melt into them. For the system
    /// it is a way up, through a folder and out of it again.
    private static let up = "../\u{301}\u{600}/.."

    @Test func unpacksTheAppOnly() async throws {
        let folder = try Folder()
        try write([
            info, Piece("Payload/A.app/A", "program", permissions: 0o755), Piece("Payload/A.app/deep/er/file", "deep"),
            Piece("Payload/A.app/empty/", "", type: .directory), Piece("Payload/A.app/nothing", ""),
            Piece("Payload/A.app/deep/link", "er/file", type: .symlink),
            Piece("Payload/A.app/up", "deep/../deep/er", type: .symlink), Piece("Payload/A.app/ünï 🎉"),
            Piece("Payload/A.app/locked", permissions: 0o000), Piece("iTunesMetadata.plist"), Piece("SwiftSupport/x.dylib"),
        ], to: folder("a.ipa"))
        let app = try await IPAArchive.unpack(folder("a.ipa"), into: folder.url)
        #expect(app.lastPathComponent == "A.app")

        let files = FileManager.default
        #expect(try String(contentsOf: app.appending(path: "deep/link"), encoding: .utf8) == "deep")
        #expect(try files.destinationOfSymbolicLink(atPath: app.appending(path: "up").path) == "deep/../deep/er")
        #expect(files.isExecutableFile(atPath: app.appending(path: "A").path))
        #expect(!files.isExecutableFile(atPath: app.appending(path: "Info.plist").path))
        #expect(files.isReadableFile(atPath: app.appending(path: "locked").path))
        #expect(files.fileExists(atPath: app.appending(path: "ünï 🎉").path))
        #expect(files.fileExists(atPath: app.appending(path: "empty").path))
        #expect(try Set(files.contentsOfDirectory(atPath: folder.url.path)) == ["a.ipa", "A.app"])
    }

    @Test(arguments: [
        [Piece("Payload/A.app/../../evil")], [Piece("../evil")], [Piece("/evil")], [Piece("Payload/A.app/x/../../../evil")],
        [Piece("Payload/A.app//evil")], [Piece("Payload/A.app/./evil")], [Piece("Payload/../A.app/x")],
        // A link that leads out, by itself and as the way for something else.
        [Piece("Payload/A.app/link", "../..", type: .symlink)],
        [Piece("Payload/A.app/link", "/etc", type: .symlink)],
        [Piece("Payload/A.app/a/link", "../../x", type: .symlink)],
        [Piece("Payload/A.app/link", "a/../../..", type: .symlink)],
        // Each of these looks harmless by itself. One after the other they climb out, and the last one is a file that
        // Signer writes to.
        [
            Piece("Payload/A.app/a", ".", type: .symlink), Piece("Payload/A.app/b", "a/..", type: .symlink),
            Piece("Payload/A.app/c", "b/evil", type: .symlink),
        ],
        // The same with a folder that is only there because of another link.
        [
            Piece("Payload/A.app/deep/er/file"), Piece("Payload/A.app/short", "deep/er", type: .symlink),
            Piece("Payload/A.app/x", "short/../../../evil", type: .symlink),
        ],
        // Fine for now. Signing puts a folder in the place of the first one, though, and the second one climbs out then.
        [
            Piece("Payload/A.app/_CodeSignature", "a/b/c/d/e", type: .symlink),
            Piece("Payload/A.app/x", "_CodeSignature/../../../../../evil", type: .symlink),
        ],
        // Links that lead nowhere yet count too, since something could be put there later.
        [Piece("Payload/A.app/a", "b", type: .symlink), Piece("Payload/A.app/b", "a", type: .symlink)],
        [Piece("Payload/A.app/\(up)/evil")], [Piece("Payload/A.app/\(up)/\(up)/evil")], [Piece("/\u{301}evil")],
        [Piece("Payload/A.app/link", up, type: .symlink)], [Piece("Payload/A.app/link", "/\u{301}etc", type: .symlink)],
        [
            Piece("Payload/A.app/z/\u{301}/file"),
            Piece("Payload/A.app/z/d/link", "../\u{301}/../../..", type: .symlink),
        ],
    ])
    func refusesToLeaveTheFolder(pieces: [Piece]) async throws {
        let folder = try Folder()
        try write([info] + pieces, to: folder("a.ipa"))
        try FileManager.default.createDirectory(at: folder("out/in"), withIntermediateDirectories: true)
        await #expect(throws: IPAArchive.Problem.self) {
            _ = try await IPAArchive.unpack(folder("a.ipa"), into: folder("out/in"))
        }
        let found = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path)
        #expect(found.filter { !$0.hasPrefix("out/in/A.app") }.sorted() == ["a.ipa", "out", "out/in"])
    }

    /// Strange names are fine as long as they stay in the app.
    @Test func keepsNamesWithMarks() async throws {
        let folder = try Folder()
        try write([
            info, Piece("Payload/A.app/a/\u{301}b", "one"), Piece("Payload/A.app/c\u{600}/d", "two"),
            Piece("Payload/A.app/a/link", "../c\u{600}/d", type: .symlink),
        ], to: folder("a.ipa"))
        let app = try await IPAArchive.unpack(folder("a.ipa"), into: folder.url)
        #expect(try FileManager.default.contentsOfDirectory(atPath: app.path).sorted() == ["Info.plist", "a", "c\u{600}"])
        #expect(try String(contentsOf: app.appending(path: "a/link"), encoding: .utf8) == "two")
        try await IPAArchive.pack(app, into: folder("b.ipa"))
        #expect(try IPAArchive.paths(in: folder("b.ipa")).sorted() == ["Info.plist", "a/\u{301}b", "c\u{600}/d"])
    }

    @Test(arguments: [
        [Piece("Payload/A.app/same"), Piece("Payload/A.app/same")],
        [Piece("Payload/A.app/x", "deep", type: .symlink), Piece("Payload/A.app/x/file")],
        [Piece("Payload/A.app/x"), Piece("Payload/A.app/x/file")],
        [Piece("Payload/B.app/Info.plist")],
    ])
    func refusesWhatCannotBe(pieces: [Piece]) async throws {
        let folder = try Folder()
        try write([info] + pieces, to: folder("a.ipa"))
        await #expect(throws: (any Error).self) { _ = try await IPAArchive.unpack(folder("a.ipa"), into: folder.url) }
    }

    @Test func looksAtTheSpaceFirst() async throws {
        let folder = try Folder()
        try write([info, Piece("Payload/A.app/zeros", String(repeating: "0", count: 50 << 20))], to: folder("a.ipa"))
        // Fifty megabytes that pack into fifty kilobytes.
        await #expect(throws: IPAArchive.Problem.notEnoughSpace(needed: (550 << 20) + 1, free: 540 << 20)) {
            _ = try await IPAArchive.unpack(folder("a.ipa"), into: folder.url, free: 540 << 20)
        }
        await #expect(throws: IPAArchive.Problem.notEnoughSpace(needed: (600 << 20) + 2, free: 590 << 20)) {
            _ = try await IPAArchive.unpack(folder("a.ipa"), into: folder.url, toPackAgain: true, free: 590 << 20)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["a.ipa"])
        let app = try await IPAArchive.unpack(folder("a.ipa"), into: folder.url, free: 590 << 20)
        await #expect(throws: IPAArchive.Problem.notEnoughSpace(needed: (50 << 20) + 1, free: 50 << 20)) {
            try await IPAArchive.pack(app, into: folder("b.ipa"), free: 50 << 20)
        }
        #expect(!FileManager.default.fileExists(atPath: folder("b.ipa").path))
    }

    @Test func readsOnlySmallFiles() throws {
        let folder = try Folder(), large = String(repeating: "0", count: 5 << 20)
        try write([
            info, Piece("Payload/A.app/one", large), Piece("Payload/A.app/two", large + "0"), Piece("Payload/A.app/x", "x"),
        ], to: folder("a.ipa"))
        #expect(try IPAArchive.read(folder("a.ipa"), where: { $0 == "one" || $0 == "x" }).keys.sorted() == ["one", "x"])
        // Each of them is small enough, and both together are not.
        #expect(throws: IPAArchive.Problem.damaged("two")) { try IPAArchive.read(folder("a.ipa"), where: { _ in true }) }
        try write([info, Piece("Payload/A.app/same"), Piece("Payload/A.app/same")], to: folder("twice.ipa"))
        #expect(throws: IPAArchive.Problem.duplicate("same")) {
            try IPAArchive.read(folder("twice.ipa"), where: { $0 == "same" })
        }
        func largest(_ limit: Int) throws -> Int? {
            try IPAArchive.readLargest(in: folder("a.ipa"), where: { $0 != "Info.plist" }, limit: limit)?.count
        }
        #expect(try [5 << 20 + 1, 5 << 20, 1, 0].map(largest) == [5 << 20 + 1, 5 << 20, 1, nil])
    }

    /// A limit on the size of files does what a full disk does. It is for a whole process, so this one gets its own.
    @Test func saysWhenTheDiskIsFull() async {
        await #expect(processExitsWith: .success) {
            let folder = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
            let app = folder.appending(path: "A.app", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            for name in ["a", "b", "c"] { try Data(count: 100_000).write(to: app.appending(path: name)) }
            let whole = folder.appending(path: "whole.ipa")
            try await IPAArchive.pack(app, into: whole)
            let size = try #require(whole.resourceValues(forKeys: [.fileSizeKey]).fileSize)

            signal(SIGXFSZ, SIG_IGN)
            for room in [size - 1, size - 10, size - 40, size - 200, size / 2] {
                var limit = rlimit()
                getrlimit(RLIMIT_FSIZE, &limit)
                limit.rlim_cur = rlim_t(room)
                setrlimit(RLIMIT_FSIZE, &limit)
                var problem: (any Error)?
                do { try await IPAArchive.pack(app, into: folder.appending(path: "\(room).ipa")) } catch { problem = error }
                limit.rlim_cur = limit.rlim_max
                setrlimit(RLIMIT_FSIZE, &limit)
                #expect((problem as? POSIXError)?.code == .ENOSPC, "\(room) of \(size): \(String(describing: problem))")
            }
        }
    }

    /// What an IPA looks like when the disk was full for its last bytes. iOS would only say that it cannot install it.
    @Test func noticesWhenTheEndIsMissing() throws {
        let folder = try Folder()
        try write([info, Piece("Payload/A.app/file", "contents")], to: folder("a.ipa"))
        #expect(IPAArchive.isComplete(folder("a.ipa"), count: 2) && !IPAArchive.isComplete(folder("a.ipa"), count: 3))
        let whole = try Data(contentsOf: folder("a.ipa"))
        for missing in 1 ... whole.count {
            try whole.dropLast(missing).write(to: folder("short.ipa"))
            #expect(!IPAArchive.isComplete(folder("short.ipa"), count: 2), "\(missing)")
        }
    }

    /// Changes the size in both of the places where the archive has it.
    @Test func noticesWrongSizes() async throws {
        let folder = try Folder()
        let contents = String(repeating: "something that is long enough. ", count: 400)
        try write([info, Piece("Payload/A.app/file", contents)], to: folder("a.ipa"))
        let original = try Data(contentsOf: folder("a.ipa"))
        let size = withUnsafeBytes(of: UInt32(contents.utf8.count).littleEndian) { Data($0) }
        for claimed in [1, 100, 12000, 13000, 1 << 24] as [UInt32] {
            var changed = original
            let lie = withUnsafeBytes(of: claimed.littleEndian) { Data($0) }
            while let range = changed.range(of: size) { changed.replaceSubrange(range, with: lie) }
            try changed.write(to: folder("lie.ipa"))
            try? FileManager.default.removeItem(at: folder("A.app"))
            await #expect(throws: (any Error).self, "\(claimed)") {
                _ = try await IPAArchive.unpack(folder("lie.ipa"), into: folder.url)
            }
        }
    }

    @Test func survivesDamage() async throws {
        let folder = try Folder()
        try write([
            info, Piece("Payload/A.app/file", String(repeating: "contents ", count: 50)),
            Piece("Payload/A.app/link", "file", type: .symlink),
        ], to: folder("a.ipa"))
        let original = try Data(contentsOf: folder("a.ipa"))
        for position in stride(from: 0, to: original.count, by: 3) {
            var changed = original
            changed[position] = changed[position] ^ 0xFF
            try changed.write(to: folder("broken.ipa"))
            try FileManager.default.createDirectory(at: folder("out"), withIntermediateDirectories: true)
            _ = try? await IPAArchive.unpack(folder("broken.ipa"), into: folder("out"))
            _ = try? IPAInfo(contentsOf: folder("broken.ipa"))
            try FileManager.default.removeItem(at: folder("out"))
        }
        for length in stride(from: 0, to: original.count, by: 97) {
            try original.prefix(length).write(to: folder("short.ipa"))
            await #expect(throws: (any Error).self) {
                _ = try await IPAArchive.unpack(folder("short.ipa"), into: folder("nowhere"))
            }
        }
    }

    @Test func readsNamesWithoutTheMarkForUTF8() async throws {
        let folder = try Folder()
        try write([info, Piece("Payload/A.app/Zoë")], to: folder("a.ipa"))
        // The mark is a bit in the seventh byte of an entry, and in the ninth of its line in the table of contents.
        var data = try Data(contentsOf: folder("a.ipa"))
        for (start, offset) in [("PK\u{3}\u{4}", 7), ("PK\u{1}\u{2}", 9)] {
            var from = data.startIndex
            while let range = data.range(of: Data(start.utf8), in: from ..< data.endIndex) {
                data[range.lowerBound + offset] &= ~0x08
                from = range.upperBound
            }
        }
        try data.write(to: folder("b.ipa"))
        let app = try await IPAArchive.unpack(folder("b.ipa"), into: folder.url)
        #expect(FileManager.default.fileExists(atPath: app.appending(path: "Zoë").path))
    }

    @Test func packsWhatItUnpacked() async throws {
        let folder = try Folder()
        try write([
            info, Piece("Payload/A.app/A", "program", permissions: 0o755), Piece("Payload/A.app/deep/er/file", "deep"),
            Piece("Payload/A.app/empty/", "", type: .directory), Piece("Payload/A.app/deep/link", "er/file", type: .symlink),
            Piece("Payload/A.app/ünï 🎉"), Piece("Payload/A.app/nothing", ""),
        ], to: folder("a.ipa"))
        let app = try await IPAArchive.unpack(folder("a.ipa"), into: folder.url)
        try await IPAArchive.pack(app, into: folder("b.ipa"))
        // Another tool has to be able to read it, and get the same.
        try FileManager.default.createDirectory(at: folder("theirs"), withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(filePath: "/usr/bin/unzip")
        unzip.arguments = ["-q", folder("b.ipa").path, "-d", folder("theirs").path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
        let compare = Process()
        compare.executableURL = URL(filePath: "/usr/bin/diff")
        compare.arguments = ["-r", "--no-dereference", app.path, folder("theirs/Payload/A.app").path]
        try compare.run()
        compare.waitUntilExit()
        #expect(compare.terminationStatus == 0)
        #expect(FileManager.default.isExecutableFile(atPath: folder("theirs/Payload/A.app/A").path))
    }
}
