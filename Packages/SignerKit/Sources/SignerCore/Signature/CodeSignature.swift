import CryptoKit
import Foundation
import SignerMachO

/// A signature that is already on a program, taken apart. It is used to find out what an app was allowed to do before,
/// and to check our own work with code that does not share anything with what made it.
public struct CodeSignature: Sendable {
    public struct Directory: Sendable {
        public var identifier: String
        public var teamID: String?
        public var flags: UInt32
        public var executableFlags: UInt64
        public var executableSegment: Range<UInt64>
        var hashType: UInt8
        var hashSize: Int
        public var pageSize: Int
        public var codeSize: Int
        /// From the last to the first, so the one for slot 1 is at the end.
        var specialHashes: [Data]
        var pageHashes: Data
        var encoded: Data

        func specialHash(_ slot: UInt32) -> Data? {
            let index = specialHashes.count - Int(slot)
            guard specialHashes.indices.contains(index), specialHashes[index].contains(where: { $0 != 0 }) else {
                return nil
            }
            return specialHashes[index]
        }

        func hash(_ data: some DataProtocol) -> Data {
            switch hashType {
            case 1: Data(Insecure.SHA1.hash(data: data))
            case 2: Data(SHA256.hash(data: data))
            case 3: Data(SHA256.hash(data: data).prefix(20))
            default: Data(SHA384.hash(data: data))
            }
        }

        /// What the system calls this exact version of the program.
        public var codeHash: Data { hash(encoded).prefix(20) }
    }

    public var directories: [Directory]
    public var entitlements: [String: PropertyList]?
    var blobs: [UInt32: Data]

    /// What a program is allowed to do. Nil when there is no signature that could say so.
    static func entitlements(of program: MachOFile) -> [String: PropertyList]? {
        program.slices.lazy.compactMap { try? CodeSignature(of: $0)?.entitlements }.first
    }

    /// Nil when the program has no signature.
    public init?(of slice: MachOSlice) throws(MachOProblem) {
        guard let range = slice.signature else { return nil }
        try self.init(slice.bytes[range])
    }

    init(_ bytes: Bytes) throws(MachOProblem) {
        guard try bytes.big(UInt32.self, at: 0) == Magic.signature else { throw .damaged("its signature is not one") }
        let whole = try bytes[0 ..< Int(bytes.big(UInt32.self, at: 4))]
        let count = try Int(whole.big(UInt32.self, at: 8))
        guard count <= 64 else { throw .damaged("its signature has too many parts") }

        blobs = [:]
        for index in 0 ..< count {
            let slot = try whole.big(UInt32.self, at: 12 + index * 8)
            let start = try Int(whole.big(UInt32.self, at: 16 + index * 8))
            let size = try Int(whole.big(UInt32.self, at: start + 4))
            guard size >= 8, blobs[slot] == nil else { throw .damaged("a part of its signature is broken") }
            blobs[slot] = try whole[start ..< start + size].data
        }

        directories = []
        for slot in [Slot.codeDirectory] + Slot.alternateCodeDirectories {
            guard let blob = blobs[slot] else { continue }
            try directories.append(Self.directory(Bytes(blob)))
        }
        guard !directories.isEmpty else { throw .damaged("its signature covers nothing") }
        entitlements = blobs[Slot.entitlements].flatMap { PropertyList(contents: $0.dropFirst(8))?.dictionaryValue }
    }

    private static func directory(_ bytes: Bytes) throws(MachOProblem) -> Directory {
        func number(_ offset: Int) throws(MachOProblem) -> Int { try Int(bytes.big(UInt32.self, at: offset)) }
        guard try bytes.big(UInt32.self, at: 0) == Magic.codeDirectory else {
            throw .damaged("its signature covers nothing")
        }
        let version = try number(8)
        let hashOffset = try number(16), specialCount = try number(24), pageCount = try number(28)
        let hashSize = try Int(bytes.big(UInt8.self, at: 36)), hashType = try bytes.big(UInt8.self, at: 37)
        guard hashSize == [1: 20, 2: 32, 3: 20, 4: 48][hashType] else {
            throw .unsupported("its signature uses an unknown kind of hash")
        }
        let pageShift = try bytes.big(UInt8.self, at: 39)
        guard 12 ... 16 ~= pageShift else { throw .unsupported("its signature uses an unknown page size") }
        guard specialCount <= 32, hashOffset >= specialCount * hashSize else {
            throw .damaged("its signature is broken")
        }

        let identifierOffset = try number(20)
        let teamOffset = version >= 0x20200 ? try number(48) : 0
        let hasExecutable = version >= 0x20400
        let base = hasExecutable ? try bytes.big(UInt64.self, at: 64) : 0
        let length = hasExecutable ? try bytes.big(UInt64.self, at: 72) : 0
        let (end, overflow) = base.addingReportingOverflow(length)
        guard !overflow, identifierOffset < bytes.count, teamOffset < bytes.count else {
            throw .damaged("its signature is broken")
        }

        var specials: [Data] = []
        for index in 0 ..< specialCount {
            let start = hashOffset - (specialCount - index) * hashSize
            try specials.append(bytes[start ..< start + hashSize].data)
        }
        return try Directory(
            identifier: bytes.text(in: identifierOffset ..< bytes.count),
            teamID: teamOffset > 0 ? bytes.text(in: teamOffset ..< bytes.count) : nil,
            flags: bytes.big(at: 12),
            executableFlags: hasExecutable ? bytes.big(at: 80) : 0,
            executableSegment: base ..< end,
            hashType: hashType, hashSize: hashSize, pageSize: 1 << Int(pageShift), codeSize: number(32),
            specialHashes: specials,
            pageHashes: bytes[hashOffset ..< hashOffset + pageCount * hashSize].data,
            encoded: bytes.data
        )
    }
}

// MARK: - Checking

public extension CodeSignature {
    /// Everything that is wrong with the signature of a slice, in words. Nothing means that the hashes are right and,
    /// when there is a developer, that the developer's key signed them.
    static func problems(
        of slice: MachOSlice, infoPlist: Data? = nil, resources: Data? = nil
    ) -> [String] {
        let signature: CodeSignature
        do {
            guard let found = try CodeSignature(of: slice) else { return ["it is not signed"] }
            signature = found
        } catch {
            return ["its signature cannot be read"]
        }

        var problems: [String] = []
        for directory in signature.directories {
            if directory.codeSize != slice.signature?.lowerBound {
                problems.append("the signature does not cover all of the code")
            } else {
                problems += directory.wrongPages(in: slice.bytes.data)
            }
            func check(_ slot: UInt32, _ contents: Data?, _ name: String) {
                guard directory.specialHash(slot) != contents.map({ directory.hash($0) }) else { return }
                problems.append("the hash of its \(name) is wrong")
            }
            check(Slot.infoPlist, infoPlist, "Info.plist")
            check(Slot.requirements, signature.blobs[Slot.requirements], "requirements")
            check(Slot.resources, resources, "list of files")
            check(Slot.entitlements, signature.blobs[Slot.entitlements], "entitlements")
            check(Slot.entitlementsInDER, signature.blobs[Slot.entitlementsInDER], "entitlements in DER")
            if (slice.kind == .executable) != (directory.executableFlags & 1 == 1) {
                problems.append("the signature mixes up programs and libraries")
            }
            if slice.kind != .executable, signature.blobs[Slot.entitlements] != nil {
                problems.append("it is a library with entitlements")
            }
        }

        if signature.directories.contains(where: { $0.flags & CodeDirectory.isAdHoc == 0 }) {
            guard let cms = signature.blobs[Slot.cms]?.dropFirst(8), let first = signature.directories.first else {
                return problems + ["nobody signed it"]
            }
            if let problem = CMSCheck.problem(with: cms, signing: first.encoded) { problems.append(problem) }
        }
        return problems
    }
}

private extension CodeSignature.Directory {
    func wrongPages(in slice: Data) -> [String] {
        let count = (codeSize + pageSize - 1) / pageSize
        guard pageHashes.count == count * hashSize else { return ["the signature has too few hashes"] }
        for page in 0 ..< count {
            let start = slice.startIndex + page * pageSize
            let contents = slice[start ..< min(start + pageSize, slice.startIndex + codeSize)]
            let expected = pageHashes.dropFirst(page * hashSize).prefix(hashSize)
            guard hash(contents) == expected else { return ["the code was changed after it was signed"] }
        }
        return []
    }
}
