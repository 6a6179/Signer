import CryptoKit
import Darwin
import Foundation
import SignerMachO

/// What a signature says about one program or library.
public struct SignatureContents: Sendable {
    /// The bundle ID, or a name for a library that is not in a bundle.
    public var identifier: String
    /// The bundle's Info.plist, exactly as it is in the bundle.
    public var infoPlist: Data?
    /// The bundle's list of files with their hashes.
    public var resources: Data?
    /// What the program may do. Only programs have any; libraries get what the program that loads them has.
    public var entitlements: [String: PropertyList]?
    /// Nil for what Apple's own tools use.
    public var pageSize: PageSize?

    public init(
        identifier: String, infoPlist: Data? = nil, resources: Data? = nil,
        entitlements: [String: PropertyList]? = nil, pageSize: PageSize? = nil
    ) {
        self.identifier = identifier
        self.infoPlist = infoPlist
        self.resources = resources
        self.entitlements = entitlements
        self.pageSize = pageSize
    }
}

/// Signs single files. Which files, and in what order, is up to `BundleSigner`.
public struct CodeSigner: Sendable {
    public enum Problem: Error, Equatable {
        /// The file is code, but not of a kind that runs.
        case nothingToSign
        /// Still locked to the App Store account that bought it.
        case encrypted
        case tooLarge
    }

    /// Nil makes signatures without a developer. No device accepts those; they are for comparing with Apple's.
    let identity: SigningIdentity?
    let date: Date

    public init(identity: SigningIdentity, date: Date = .now) {
        self.identity = identity
        self.date = date
    }

    /// Without an identity.
    init(date: Date = .now) {
        identity = nil
        self.date = date
    }

    /// Signs the file and puts the result in its place, all at once. `edit` can change the load commands of every slice
    /// on the way, since the hashes have to come after that anyway.
    public func sign(
        _ file: URL, as contents: SignatureContents, edit: (inout MachOEditor) throws -> Void = { _ in }
    ) throws {
        let original = try MachOFile(contentsOf: file)
        let slices = try original.parts.map { part in
            try (signed(part.slice, as: contents, edit: edit), Self.alignment(for: part))
        }
        try Self.write(slices, isFat: original.isFat, over: file)
    }

    /// Apple's phones need slices to start at a multiple of 16 KB. Compilers like to use twice that, for nothing.
    static func alignment(for part: MachOFile.Part) -> UInt32 {
        PageSize.usual(for: part.slice) == .sixteenKilobytes ? UInt32(PageSize.sixteenKilobytes.rawValue) : part.alignment
    }

    /// `reserving` fixes the space for the signature, which is only of use for getting the same bytes as another tool.
    func signed(
        _ slice: MachOSlice, as contents: SignatureContents, reserving: Int? = nil,
        edit: (inout MachOEditor) throws -> Void = { _ in }
    ) throws -> SignedSlice {
        guard slice.kind.runs else { throw Problem.nothingToSign }
        guard !slice.isEncrypted else { throw Problem.encrypted }
        let codeEnd = try slice.codeEnd
        let start = (codeEnd + 15) / 16 * 16

        var directory = CodeDirectory(
            identifier: contents.identifier, pageSize: contents.pageSize ?? .usual(for: slice), codeSize: start
        )
        directory.teamID = identity?.teamID
        directory.flags = identity == nil ? CodeDirectory.isAdHoc : 0
        directory.executableSegment = slice.segment(named: "__TEXT")?.file ?? 0 ..< 0

        var parts: [(slot: UInt32, blob: Data)] = []
        let name = identity?.certificate.commonName
        parts.append((Slot.requirements, name.map {
            Requirements.designated(identifier: contents.identifier, commonName: $0)
        } ?? Requirements.none))
        if slice.kind == .executable {
            directory.executableFlags = .mainBinary
            if let entitlements = contents.entitlements {
                try parts.append((Slot.entitlements, EntitlementBlobs.propertyList(entitlements)))
                try parts.append((Slot.entitlementsInDER, EntitlementBlobs.der(entitlements)))
                directory.executableFlags.formUnion(EntitlementBlobs.flags(for: entitlements))
            }
        }
        for (slot, blob) in parts { directory.specialHashes[slot] = blob.sha256 }
        directory.specialHashes[Slot.infoPlist] = contents.infoPlist?.sha256
        directory.specialHashes[Slot.resources] = contents.resources?.sha256

        // The header says how large the signature is, and is itself covered by it. So the size comes first.
        let proof = 8 + (identity.map { CMSSignature.size(for: $0, at: date) } ?? 0)
        let table = 12 + 8 * (parts.count + 2)
        let needed = table + directory.size + parts.reduce(0) { $0 + $1.blob.count } + proof
        let reserved = max(reserving ?? 0, (needed + 15) / 16 * 16)

        var editor = MachOEditor(slice)
        try edit(&editor)
        try editor.setSignature(start ..< start + reserved)
        let header = try editor.header()
        let code = try SignedSlice.Code(
            header: header, rest: slice.bytes[header.count ..< codeEnd].data, padding: start - codeEnd
        )

        let hashes = code.hashes(ofPagesWith: directory.pageSize.bytes)
        try Task.checkCancellation()
        let encoded = directory.encoded(pageHashes: hashes)
        let cms = try identity.map { try CMSSignature.make(for: encoded, by: $0, at: date) } ?? Data()
        let signature = Blob.container(
            Magic.signature,
            [(Slot.codeDirectory, encoded)] + parts + [(Slot.cms, Blob.make(Magic.wrapper, cms))]
        )
        precondition(signature.count <= reserved, "the signature is larger than it was going to be")
        return SignedSlice(
            architecture: slice.architecture, code: code,
            signature: signature + Data(count: reserved - signature.count)
        )
    }

    // MARK: - Writing

    static func write(_ slices: [(slice: SignedSlice, alignment: UInt32)], isFat: Bool, over file: URL) throws {
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]
        let new = file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).signing")
        guard FileManager.default.createFile(
            atPath: new.path, contents: nil, attributes: permissions.map { [.posixPermissions: $0] }
        ) else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: new.path]) }
        do {
            let output = try FileHandle(forWritingTo: new)
            defer { try? output.close() }
            try write(slices, isFat: isFat, to: output)
            // One step, so that the file is either the old one or the finished new one.
            guard rename(new.path, file.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        } catch {
            try? FileManager.default.removeItem(at: new)
            throw error
        }
    }

    private static func write(
        _ slices: [(slice: SignedSlice, alignment: UInt32)], isFat: Bool, to output: FileHandle
    ) throws {
        var position = 0
        func put(_ data: Data) throws {
            // In pieces, because the code is mapped from the old file and need not all be in memory at once.
            var rest = data
            while !rest.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: rest.prefix(4 << 20))
                rest = rest.dropFirst(4 << 20)
            }
            position += data.count
        }

        var starts = [0]
        if isFat {
            var table = Data(big: MachOFile.fatMagic, UInt32(slices.count))
            var end = 8 + slices.count * 20
            starts = []
            for (slice, alignment) in slices {
                let step = 1 << Int(alignment)
                let start = (end + step - 1) / step * step
                end = start + slice.size
                guard let offset = UInt32(exactly: start), let size = UInt32(exactly: slice.size) else {
                    throw Problem.tooLarge
                }
                table.append(Data(
                    big: slice.architecture.type, slice.architecture.subtype, offset, size, alignment
                ))
                starts.append(start)
            }
            try put(table)
        }
        for ((slice, _), start) in zip(slices, starts) {
            try put(Data(count: start - position))
            try put(slice.code.header)
            try put(slice.code.rest)
            try put(Data(count: slice.code.padding))
            try put(slice.signature)
        }
    }
}

/// A slice with its new signature, not yet written down.
struct SignedSlice {
    /// The code as it will be in the file: a new header, the rest of the old code, and zeros up to the signature.
    struct Code {
        var header: Data
        var rest: Data
        var padding: Int

        var size: Int { header.count + rest.count + padding }

        func hashes(ofPagesWith pageSize: Int) -> Data {
            let count = (size + pageSize - 1) / pageSize
            var hashes = Data(count: count * SHA256.byteCount)
            hashes.withUnsafeMutableBytes { output in
                rest.withUnsafeBytes { rest in
                    // Every piece writes to a part of the output that no other one touches.
                    nonisolated(unsafe) let output = output
                    nonisolated(unsafe) let rest = rest
                    let piece = 256
                    DispatchQueue.concurrentPerform(iterations: (count + piece - 1) / piece) { index in
                        for page in index * piece ..< min((index + 1) * piece, count) {
                            let digest = hash(of: page * pageSize ..< min((page + 1) * pageSize, size), rest)
                            digest.withUnsafeBytes { digest in
                                output[(page * SHA256.byteCount)...].copyBytes(from: digest)
                            }
                        }
                    }
                }
            }
            return hashes
        }

        private func hash(of range: Range<Int>, _ rest: UnsafeRawBufferPointer) -> SHA256.Digest {
            let inRest = range.lowerBound - header.count ..< range.upperBound - header.count
            if inRest.lowerBound >= 0, inRest.upperBound <= rest.count {
                return SHA256.hash(data: UnsafeRawBufferPointer(rebasing: rest[inRest]))
            }
            // The first page and the last one are put together from several places.
            var page = Data()
            page.append(header.dropFirst(range.lowerBound).prefix(range.count))
            let lower = min(max(inRest.lowerBound, 0), rest.count), upper = min(max(inRest.upperBound, 0), rest.count)
            page.append(contentsOf: rest[lower ..< upper])
            page.append(Data(count: range.count - page.count))
            return SHA256.hash(data: page)
        }
    }

    var architecture: MachOSlice.Architecture
    var code: Code
    var signature: Data

    var size: Int { code.size + signature.count }
}

extension PageSize {
    /// 16 KB for the processors in Apple's phones, which is the size of their memory pages, and 4 KB for everything
    /// else. Televisions are the exception, because one of them still has the old size.
    static func usual(for slice: MachOSlice) -> PageSize {
        let is64BitARM = slice.architecture.isARM64 || slice.architecture.description == "arm64_32"
        return is64BitARM && slice.platform != .tvOS ? .sixteenKilobytes : .fourKilobytes
    }
}
