import Foundation

/// Entitlements as they go into a signature: once as a property list for reading, and once in DER, which is what iOS
/// goes by. When the two do not say the same, the app does not start.
enum EntitlementBlobs {
    enum Problem: Error, Equatable {
        /// Only text, numbers, booleans, lists and dictionaries have a form in DER.
        case cannotEncode(key: String)
    }

    static func propertyList(_ entitlements: [String: PropertyList]) throws -> Data {
        try Blob.make(Magic.entitlements, PropertyListSerialization.data(
            fromPropertyList: PropertyList.dictionary(entitlements).foundationValue, format: .xml, options: 0
        ))
    }

    /// Version 1 of the format, and then the dictionary.
    static func der(_ entitlements: [String: PropertyList]) throws(Problem) -> Data {
        let contents = try DER.integer(1) + dictionary(entitlements)
        return Blob.make(Magic.entitlementsInDER, DER.element(0x70, contents))
    }

    private static func dictionary(_ entries: [String: PropertyList]) throws(Problem) -> Data {
        var contents = Data()
        // By the bytes of the keys. Swift sorts text by what it means, which is not always the same.
        for (key, value) in entries.sorted(by: { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }) {
            guard let value = try? encoded(value) else { throw .cannotEncode(key: key) }
            contents.append(DER.sequence(DER.utf8(key), value))
        }
        return DER.element(0xB0, contents)
    }

    private static func encoded(_ value: PropertyList) throws(Problem) -> Data {
        switch value {
        case let .string(text): return DER.utf8(text)
        case let .boolean(flag): return DER.element(DER.Tag.boolean, Data([flag ? 0xFF : 0x00]))
        case let .integer(number): return DER.integer(number)
        case let .dictionary(entries): return try dictionary(entries)
        case let .array(items):
            var contents = Data()
            for item in items { try contents.append(encoded(item)) }
            return DER.element(DER.Tag.sequence, contents)
        case .real, .date, .data: throw .cannotEncode(key: "")
        }
    }

    /// Some entitlements also have to be announced in the code directory.
    static func flags(for entitlements: [String: PropertyList]) -> ExecutableFlags {
        var flags: ExecutableFlags = []
        if entitlements["get-task-allow"] == .boolean(true) { flags.insert(.allowsUnsigned) }
        if entitlements["run-unsigned-code"] == .boolean(true) { flags.insert(.allowsUnsigned) }
        if entitlements["com.apple.private.cs.debugger"] == .boolean(true) { flags.insert(.isDebugger) }
        if entitlements["dynamic-codesigning"] == .boolean(true) { flags.insert(.usesJIT) }
        return flags
    }
}
