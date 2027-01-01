import Foundation

/// A program file, which holds one slice or several for different architectures.
public struct MachOFile: Sendable {
    public struct Part: Sendable {
        public var slice: MachOSlice
        /// The slice starts at a multiple of 2 to this power.
        public var alignment: UInt32
    }

    public let parts: [Part]
    /// Whether the slices sit behind a table of contents. A file can have one for a single slice, too.
    public let isFat: Bool

    public var slices: [MachOSlice] { parts.map(\.slice) }

    /// Maps the file into memory and reads it from there, so the size of it does not matter.
    public init(contentsOf url: URL) throws {
        try self.init(Data(contentsOf: url, options: .alwaysMapped))
    }

    public init(_ data: Data) throws(MachOProblem) {
        let bytes = Bytes(data)
        guard data.count >= 28 else { throw .notMachO }
        let magic = try bytes.big(UInt32.self, at: 0)
        guard magic == Self.fatMagic || magic == Self.fatMagic64 else {
            isFat = false
            parts = try [Part(slice: MachOSlice(bytes), alignment: 14)]
            return
        }

        // Java classes start with the same number, followed by a version that is higher than any real count of slices.
        let count = try Int(bytes.big(UInt32.self, at: 4))
        guard 1 ... 16 ~= count else { throw .notMachO }
        let wide = magic == Self.fatMagic64

        var parts: [Part] = []
        var used: [Range<Int>] = [0 ..< 8 + count * (wide ? 32 : 20)]
        for index in 0 ..< count {
            let entry = 8 + index * (wide ? 32 : 20)
            let offset = wide ? try bytes.big(UInt64.self, at: entry + 8) : try UInt64(bytes.big(UInt32.self, at: entry + 8))
            let size = wide ? try bytes.big(UInt64.self, at: entry + 16) : try UInt64(bytes.big(UInt32.self, at: entry + 12))
            let alignment = try bytes.big(UInt32.self, at: entry + (wide ? 24 : 16))
            guard alignment <= 20 else { throw .damaged("a slice has an impossible alignment") }

            let range = try Range(at: offset, length: size)
            guard !used.contains(where: { $0.overlaps(range) }) else { throw .damaged("its slices overlap") }
            used.append(range)
            let slice = try MachOSlice(bytes[range])
            guard try slice.architecture.type == bytes.big(UInt32.self, at: entry) else {
                throw .damaged("a slice is for another architecture than it says")
            }
            parts.append(Part(slice: slice, alignment: alignment))
        }
        isFat = true
        self.parts = parts
    }

    public static let fatMagic: UInt32 = 0xCAFE_BABE
    static let fatMagic64: UInt32 = 0xCAFE_BABF

    /// A quick look at the first bytes, to find the programs among thousands of files.
    public static func isLikely(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let start = try? handle.read(upToCount: 4), start.count == 4,
              let magic = try? Bytes(start).big(UInt32.self, at: 0)
        else { return false }
        return [0xCFFA_EDFE, 0xCEFA_EDFE, fatMagic, fatMagic64].contains(magic)
    }
}
