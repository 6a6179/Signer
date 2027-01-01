import Foundation

/// A program for one architecture: what its header and load commands say, checked against what is really there.
public struct MachOSlice: Sendable {
    public struct Architecture: Sendable, Hashable, CustomStringConvertible {
        public var type: UInt32
        public var subtype: UInt32

        private static let arm: UInt32 = 12
        private static let arm64: UInt32 = 0x0100_000C
        private static let arm64With32BitPointers: UInt32 = 0x0200_000C
        private static let x86With64Bits: UInt32 = 0x0100_0007

        /// The upper bits say more about the same kind.
        private var kind: UInt32 { subtype & 0x00FF_FFFF }

        public var isARM64: Bool { type == Self.arm64 }
        /// With signed pointers, like iOS itself. Since iOS 26, apps can be built this way as well.
        public var isARM64e: Bool { isARM64 && (kind == 2 || needsA20) }
        /// The newer kind of arm64e, which only the A20 and later can run.
        public var needsA20: Bool { isARM64 && kind == 12 }
        /// The final way of signing pointers. Before it settled there was another one, which iOS no longer loads.
        public var hasCurrentPointerSigning: Bool { subtype & 0x8000_0000 != 0 }

        public var description: String {
            switch (type, kind) {
            case (Self.arm64, 2): "arm64e"
            case (Self.arm64, 12): "arm64e.x1"
            case (Self.arm64, _): "arm64"
            case (Self.arm64With32BitPointers, _): "arm64_32"
            case (Self.arm, 9): "armv7"
            case (Self.arm, 11): "armv7s"
            case (Self.arm, 12): "armv7k"
            case (Self.x86With64Bits, _): "x86_64"
            default: "cpu \(type)"
            }
        }
    }

    public enum Kind: Sendable, Equatable {
        case executable
        case library
        /// A plug-in that gets loaded while a program runs.
        case bundle
        /// Object files, debug symbols and so on. Nothing runs these, so they need no signature.
        case other(UInt32)

        init(_ value: UInt32) {
            self = switch value {
            case 2: .executable
            case 6: .library
            case 8: .bundle
            default: .other(value)
            }
        }

        public var runs: Bool {
            if case .other = self { false } else { true }
        }
    }

    public struct Command: Sendable, Equatable {
        public var kind: UInt32
        /// Where it is in the slice.
        public var range: Range<Int>
    }

    public struct Segment: Sendable, Equatable {
        public var name: String
        public var file: Range<Int>
        public var memorySize: UInt64
        /// The load command that describes it.
        var command: Int
    }

    public struct Library: Sendable, Equatable {
        public enum Link: Sendable {
            case required
            /// The program starts without it.
            case weak
            case reexported
            case other
        }

        public var path: String
        public var link: Link
        var command: Int
    }

    public enum Platform: UInt32, Sendable {
        case macOS = 1, iOS, tvOS, watchOS, bridgeOS, macCatalyst, iOSSimulator, tvOSSimulator, watchOSSimulator
        case driverKit, visionOS, visionOSSimulator
    }

    public let bytes: Bytes
    public let architecture: Architecture
    public let kind: Kind
    public let is64Bit: Bool
    public let commands: [Command]
    public let segments: [Segment]
    /// In the order the program refers to them by number.
    public let libraries: [Library]
    /// What other programs call this library.
    public let installName: String?
    public let runPaths: [String]
    public let platform: Platform?
    /// As `major << 16 | minor << 8 | patch`.
    public let minimumOS: UInt32?
    /// True when the code is still locked to the App Store account that bought it. Nothing can sign that usefully.
    public let isEncrypted: Bool
    /// Where the signature is, when there is one.
    public let signature: Range<Int>?
    /// Where the first thing after the load commands starts. Everything between is free.
    let firstContent: Int

    var headerSize: Int { is64Bit ? 32 : 28 }
    var commandsEnd: Int { commands.last?.range.upperBound ?? headerSize }

    /// How many bytes of load commands can be added.
    public var freeSpace: Int { max(0, firstContent - commandsEnd) }

    public init(_ bytes: Bytes) throws(MachOProblem) {
        self.bytes = bytes
        switch try bytes.little(UInt32.self, at: 0) {
        case 0xFEED_FACF: is64Bit = true
        case 0xFEED_FACE: is64Bit = false
        default: throw .notMachO
        }
        architecture = try Architecture(type: bytes.little(at: 4), subtype: bytes.little(at: 8))
        kind = try Kind(bytes.little(at: 12))

        let commandCount = try bytes.little(UInt32.self, at: 16)
        let end = try (is64Bit ? 32 : 28) + Int(bytes.little(UInt32.self, at: 20))
        guard end <= bytes.count else { throw .truncated }

        var commands: [Command] = []
        var offset = is64Bit ? 32 : 28
        for _ in 0 ..< commandCount {
            guard offset + 8 <= end else { throw .damaged("it has fewer load commands than it says") }
            let size = try Int(bytes.little(UInt32.self, at: offset + 4))
            guard size >= 8, size <= end - offset else { throw .damaged("a load command has an impossible size") }
            try commands.append(Command(kind: bytes.little(at: offset), range: offset ..< offset + size))
            offset += size
        }
        guard offset == end else { throw .damaged("its load commands do not add up") }
        self.commands = commands

        var facts = Facts()
        for (index, command) in commands.enumerated() {
            try facts.add(command, index, of: bytes, is64Bit: is64Bit)
        }
        segments = facts.segments
        libraries = facts.libraries
        installName = facts.installName
        runPaths = facts.runPaths
        platform = facts.platform.flatMap(Platform.init)
        minimumOS = facts.minimumOS
        isEncrypted = facts.isEncrypted
        signature = facts.signature
        // With nothing to say where the contents start, there is no telling what a longer header would overwrite.
        firstContent = max(facts.firstContent ?? end, end)
        guard firstContent <= bytes.count else { throw .truncated }
    }

    public func segment(named name: String) -> Segment? {
        segments.first { $0.name == name }
    }
}

// MARK: - Reading load commands

enum CommandKind {
    static let segment32: UInt32 = 0x1
    static let symbols: UInt32 = 0x2
    static let loadLibrary: UInt32 = 0xC
    static let libraryName: UInt32 = 0xD
    static let segment64: UInt32 = 0x19
    static let signature: UInt32 = 0x1D
    static let lazyLibrary: UInt32 = 0x20
    static let encryption32: UInt32 = 0x21
    static let minimumIOS: UInt32 = 0x25
    static let minimumMacOS: UInt32 = 0x24
    static let encryption64: UInt32 = 0x2C
    static let minimumTVOS: UInt32 = 0x2F
    static let minimumWatchOS: UInt32 = 0x30
    static let buildVersion: UInt32 = 0x32
    static let weakLibrary: UInt32 = 0x8000_0018
    static let runPath: UInt32 = 0x8000_001C
    static let reexportedLibrary: UInt32 = 0x8000_001F
    static let upwardLibrary: UInt32 = 0x8000_0023
}

private struct Facts {
    var segments: [MachOSlice.Segment] = []
    private var segmentNames: Set<String> = []
    var libraries: [MachOSlice.Library] = []
    var installName: String?
    var runPaths: [String] = []
    var platform: UInt32?
    var minimumOS: UInt32?
    var isEncrypted = false
    var signature: Range<Int>?
    var firstContent: Int?

    mutating func add(
        _ command: MachOSlice.Command, _ index: Int, of bytes: Bytes, is64Bit: Bool
    ) throws(MachOProblem) {
        let body = try bytes[command.range]
        switch command.kind {
        case CommandKind.segment64 where is64Bit:
            try addSegment(body, index, fileSize: bytes.count, is64Bit: true)
        case CommandKind.segment32 where !is64Bit:
            try addSegment(body, index, fileSize: bytes.count, is64Bit: false)
        case CommandKind.loadLibrary, CommandKind.weakLibrary, CommandKind.reexportedLibrary,
             CommandKind.lazyLibrary, CommandKind.upwardLibrary:
            let link: MachOSlice.Library.Link = switch command.kind {
            case CommandKind.loadLibrary: .required
            case CommandKind.weakLibrary: .weak
            case CommandKind.reexportedLibrary: .reexported
            default: .other
            }
            try libraries.append(.init(path: Self.path(in: body, at: 8), link: link, command: index))
        case CommandKind.libraryName:
            installName = try Self.path(in: body, at: 8)
        case CommandKind.runPath:
            try runPaths.append(Self.path(in: body, at: 8))
        case CommandKind.encryption32, CommandKind.encryption64:
            if try body.little(UInt32.self, at: 16) != 0 { isEncrypted = true }
        case CommandKind.buildVersion:
            // A program for two platforms at once has two of these, and the first is the one that counts.
            guard platform == nil else { break }
            platform = try body.little(at: 8)
            minimumOS = try body.little(at: 12)
        case CommandKind.minimumIOS, CommandKind.minimumMacOS, CommandKind.minimumTVOS, CommandKind.minimumWatchOS:
            guard platform == nil else { break }
            let old: MachOSlice.Platform = switch command.kind {
            case CommandKind.minimumIOS: .iOS
            case CommandKind.minimumMacOS: .macOS
            case CommandKind.minimumTVOS: .tvOS
            default: .watchOS
            }
            platform = old.rawValue
            minimumOS = try body.little(at: 8)
        case CommandKind.signature:
            guard signature == nil else { throw .damaged("it has two signatures") }
            let range = try Range(
                at: UInt64(body.little(UInt32.self, at: 8)), length: UInt64(body.little(UInt32.self, at: 12))
            )
            guard range.upperBound <= bytes.count else { throw .truncated }
            signature = range
        default:
            break
        }
    }

    /// A path stored at the end of its command, which holds the offset of it.
    private static func path(in body: Bytes, at field: Int) throws(MachOProblem) -> String {
        let start = try Int(body.little(UInt32.self, at: field))
        guard start >= 12, start < body.count else { throw .damaged("a path is outside its load command") }
        return try body.text(in: start ..< body.count)
    }

    private mutating func addSegment(
        _ body: Bytes, _ index: Int, fileSize: Int, is64Bit: Bool
    ) throws(MachOProblem) {
        func number(_ narrow: Int, _ wide: Int) throws(MachOProblem) -> UInt64 {
            is64Bit ? try body.little(UInt64.self, at: wide) : try UInt64(body.little(UInt32.self, at: narrow))
        }
        let name = try body.text(in: 8 ..< 24)
        let file = try Range(at: number(32, 40), length: number(36, 48))
        guard file.upperBound <= fileSize else { throw .truncated }
        guard segmentNames.insert(name).inserted else { throw .damaged("it has two \(name) segments") }
        try segments.append(.init(name: name, file: file, memorySize: number(28, 32), command: index))
        if !file.isEmpty, file.lowerBound > 0 { found(contentAt: file.lowerBound) }

        let sections = try Int(body.little(UInt32.self, at: is64Bit ? 64 : 48))
        let (start, length) = is64Bit ? (72, 80) : (56, 68)
        guard sections <= (body.count - start) / length else { throw .damaged("a segment has too many sections") }
        for section in 0 ..< sections {
            let at = start + section * length
            let size = try number(at + 36, at + 40)
            let offset = try Int(body.little(UInt32.self, at: at + (is64Bit ? 48 : 40)))
            let type = try body.little(UInt32.self, at: at + (is64Bit ? 64 : 56)) & 0xFF
            // Sections that start out as zeros take no space in the file, and their offset means nothing.
            guard size > 0, ![1, 12, 18].contains(type) else { continue }
            guard try Range(at: UInt64(offset), length: size).upperBound <= fileSize else { throw .truncated }
            found(contentAt: offset)
        }
    }

    private mutating func found(contentAt offset: Int) {
        firstContent = min(firstContent ?? offset, offset)
    }
}

// MARK: - Where a signature goes

public extension MachOSlice {
    /// Where the code ends. A signature takes the place of the old one, or goes to the very end when there is none.
    var codeEnd: Int {
        get throws(MachOProblem) {
            guard let last = segment(named: "__LINKEDIT") else { throw .unsupported("it has no __LINKEDIT segment") }
            guard segments.allSatisfy({ $0.file.isEmpty || $0.file.upperBound <= last.file.upperBound }) else {
                throw .unsupported("its __LINKEDIT segment is not the last one")
            }
            let end = signature?.lowerBound ?? last.file.upperBound
            guard last.file.lowerBound <= end, end <= last.file.upperBound, end >= firstContent else {
                throw .damaged("its signature is in the wrong place")
            }
            // Everything from here on gets replaced, so nothing but the signature and filling may be there.
            guard try bytes[max(end, signature?.upperBound ?? end) ..< bytes.count].isAllZero else {
                throw .unsupported("something is stored behind its code")
            }
            return end
        }
    }
}
