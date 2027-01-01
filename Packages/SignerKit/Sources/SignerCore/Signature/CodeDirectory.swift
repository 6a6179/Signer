import CryptoKit
import Foundation

/// How much code one hash covers. The system checks a page at a time, when it first needs it.
public enum PageSize: UInt8, Sendable {
    case fourKilobytes = 12
    case sixteenKilobytes = 14

    var bytes: Int { 1 << rawValue }
}

/// What the code directory says about the running program, next to its hashes.
struct ExecutableFlags: OptionSet {
    let rawValue: UInt64

    /// It is a program and not a library. Without this, iOS kills app extensions when they start.
    static let mainBinary = ExecutableFlags(rawValue: 0x1)
    /// It may be debugged, and then run code that is not signed.
    static let allowsUnsigned = ExecutableFlags(rawValue: 0x10)
    static let isDebugger = ExecutableFlags(rawValue: 0x20)
    static let usesJIT = ExecutableFlags(rawValue: 0x40)
}

/// The list of hashes at the heart of a signature. Everything else is there to prove who made it.
struct CodeDirectory {
    static let isAdHoc: UInt32 = 0x2
    /// The version with the executable segment, which is as much as iOS asks for.
    private static let version: UInt32 = 0x20400
    private static let headerSize = 88
    private static let hashSize = 32

    var identifier: String
    var teamID: String?
    var flags: UInt32 = 0
    /// The hashes of the parts of the signature and the bundle, by their slot.
    var specialHashes: [UInt32: Data] = [:]
    /// Where in the file the executable segment is.
    var executableSegment: Range<Int> = 0 ..< 0
    var executableFlags: ExecutableFlags = []
    var pageSize: PageSize
    var codeSize: Int

    var pageCount: Int { (codeSize + pageSize.bytes - 1) / pageSize.bytes }
    private var specialCount: Int { Int(specialHashes.keys.max() ?? 0) }

    /// How large it will be, which has to be known before there is anything to hash.
    var size: Int {
        Self.headerSize + identifier.utf8.count + 1 + (teamID.map { $0.utf8.count + 1 } ?? 0)
            + (specialCount + pageCount) * Self.hashSize
    }

    func encoded(pageHashes: Data) -> Data {
        precondition(pageHashes.count == pageCount * Self.hashSize)
        let teamOffset = Self.headerSize + identifier.utf8.count + 1
        let hashOffset = size - pageHashes.count

        var directory = Data(big: Magic.codeDirectory, UInt32(size), Self.version, flags)
        directory.append(Data(big: UInt32(hashOffset), UInt32(Self.headerSize), UInt32(specialCount), UInt32(pageCount)))
        directory.append(big: UInt32(codeSize))
        // The size and kind of a hash (2 is SHA-256), no platform, and the size of a page.
        directory.append(contentsOf: [UInt8(Self.hashSize), 2, 0, pageSize.rawValue])
        // Unused, no scattered code, the team, unused again, and the size once more for code beyond 4 GB.
        directory.append(Data(big: 0, 0, teamID == nil ? 0 : UInt32(teamOffset), 0))
        directory.append(big: UInt64(0))
        directory.append(big: UInt64(executableSegment.lowerBound))
        directory.append(big: UInt64(executableSegment.count))
        directory.append(big: executableFlags.rawValue)

        directory.append(contentsOf: identifier.utf8)
        directory.append(0)
        if let teamID {
            directory.append(contentsOf: teamID.utf8)
            directory.append(0)
        }
        // They are numbered backwards from the first page, and the ones that are missing are zero.
        for slot in stride(from: specialCount, to: 0, by: -1) {
            directory.append(specialHashes[UInt32(slot)] ?? Data(count: Self.hashSize))
        }
        directory.append(pageHashes)
        return directory
    }
}

extension Data {
    var sha256: Data { Data(SHA256.hash(data: self)) }
}
