import Foundation
import SignerArchive
import Testing
import ZIPFoundation

struct IPAInfoTests {
    /// Writes an archive with these files into a new temporary folder and hands it over.
    private func withArchive<T>(_ files: [(String, Data)], _ body: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "test.ipa")
        let archive = try Archive(url: url, accessMode: .create, pathEncoding: nil)
        for (path, data) in files {
            try archive.addEntry(
                with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate,
            ) { position, size in data.subdata(in: Int(position) ..< Int(position) + size) }
        }
        return try body(url)
    }

    private func plist(_ values: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
    }

    private let complete: [String: Any] = [
        "CFBundleIdentifier": "a.b.c", "CFBundleExecutable": "Thing", "CFBundleName": "Thing",
        "CFBundleDisplayName": "The Thing", "CFBundleShortVersionString": "1.2", "CFBundleVersion": "34",
    ]

    @Test func readsTheApp() throws {
        let files = try [
            ("Payload/Thing.app/Info.plist", plist(complete)),
            ("Payload/Thing.app/embedded.mobileprovision", Data("profile".utf8)),
            // Nested bundles have both files too, and are not what this is about.
            ("Payload/Thing.app/PlugIns/Widget.appex/Info.plist", plist(["CFBundleIdentifier": "a.b.c.widget"])),
            ("Payload/Thing.app/PlugIns/Widget.appex/embedded.mobileprovision", Data("other".utf8)),
        ]
        try withArchive(files) { url in
            let info = try IPAInfo(contentsOf: url)
            #expect(info.bundleID == "a.b.c")
            #expect(info.name == "The Thing")
            #expect(info.version == "1.2")
            #expect(info.build == "34")
            #expect(info.folder == "Payload/Thing.app")
            #expect(info.profile == Data("profile".utf8))
            #expect(info.fileSize > 0)
        }
    }

    @Test func fillsInWhatIsMissing() throws {
        let minimal = try plist(["CFBundleIdentifier": "a.b", "CFBundleExecutable": "Thing", "CFBundleVersion": "7"])
        try withArchive([("Payload/Thing.app/Info.plist", minimal)]) { url in
            let info = try IPAInfo(contentsOf: url)
            #expect(info.name == "Thing")
            #expect(info.version == "7")
            #expect(info.profile == nil)
        }
    }

    @Test func refusesWhatIsNotOneApp() throws {
        let info = try plist(complete)
        let cases: [([(String, Data)], IPAInfo.Problem)] = try [
            ([("readme.txt", Data("hi".utf8))], .noApp),
            ([("Payload/A.app/Info.plist", info), ("Payload/B.app/Info.plist", info)], .noApp),
            ([("payload/A.app/Info.plist", info)], .noApp),
            ([("Payload/A.app/Info.plist", Data("junk".utf8))], .incomplete("Info.plist")),
            ([("Payload/A.app/Info.plist", plist(["CFBundleExecutable": "A"]))], .incomplete("CFBundleIdentifier")),
            ([("Payload/A.app/Info.plist", plist(["CFBundleIdentifier": "a.b"]))], .incomplete("CFBundleExecutable")),
            // Nine megabytes of nothing pack into nine kilobytes.
            ([("Payload/A.app/Info.plist", Data(count: 9 << 20))], .tooLarge("Payload/A.app/Info.plist")),
        ]
        for (files, problem) in cases {
            try withArchive(files) { url in
                _ = #expect(throws: problem) { try IPAInfo(contentsOf: url) }
            }
        }
    }

    @Test func refusesWhatIsNotAnArchive() {
        #expect(throws: IPAInfo.Problem.unreadable) { try IPAInfo(contentsOf: URL(filePath: "/nonexistent.ipa")) }
        #expect(throws: IPAInfo.Problem.unreadable) { try IPAInfo(contentsOf: URL(filePath: "/etc/hosts")) }
    }
}
