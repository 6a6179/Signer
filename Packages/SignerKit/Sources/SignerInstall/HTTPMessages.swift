import Foundation

/// The little of HTTP/1.1 that serving one file takes.
struct HTTPRequest: Equatable {
    var method: String
    var path: String
    /// Names in lower case.
    var headers: [String: String]

    /// Nil when it is not a request this server can make sense of.
    init?(head: Data) {
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")[...]
        guard let requestLine = lines.popFirst()?.split(separator: " ", omittingEmptySubsequences: false),
              requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1."), requestLine[1].hasPrefix("/")
        else { return nil }

        method = String(requestLine[0])
        path = String(requestLine[1].prefix { $0 != "?" })
        headers = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { return nil }
            let name = line[..<colon].lowercased()
            // A name that comes twice could be read two ways, and nothing legitimate sends one here.
            guard headers[name] == nil else { return nil }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
    }
}

/// Which part of a file a `Range` header asks for.
enum ByteRange: Equatable {
    case whole
    case part(Range<Int64>)
    case unsatisfiable

    init(header: String?, size: Int64) {
        guard let header, header.hasPrefix("bytes=") else { self = .whole; return }
        let spec = header.dropFirst("bytes=".count).trimmingCharacters(in: .whitespaces)
        // Several ranges at once would need a multipart answer. A server may ignore the header instead, so do that.
        guard !spec.contains(","), let dash = spec.firstIndex(of: "-") else { self = .whole; return }
        let first = spec[..<dash], last = spec[spec.index(after: dash)...]

        switch (Self.number(first), Self.number(last), first.isEmpty, last.isEmpty) {
        case let (start?, end?, _, _):
            guard start <= end else { self = .whole; return }
            self = start < size ? .part(start ..< min(end, size - 1) + 1) : .unsatisfiable
        case let (start?, nil, _, true):
            self = start < size ? .part(start ..< size) : .unsatisfiable
        case let (nil, count?, true, _):
            self = count > 0 && size > 0 ? .part(max(0, size - count) ..< size) : .unsatisfiable
        default:
            self = .whole
        }
    }

    private static func number(_ text: some StringProtocol) -> Int64? {
        guard !text.isEmpty, text.utf8.allSatisfy({ (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains($0) }) else {
            return nil
        }
        return Int64(text)
    }
}

/// Which bytes of a file have gone out, counting each one once. Downloads get interrupted and resumed, and adding up
/// what was sent would run past 100 %.
struct SentBytes {
    private var ranges = RangeSet<Int64>()
    private(set) var count: Int64 = 0

    mutating func add(_ range: Range<Int64>) {
        guard !range.isEmpty else { return }
        ranges.insert(contentsOf: range)
        count = ranges.ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }
}
