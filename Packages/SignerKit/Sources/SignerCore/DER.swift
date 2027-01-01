import Foundation

/// DER, the encoding certificates, profiles and signatures are written in. It also reads the
/// open-ended lengths that BER allows, because some tools write profiles that way.
struct DER {
    enum Problem: Error, Equatable {
        case truncated
        case unexpected(tag: UInt8)
        case unsupported
    }

    enum Tag {
        static let boolean: UInt8 = 0x01
        static let integer: UInt8 = 0x02
        static let octets: UInt8 = 0x04
        static let objectIdentifier: UInt8 = 0x06
        static let utf8: UInt8 = 0x0C
        static let shortTime: UInt8 = 0x17
        static let longTime: UInt8 = 0x18
        static let sequence: UInt8 = 0x30
        static let set: UInt8 = 0x31
        /// `[0]`, wrapped around another element.
        static let explicit0: UInt8 = 0xA0
        /// An octet string cut into pieces.
        static let octetsInPieces: UInt8 = 0x24
    }

    struct Element: Equatable {
        var tag: UInt8
        var contents: Data
        /// The element with its tag and length, as it was in the input.
        var encoded: Data

        /// A reader for what is inside.
        var reader: DER {
            DER(contents)
        }
    }

    private var rest: Data
    private let depth: Int

    /// Nothing real nests deeper, and an open-ended length is found by going through everything inside it.
    private static let deepest = 32

    init(_ data: Data) {
        self.init(data, depth: 0)
    }

    private init(_ data: Data, depth: Int) {
        rest = data
        self.depth = depth
    }

    var isAtEnd: Bool {
        rest.isEmpty
    }

    mutating func next() throws(Problem) -> Element {
        let start = rest
        guard let tag = rest.popFirst() else { throw .truncated }
        // Tags above 30 take several bytes. None of the formats read here has any.
        guard tag & 0x1F != 0x1F else { throw .unsupported }
        guard let first = rest.popFirst() else { throw .truncated }

        let contents: Data
        switch first {
        case 0 ..< 0x80:
            contents = try take(Int(first))
        case 0x80:
            contents = try takeOpenEnded(tag: tag)
        case 0x81 ... 0x84:
            var length = 0
            for _ in 0 ..< first & 0x7F {
                guard let byte = rest.popFirst() else { throw .truncated }
                length = length << 8 | Int(byte)
            }
            contents = try take(length)
        default:
            throw .unsupported
        }
        return Element(tag: tag, contents: contents, encoded: start.prefix(start.count - rest.count))
    }

    mutating func next(_ tag: UInt8) throws(Problem) -> Element {
        let element = try next()
        guard element.tag == tag else { throw .unexpected(tag: element.tag) }
        return element
    }

    private mutating func take(_ length: Int) throws(Problem) -> Data {
        guard length <= rest.count else { throw .truncated }
        defer { rest = rest.dropFirst(length) }
        return rest.prefix(length)
    }

    /// Everything up to the two zero bytes that close an element without a length.
    private mutating func takeOpenEnded(tag: UInt8) throws(Problem) -> Data {
        guard tag & 0x20 != 0, depth < Self.deepest else { throw .unsupported }
        let whole = rest
        var inside = DER(rest, depth: depth + 1)
        while !inside.rest.starts(with: [0, 0]) {
            _ = try inside.next()
        }
        let length = whole.count - inside.rest.count
        rest = inside.rest.dropFirst(2)
        return whole.prefix(length)
    }
}

extension DER.Element {
    /// The bytes of an octet string, put back together when it was cut into pieces.
    func octets() throws(DER.Problem) -> Data {
        switch tag {
        case DER.Tag.octets:
            return contents
        case DER.Tag.octetsInPieces:
            var whole = Data()
            var pieces = reader
            while !pieces.isAtEnd {
                try whole.append(pieces.next(DER.Tag.octets).contents)
            }
            return whole
        default:
            throw .unexpected(tag: tag)
        }
    }
}

// MARK: - Writing

extension DER {
    static func element(_ tag: UInt8, _ contents: Data) -> Data {
        var element = Data([tag])
        if contents.count < 0x80 {
            element.append(UInt8(contents.count))
        } else {
            let bytes = withUnsafeBytes(of: UInt64(contents.count).bigEndian) { Array($0.drop { $0 == 0 }) }
            element.append(0x80 | UInt8(bytes.count))
            element.append(contentsOf: bytes)
        }
        return element + contents
    }

    static func sequence(_ elements: Data...) -> Data {
        element(Tag.sequence, elements.reduce(Data(), +))
    }

    /// The elements of a set come in the order of their bytes.
    static func setOf(_ elements: [Data], tag: UInt8 = Tag.set) -> Data {
        let sorted = elements.sorted { $0.lexicographicallyPrecedes($1) }
        return element(tag, sorted.reduce(Data(), +))
    }

    static func integer(_ value: Int64) -> Data {
        var bytes = withUnsafeBytes(of: value.bigEndian) { Array($0) }
        // The shortest form that still has the right sign in its first bit.
        while bytes.count > 1, (bytes[0] == 0 && bytes[1] < 0x80) || (bytes[0] == 0xFF && bytes[1] >= 0x80) {
            bytes.removeFirst()
        }
        return element(Tag.integer, Data(bytes))
    }

    static func octets(_ contents: Data) -> Data { element(Tag.octets, contents) }

    static func utf8(_ text: String) -> Data { element(Tag.utf8, Data(text.utf8)) }

    static let null = Data([0x05, 0x00])
}

/// The numbers that stand for algorithms and kinds of contents, already encoded.
enum ObjectIdentifier {
    static let data = identifier([42, 840, 113_549, 1, 7, 1])
    static let signedData = identifier([42, 840, 113_549, 1, 7, 2])
    static let contentType = identifier([42, 840, 113_549, 1, 9, 3])
    static let messageDigest = identifier([42, 840, 113_549, 1, 9, 4])
    static let signingTime = identifier([42, 840, 113_549, 1, 9, 5])
    static let sha256 = identifier([96, 840, 1, 101, 3, 4, 2, 1])
    static let rsa = identifier([42, 840, 113_549, 1, 1, 1])
    static let rsaWithSHA256 = identifier([42, 840, 113_549, 1, 1, 11])
    static let ecdsaWithSHA256 = identifier([42, 840, 10045, 4, 3, 2])
    static let commonName = identifier([85, 4, 3])
    static let organizationalUnit = identifier([85, 4, 11])
    /// Apple's list of what a code signature is for, as a property list.
    static let codeHashes = identifier([42, 840, 113_635, 100, 9, 1])
    /// The same, with the full hash and the algorithm it was made with.
    static let codeHashesWithAlgorithm = identifier([42, 840, 113_635, 100, 9, 2])
    /// Marks the certificate that Apple signs developers' certificates with.
    static let developerRelations = identifier([42, 840, 113_635, 100, 6, 2, 1])

    /// The first number stands for two: 42 is `1.2`, 85 is `2.5` and 96 is `2.16`.
    private static func identifier(_ numbers: [UInt32]) -> Data {
        var contents = Data()
        for number in numbers {
            var groups = [UInt8(number & 0x7F)]
            var rest = number >> 7
            while rest > 0 {
                groups.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
                rest >>= 7
            }
            contents.append(contentsOf: groups)
        }
        return DER.element(DER.Tag.objectIdentifier, contents)
    }
}
