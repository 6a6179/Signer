import CoreFoundation
import Foundation

/// A property list as a value that can be compared and handed between threads. Entitlements, profiles and Info.plist
/// files are all made of these.
public enum PropertyList: Sendable, Equatable {
    case string(String)
    case boolean(Bool)
    case integer(Int64)
    case real(Double)
    case date(Date)
    case data(Data)
    case array([PropertyList])
    case dictionary([String: PropertyList])

    /// Nil when Foundation's value is not one a property list can hold.
    public init?(_ value: Any) {
        var room = Room()
        self.init(value, &room)
    }

    /// How much there may be in one. A list that is mentioned in several places is a single one in the file and for
    /// Foundation, but here every place gets a copy, so a few bytes could fill all of the memory.
    private struct Room {
        var values = 500_000
        var bytes = 64 << 20
        /// Lists in lists, each of which takes space on the stack of a thread. Real ones have a handful.
        var levels = 100

        mutating func take(bytes count: Int) -> Bool {
            bytes -= count
            return bytes >= 0
        }
    }

    private init?(_ value: Any, _ room: inout Room) {
        room.values -= 1
        guard room.values >= 0, room.levels > 0,
              room.take(bytes: (value as? Data)?.count ?? (value as? String)?.utf8.count ?? 0)
        else { return nil }
        room.levels -= 1
        defer { room.levels += 1 }
        switch value {
        case let value as String:
            self = .string(value)
        case let value as NSNumber:
            // A property list's booleans and numbers all arrive as NSNumber, and `as? Bool` also says yes to 0 and 1.
            if CFGetTypeID(value) == CFBooleanGetTypeID() {
                self = .boolean(value.boolValue)
            } else if CFNumberIsFloatType(value) {
                self = .real(value.doubleValue)
            } else {
                self = .integer(value.int64Value)
            }
        case let value as Date:
            self = .date(value)
        case let value as Data:
            self = .data(value)
        case let value as [Any]:
            var items: [PropertyList] = []
            for item in value {
                guard let item = PropertyList(item, &room) else { return nil }
                items.append(item)
            }
            self = .array(items)
        case let value as [String: Any]:
            var entries: [String: PropertyList] = [:]
            for (key, entry) in value {
                guard room.take(bytes: key.utf8.count), let entry = PropertyList(entry, &room) else { return nil }
                entries[key] = entry
            }
            self = .dictionary(entries)
        default:
            return nil
        }
    }

    /// Reading one takes many times the memory of its file. The largest that apps have are a few hundred kilobytes.
    private static let largestFile = 8 << 20

    /// Reads an XML or binary property list.
    public init?(contents: Data) {
        guard contents.count <= Self.largestFile,
              let value = try? PropertyListSerialization.propertyList(from: contents, format: nil)
        else { return nil }
        self.init(value)
    }

    public init?(contentsOf file: URL) {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.largestFile,
              let contents = try? Data(contentsOf: file)
        else { return nil }
        self.init(contents: contents)
    }

    /// Roughly how many bytes it takes to store it.
    public var size: Int {
        switch self {
        case let .string(value): 10 + value.utf8.count
        case let .data(value): 10 + value.count
        case let .array(items): items.reduce(10) { $0 + $1.size }
        case let .dictionary(entries): entries.reduce(10) { $0 + $1.key.utf8.count + $1.value.size }
        default: 10
        }
    }

    public var foundationValue: Any {
        switch self {
        case let .string(value): value
        case let .boolean(value): value
        case let .integer(value): value
        case let .real(value): value
        case let .date(value): value
        case let .data(value): value
        case let .array(items): items.map(\.foundationValue)
        case let .dictionary(entries): entries.mapValues(\.foundationValue)
        }
    }

    public var stringValue: String? {
        if case let .string(value) = self {
            value
        } else {
            nil
        }
    }

    public var boolValue: Bool? {
        if case let .boolean(value) = self {
            value
        } else {
            nil
        }
    }

    public var dateValue: Date? {
        if case let .date(value) = self {
            value
        } else {
            nil
        }
    }

    public var dataValue: Data? {
        if case let .data(value) = self {
            value
        } else {
            nil
        }
    }

    public var arrayValue: [PropertyList]? {
        if case let .array(items) = self {
            items
        } else {
            nil
        }
    }

    public var dictionaryValue: [String: PropertyList]? {
        if case let .dictionary(entries) = self {
            entries
        } else {
            nil
        }
    }

    /// The items of an array of strings. Nil when it is not an array, or anything else is in it.
    public var stringsValue: [String]? {
        guard let items = arrayValue else { return nil }
        let strings = items.compactMap(\.stringValue)
        return strings.count == items.count ? strings : nil
    }
}

extension PropertyList: Codable {
    /// As the property list it is, whatever everything around it gets stored as.
    public init(from decoder: any Decoder) throws {
        let data = try decoder.singleValueContainer().decode(Data.self)
        guard let value = PropertyList(contents: data)?.arrayValue?.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a property list"))
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        // Older formats only take lists and dictionaries at the top.
        let data = try PropertyListSerialization.data(
            fromPropertyList: [foundationValue], format: .binary, options: 0
        )
        var container = encoder.singleValueContainer()
        try container.encode(data)
    }
}
