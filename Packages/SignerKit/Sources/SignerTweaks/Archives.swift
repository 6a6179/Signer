import Foundation
import SignerStrings

/// The outer layer of a Debian package: a few files, one behind the other.
enum ArArchive {
    static func members(of data: Data) throws -> [(name: String, contents: Data)] {
        guard data.starts(with: Data("!<arch>\n".utf8)) else { throw Decompression.Problem.damaged }
        var rest = data.dropFirst(8), members: [(name: String, contents: Data)] = []
        while rest.count >= 60, members.count < 100 {
            let header = rest.prefix(60)
            func field(_ start: Int, _ length: Int) -> String {
                String(decoding: header.dropFirst(start).prefix(length), as: UTF8.self).trimmingCharacters(in: .whitespaces)
            }
            guard header.suffix(2) == Data("`\n".utf8), let size = Int(field(48, 10)), size >= 0,
                  size <= rest.count - 60
            else { throw Decompression.Problem.damaged }
            let name = field(0, 16)
            members.append((name.hasSuffix("/") ? String(name.dropLast()) : name, rest.dropFirst(60).prefix(size)))
            // Files start at even places.
            rest = rest.dropFirst(60 + size + size % 2)
        }
        return members
    }
}

/// The inner layer, with all files and folders.
enum TarArchive {
    struct Entry: Equatable {
        enum Kind: Equatable {
            case file(Data)
            /// Where it leads, as it is written there.
            case link(String)
        }

        /// Without anything that leads out of the folder it gets unpacked into.
        var path: String
        var kind: Kind
    }

    private static let block = 512

    /// Calls `body` for every file and link whose path makes sense.
    static func read(_ data: Data, _ body: (Entry) throws -> Void) throws {
        var rest = data
        // Paths that are too long for the field stand in an entry of their own before the one they belong to.
        var longPath: String?, longLink: String?, longSize: Int?
        while rest.count >= block {
            let header = rest.prefix(block)
            rest = rest.dropFirst(block)
            // The end is marked with empty blocks.
            if header.allSatisfy({ $0 == 0 }) { return }
            guard hasRightSum(header) else { throw Decompression.Problem.damaged }

            let size = try longSize ?? number(header.dropFirst(124).prefix(12))
            guard size >= 0, size <= rest.count else { throw Decompression.Problem.damaged }
            let contents = rest.prefix(size)
            rest = rest.dropFirst((size + block - 1) / block * block)

            let kind = header[header.startIndex + 156]
            switch kind {
            case UInt8(ascii: "L"): longPath = text(contents)
            case UInt8(ascii: "K"): longLink = text(contents)
            case UInt8(ascii: "x"):
                let fields = extended(contents)
                longPath = fields["path"] ?? longPath
                longLink = fields["linkpath"] ?? longLink
                longSize = fields["size"].flatMap { Int($0) }
            case UInt8(ascii: "g"): break
            default:
                defer { (longPath, longLink, longSize) = (nil, nil, nil) }
                let name = text(header.prefix(100)), prefix = text(header.dropFirst(345).prefix(155))
                let hasPrefix = header.dropFirst(257).starts(with: Data("ustar\0".utf8)) && !prefix.isEmpty
                guard let path = clean(longPath ?? (hasPrefix ? "\(prefix)/\(name)" : name)) else { continue }
                switch kind {
                case 0, UInt8(ascii: "0"), UInt8(ascii: "7"): try body(Entry(path: path, kind: .file(contents)))
                case UInt8(ascii: "1"), UInt8(ascii: "2"):
                    try body(Entry(path: path, kind: .link(longLink ?? text(header.dropFirst(157).prefix(100)))))
                default: break
                }
            }
        }
    }

    /// Without dots and slashes that mean nothing. Nil when it is empty or leads somewhere else.
    static func clean(_ path: String) -> String? {
        let parts = path.pathParts.filter { !$0.isEmpty && $0 != "." }
        return !parts.isEmpty && parts.allSatisfy(\.isFileName) ? parts.joined(separator: "/") : nil
    }

    private static func text(_ field: Data) -> String { String(decoding: field.prefix { $0 != 0 }, as: UTF8.self) }

    /// Octal digits, or a plain number when the first bit is set, which is for files that are too large for that.
    private static func number(_ field: Data) throws -> Int {
        if let first = field.first, first & 0x80 != 0 {
            let digits = field.dropFirst().drop { $0 == 0 }
            guard digits.count < 8 else { throw Decompression.Problem.damaged }
            return digits.reduce(0) { $0 << 8 | Int($1) }
        }
        let digits = text(field).trimmingCharacters(in: .whitespaces)
        guard let number = digits.isEmpty ? 0 : Int(digits, radix: 8) else { throw Decompression.Problem.damaged }
        return number
    }

    /// Every header has the sum of its bytes in it, counted as if there were spaces in that place.
    private static func hasRightSum(_ header: Data) -> Bool {
        let field = header.startIndex + 148 ..< header.startIndex + 156
        let sum = header.indices.reduce(0) { $0 + (field.contains($1) ? 32 : Int(header[$1])) }
        return (try? number(header[field])) == sum
    }

    /// Lines of the form `length key=value`.
    private static func extended(_ contents: Data) -> [String: String] {
        var fields: [String: String] = [:], rest = contents
        while let space = rest.firstIndex(of: UInt8(ascii: " ")),
              let length = Int(String(decoding: rest[rest.startIndex ..< space], as: UTF8.self)),
              length > space - rest.startIndex + 1, length <= rest.count {
            let line = String(decoding: rest[(space + 1)...].prefix(length - (space - rest.startIndex) - 1), as: UTF8.self)
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts
                .count ==
                2 { fields[String(parts[0])] = String(parts[1].drop { $0 == "\n" }).trimmingCharacters(in: .newlines) }
            rest = rest.dropFirst(length)
        }
        return fields
    }
}
