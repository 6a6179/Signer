import Foundation

/// The proof of who signed: the hash of the code directory, signed with the developer's key, with the certificates that
/// lead from there to Apple.
enum CMSSignature {
    static func make(
        for directory: Data, by identity: SigningIdentity, at date: Date
    ) throws(SigningIdentity.Problem) -> Data {
        let attributes = attributes(hash: directory.sha256, date: date)
        // What gets signed is the list of attributes on its own, as a set.
        let signature = try identity.signature(for: DER.setOf(attributes))
        return message(attributes, signature: signature, by: identity)
    }

    /// How large it gets, which has to be known before there is anything to sign.
    static func size(for identity: SigningIdentity, at date: Date) -> Int {
        let attributes = attributes(hash: Data(count: 32), date: date)
        return message(attributes, signature: Data(count: identity.signatureSize), by: identity).count
    }

    private static let sha256 = DER.sequence(ObjectIdentifier.sha256, DER.null)

    private static func attributes(hash: Data, date: Date) -> [Data] {
        // The property list has the hash cut to twenty bytes, which is how the rest of the system names a program.
        let list = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>cdhashes</key>
        \t<array>
        \t\t<data>
        \t\t\(hash.prefix(20).base64EncodedString())
        \t\t</data>
        \t</array>
        </dict>
        </plist>

        """
        return [
            attribute(ObjectIdentifier.contentType, ObjectIdentifier.data),
            attribute(ObjectIdentifier.signingTime, time(date)),
            attribute(ObjectIdentifier.messageDigest, DER.octets(hash)),
            attribute(ObjectIdentifier.codeHashesWithAlgorithm, DER.sequence(ObjectIdentifier.sha256, DER.octets(hash))),
            attribute(ObjectIdentifier.codeHashes, DER.octets(Data(list.utf8))),
        ]
    }

    private static func attribute(_ kind: Data, _ value: Data) -> Data {
        DER.sequence(kind, DER.setOf([value]))
    }

    /// With two digits for the year. The format changes in 2050.
    private static func time(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let numbers = [(parts.year ?? 0) % 100, parts.month, parts.day, parts.hour, parts.minute, parts.second]
        let text = numbers.map { String(format: "%02d", $0 ?? 0) }.joined() + "Z"
        return DER.element(DER.Tag.shortTime, Data(text.utf8))
    }

    private static func message(_ attributes: [Data], signature: Data, by identity: SigningIdentity) -> Data {
        let certificate = identity.certificate
        let signer = DER.sequence(
            DER.integer(1),
            DER.sequence(certificate.issuer, certificate.serialNumber),
            sha256,
            DER.setOf(attributes, tag: DER.Tag.explicit0),
            identity.algorithmIdentifier,
            DER.octets(signature)
        )
        let signedData = DER.sequence(
            DER.integer(1),
            DER.setOf([sha256]),
            // The code directory itself is not in here, only next to it.
            DER.sequence(ObjectIdentifier.data),
            DER.setOf(([certificate] + identity.authorities).map(\.encoded), tag: DER.Tag.explicit0),
            DER.setOf([signer])
        )
        return DER.sequence(ObjectIdentifier.signedData, DER.element(DER.Tag.explicit0, signedData))
    }
}
