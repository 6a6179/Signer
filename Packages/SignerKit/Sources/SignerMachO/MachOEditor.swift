import Foundation

/// Changes the load commands of a slice.
///
/// Nothing after them moves, so all of it has to fit into the space that the linker left free there. When it does not,
/// `header()` says so. Writing on anyway would overwrite the start of the program's code.
public struct MachOEditor: Sendable {
    public let slice: MachOSlice
    private var commands: [[UInt8]]

    public init(_ slice: MachOSlice) {
        self.slice = slice
        commands = slice.commands.map { command in
            let start = slice.bytes.data.startIndex
            return Array(slice.bytes.data[start + command.range.lowerBound ..< start + command.range.upperBound])
        }
    }

    // MARK: - Libraries

    /// Loads another library when the program starts. It goes after the ones that are there, because the program refers
    /// to those by their position.
    public mutating func addLibrary(_ path: String, weak: Bool) {
        // The numbers are a time stamp, which means nothing any more, and version 1.0 twice.
        let kind = weak ? CommandKind.weakLibrary : CommandKind.loadLibrary
        commands.append(command(kind, fields: [24, 2, 0x10000, 0x10000], path: path))
    }

    /// Makes the program load another file in place of the library that is called `old`. True when it did use that one.
    @discardableResult
    public mutating func redirectLibrary(_ old: String, to new: String) -> Bool {
        var changed = false
        for library in slice.libraries where library.path == old {
            commands[library.command] = replacingPath(in: commands[library.command], with: new)
            changed = true
        }
        return changed
    }

    /// Lets the program start when the library is missing.
    public mutating func makeOptional(_ path: String) {
        for library in slice.libraries where library.path == path && library.link == .required {
            put(CommandKind.weakLibrary, in: &commands[library.command], at: 0)
        }
    }

    /// Changes the name that other programs find this library by.
    public mutating func setInstallName(_ name: String) {
        for (index, command) in slice.commands.enumerated() where command.kind == CommandKind.libraryName {
            commands[index] = replacingPath(in: commands[index], with: name)
        }
    }

    /// Adds a folder to where libraries starting with `@rpath` are looked for.
    public mutating func addRunPath(_ path: String) {
        guard !slice.runPaths.contains(path) else { return }
        commands.append(command(CommandKind.runPath, fields: [12], path: path))
    }

    // MARK: - Signature

    /// Makes room for a signature behind the code. `__LINKEDIT` is the last segment and has to reach to the end of it.
    public mutating func setSignature(_ range: Range<Int>) throws(MachOProblem) {
        guard let last = slice.segment(named: "__LINKEDIT") else { throw .unsupported("it has no __LINKEDIT segment") }
        guard let offset = UInt32(exactly: range.lowerBound), let size = UInt32(exactly: range.count) else {
            throw .unsupported("it is larger than 4 GB")
        }
        if let index = slice.commands.firstIndex(where: { $0.kind == CommandKind.signature }) {
            put(offset, in: &commands[index], at: 8)
            put(size, in: &commands[index], at: 12)
        } else {
            commands.append([CommandKind.signature, 16, offset, size].flatMap { Self.stored($0) })
        }

        let fileSize = UInt64(range.upperBound - last.file.lowerBound)
        let page: UInt64 = 0x4000
        let memorySize = max(last.memorySize, (fileSize + page - 1) / page * page)
        if slice.is64Bit {
            put(memorySize, in: &commands[last.command], at: 32)
            put(fileSize, in: &commands[last.command], at: 48)
        } else {
            put(UInt32(memorySize), in: &commands[last.command], at: 28)
            put(UInt32(fileSize), in: &commands[last.command], at: 36)
        }
    }

    // MARK: - Result

    /// The new start of the slice, up to where its contents begin.
    public func header() throws(MachOProblem) -> Data {
        let size = commands.reduce(0) { $0 + $1.count }
        let room = slice.firstContent - slice.headerSize
        guard size <= room else {
            throw .noRoom(needed: size - (slice.commandsEnd - slice.headerSize), free: slice.freeSpace)
        }
        // Free space is always zeros. If it is not, something that the load commands do not mention lives there.
        let newEnd = slice.headerSize + size
        if newEnd > slice.commandsEnd {
            guard try slice.bytes[slice.commandsEnd ..< newEnd].isAllZero else { throw .noRoom(needed: size, free: 0) }
        }

        var header = try Data(slice.bytes[0 ..< slice.headerSize].data)
        header.replaceSubrange(16 ..< 24, with: Self.stored(UInt32(commands.count)) + Self.stored(UInt32(size)))
        for command in commands { header.append(contentsOf: command) }
        if newEnd < slice.commandsEnd { header.append(Data(count: slice.commandsEnd - newEnd)) }
        try header.append(slice.bytes[header.count ..< slice.firstContent].data)
        return header
    }

    // MARK: - Building commands

    /// A command that ends in a path. The first field is where the path starts, so it is also the size of the rest.
    private func command(_ kind: UInt32, fields: [UInt32], path: String) -> [UInt8] {
        padded([kind, 0] + fields, path)
    }

    private func replacingPath(in command: [UInt8], with path: String) -> [UInt8] {
        let start = command
            .withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self))) }
        return withSize(Array(command[..<start]) + Array(path.utf8))
    }

    private func padded(_ fields: [UInt32], _ path: String) -> [UInt8] {
        withSize(fields.flatMap { Self.stored($0) } + Array(path.utf8))
    }

    /// Ends the path with a zero, fills up to the size commands have to be a multiple of, and writes the size down.
    private func withSize(_ command: [UInt8]) -> [UInt8] {
        let step = slice.is64Bit ? 8 : 4
        let size = (command.count + 1 + step - 1) / step * step
        var command = command + [UInt8](repeating: 0, count: size - command.count)
        put(UInt32(size), in: &command, at: 4)
        return command
    }

    private func put(_ value: some FixedWidthInteger, in command: inout [UInt8], at offset: Int) {
        let bytes = Self.stored(value)
        command.replaceSubrange(offset ..< offset + bytes.count, with: bytes)
    }

    private static func stored(_ value: some FixedWidthInteger) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }
}
