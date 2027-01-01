import Foundation
import SignerCore

/// Files that people open in Signer. What they are gets decided by what is in them, because names lie, and files from
/// chats often have lost theirs.
public enum IncomingFile: Sendable, Equatable {
    case app
    case profile(ProvisioningProfile)
    /// Something that starts like a .p12. The rest only shows with the password.
    case identity(Data)
    case library
    case debianPackage

    public init?(_ file: URL) {
        // A framework is a folder.
        if file.pathExtension == "framework", (try? FileManager.default.contentsOfDirectory(atPath: file.path)) != nil {
            self = .library
            return
        }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let start = (try? handle.read(upToCount: 8)) ?? Data()
        switch [UInt8](start.prefix(4)) {
        // The second one is what `zip -s` writes in front of an archive that it did not have to split after all.
        case [0x50, 0x4B, 0x03, 0x04], [0x50, 0x4B, 0x07, 0x08]:
            self = .app
        case [0xCF, 0xFA, 0xED, 0xFE], [0xCA, 0xFE, 0xBA, 0xBE]:
            self = .library
        case Array("!<ar".utf8):
            self = .debianPackage
        case let bytes where bytes.first == 0x30:
            // Both are small. Anything larger is something else.
            guard let size = try? handle.seekToEnd(), size < 5 << 20, let data = try? Data(contentsOf: file) else {
                return nil
            }
            if let profile = try? ProvisioningProfile(file: data) {
                self = .profile(profile)
            } else if SigningIdentity.isLikely(data) {
                self = .identity(data)
            } else {
                return nil
            }
        default:
            return nil
        }
    }

    /// Copies a file that somebody picked or shared. Always at once, because the permission to read it does not last,
    /// and through a coordinator, because that is what makes iCloud Drive download it.
    @concurrent
    public static func copy(_ url: URL, into folder: URL) async throws -> URL {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: UUID().uuidString).appendingPathExtension(url.pathExtension)

        var coordination: NSError?
        var copying: Result<Void, any Error> = .success(())
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordination) { source in
            copying = Result { try FileManager.default.copyItem(at: source, to: copy) }
        }
        if let coordination { throw coordination }
        try copying.get()
        return copy
    }
}
