import Foundation

/// What can be wrong with a program file.
public enum MachOProblem: Error, Equatable, Sendable {
    case notMachO
    /// Something points past the end of the file.
    case truncated
    case damaged(String)
    case unsupported(String)
    /// The linker left less space for load commands than a change needs.
    case noRoom(needed: Int, free: Int)
}

/// Bytes that can only be read where there are any. Everything read from someone else's program goes through this, so a
/// made-up offset ends in an error and never outside the file.
///
/// Offsets count from the start of these bytes, whichever part of a file they are.
public struct Bytes: Sendable, Equatable {
    public let data: Data

    public init(_ data: Data) { self.data = data }

    public var count: Int { data.count }

    public subscript(_ range: Range<Int>) -> Bytes {
        get throws(MachOProblem) {
            guard range.lowerBound >= 0, range.upperBound <= count else { throw .truncated }
            return Bytes(data[data.startIndex + range.lowerBound ..< data.startIndex + range.upperBound])
        }
    }

    /// A number as it is stored on every device this app runs on, which is lowest byte first.
    public func little<Number: FixedWidthInteger>(_: Number.Type = Number.self, at offset: Int) throws(MachOProblem)
        -> Number {
        try Number(littleEndian: stored(at: offset))
    }

    /// A number with its highest byte first, as in the header of a file for several architectures and in signatures.
    public func big<Number: FixedWidthInteger>(_: Number.Type = Number.self, at offset: Int) throws(MachOProblem)
        -> Number {
        try Number(bigEndian: stored(at: offset))
    }

    private func stored<Number: FixedWidthInteger>(at offset: Int) throws(MachOProblem) -> Number {
        guard offset >= 0, offset <= count - MemoryLayout<Number>.size else { throw .truncated }
        return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Number.self) }
    }

    /// The text up to the first zero byte, or to the end of the range when there is none.
    public func text(in range: Range<Int>) throws(MachOProblem) -> String {
        let field = try self[range].data
        guard let text = String(data: field.prefix { $0 != 0 }, encoding: .utf8) else {
            throw .damaged("a name in it is not text")
        }
        return text
    }

    public var isAllZero: Bool {
        data.withUnsafeBytes { bytes in bytes.allSatisfy { $0 == 0 } }
    }
}

extension Range<Int> {
    /// A range from an offset and a length that come out of a file, where both can be any number at all.
    init(at offset: UInt64, length: UInt64) throws(MachOProblem) {
        let (end, overflow) = offset.addingReportingOverflow(length)
        guard !overflow, let start = Int(exactly: offset), let end = Int(exactly: end) else { throw .truncated }
        self = start ..< end
    }
}
