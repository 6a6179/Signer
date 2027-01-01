import Foundation

/// The parts of a certificate that signing needs.
public struct Certificate: Sendable, Equatable {
    public enum Problem: Error, Equatable {
        case unreadable
    }

    /// The certificate itself, in DER.
    public let encoded: Data
    public let commonName: String?
    /// For a developer's certificate this is the ten characters of the team ID.
    public let organizationalUnit: String?
    public let starts: Date
    public let expires: Date

    let serialNumber: Data
    let issuer: Data
    let subject: Data

    public init(_ encoded: Data) throws(Problem) {
        do {
            var outside = DER(encoded)
            var certificate = try outside.next(DER.Tag.sequence).reader
            var body = try certificate.next(DER.Tag.sequence).reader
            var element = try body.next()
            // The version comes first, unless it is the very first version.
            if element.tag == DER.Tag.explicit0 { element = try body.next() }
            guard element.tag == DER.Tag.integer else { throw Problem.unreadable }
            serialNumber = Data(element.encoded)
            _ = try body.next(DER.Tag.sequence)
            issuer = try Data(body.next(DER.Tag.sequence).encoded)
            var validity = try body.next(DER.Tag.sequence).reader
            starts = try Self.date(validity.next())
            expires = try Self.date(validity.next())
            let subject = try body.next(DER.Tag.sequence)
            self.subject = Data(subject.encoded)
            commonName = try Self.text(ObjectIdentifier.commonName, in: subject)
            organizationalUnit = try Self.text(ObjectIdentifier.organizationalUnit, in: subject)
            self.encoded = Data(encoded)
        } catch {
            throw .unreadable
        }
    }

    /// A name is a list of sets, each with a kind and a text in it.
    private static func text(_ kind: Data, in name: DER.Element) throws -> String? {
        var parts = name.reader
        while !parts.isAtEnd {
            var set = try parts.next(DER.Tag.set).reader
            while !set.isAtEnd {
                var pair = try set.next(DER.Tag.sequence).reader
                guard try pair.next(DER.Tag.objectIdentifier).encoded == kind else { continue }
                return try String(data: pair.next().contents, encoding: .utf8)
            }
        }
        return nil
    }

    private static func date(_ element: DER.Element) throws -> Date {
        guard var text = String(data: element.contents, encoding: .ascii) else { throw Problem.unreadable }
        // The short form has two digits for the year, which mean 1950 to 2049.
        if element.tag == DER.Tag.shortTime {
            guard let year = Int(text.prefix(2)) else { throw Problem.unreadable }
            text = (year < 50 ? "20" : "19") + text
        } else if element.tag != DER.Tag.longTime {
            throw Problem.unreadable
        }
        guard let date = try? Date(text, strategy: Self.time) else { throw Problem.unreadable }
        return date
    }

    private static let time = Date.VerbatimFormatStyle(
        format: "\(year: .padded(4))\(month: .twoDigits)\(day: .twoDigits)\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)Z",
        locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: Calendar(identifier: .gregorian)
    ).parseStrategy
}
