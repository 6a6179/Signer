import Foundation

public extension MachOSlice {
    /// Which of these names this program takes from libraries. In C, they all start with an underscore.
    func importedSymbols(among wanted: Set<String>) throws(MachOProblem) -> Set<String> {
        guard is64Bit, let command = commands.first(where: { $0.kind == CommandKind.symbols }) else { return [] }
        func number(_ offset: Int) throws(MachOProblem) -> UInt64 {
            try UInt64(bytes.little(UInt32.self, at: command.range.lowerBound + offset))
        }
        let table = try bytes[Range(at: number(8), length: number(12) * 16)]
        let names = try bytes[Range(at: number(16), length: number(20))]
        var symbols: Set<String> = []
        for entry in stride(from: 0, to: table.count, by: 16) {
            // Those that are not defined here, and not only there for a debugger.
            let kind = try table.little(UInt8.self, at: entry + 4)
            guard kind & 0xEE == 0, kind & 1 == 1 else { continue }
            let start = try Int(table.little(UInt32.self, at: entry))
            guard start < names.count else { throw .damaged("the name of a symbol is missing") }
            let name = try names.text(in: start ..< min(names.count, start + 1024))
            if wanted.contains(name) { symbols.insert(name) }
        }
        return symbols
    }
}

public extension MachOFile {
    /// The slice of a library to use in an app. Nil when none of them would load.
    ///
    /// Tweaks often come with a second one for arm64e, the kind of code that iOS itself is made of. Most apps are not,
    /// and can do without it. When it is the only one there is, iOS loads it as well.
    func sliceForApps(on platform: MachOSlice.Platform = .iOS) -> MachOSlice? {
        let fitting = slices.filter { slice in
            slice.architecture.isARM64 && !slice.architecture.needsA20 && slice.kind != .executable
                // Libraries from long ago do not say what they are for.
                && (slice.platform ?? platform) == platform
        }
        return fitting.first { !$0.architecture.isARM64e } ?? fitting.first
    }

    /// That slice as a file of its own. iOS only loads arm64e code that says it is of the final format. The older one
    /// differs in nothing that matters to an app.
    func fileForApps(on platform: MachOSlice.Platform = .iOS) -> Data? {
        guard let slice = sliceForApps(on: platform) else { return nil }
        var data = Data(slice.bytes.data)
        if slice.architecture.isARM64e, !slice.architecture.hasCurrentPointerSigning { data[11] |= 0x80 }
        return data
    }
}
