import Foundation
import Security

/// Checks that the developer whose certificate is in a signature really made it. Whether Apple stands behind that
/// certificate is for iOS to decide.
enum CMSCheck {
    static func problem(with message: Data, signing directory: Data) -> String? {
        do {
            return try check(message, directory)
        } catch {
            return "the developer's signature cannot be read"
        }
    }

    private static func check(_ message: Data, _ directory: Data) throws -> String? {
        var outside = DER(message)
        var content = try outside.next(DER.Tag.sequence).reader
        guard try content.next().encoded == ObjectIdentifier.signedData else { throw DER.Problem.unsupported }
        var wrapper = try content.next(DER.Tag.explicit0).reader
        var signedData = try wrapper.next(DER.Tag.sequence).reader
        _ = try signedData.next(DER.Tag.integer)
        _ = try signedData.next(DER.Tag.set)
        _ = try signedData.next(DER.Tag.sequence)

        var certificates: [Certificate] = []
        var list = try signedData.next(DER.Tag.explicit0).reader
        while !list.isAtEnd { try certificates.append(Certificate(list.next().encoded)) }

        var signers = try signedData.next(DER.Tag.set).reader
        var signer = try signers.next(DER.Tag.sequence).reader
        _ = try signer.next(DER.Tag.integer)
        let name = try signer.next(DER.Tag.sequence).contents
        guard let certificate = certificates.first(where: { $0.issuer + $0.serialNumber == name }) else {
            return "the developer's certificate is missing"
        }
        _ = try signer.next(DER.Tag.sequence)
        let attributes = try signer.next(DER.Tag.explicit0)
        let algorithm = try signer.next(DER.Tag.sequence).encoded
        let signature = try signer.next(DER.Tag.octets).contents

        var digest: Data?
        var parts = attributes.reader
        while !parts.isAtEnd {
            var attribute = try parts.next(DER.Tag.sequence).reader
            guard try attribute.next(DER.Tag.objectIdentifier).encoded == ObjectIdentifier.messageDigest else { continue }
            var values = try attribute.next(DER.Tag.set).reader
            digest = try values.next(DER.Tag.octets).contents
        }
        guard digest == directory.sha256 else { return "the developer signed something else" }

        guard let secCertificate = SecCertificateCreateWithData(nil, certificate.encoded as CFData),
              let key = SecCertificateCopyKey(secCertificate)
        else { return "the developer's certificate has no usable key" }
        let isECDSA = algorithm == DER.sequence(ObjectIdentifier.ecdsaWithSHA256)
        let signed = DER.element(DER.Tag.set, attributes.contents)
        let valid = SecKeyVerifySignature(
            key, isECDSA ? .ecdsaSignatureMessageX962SHA256 : .rsaSignatureMessagePKCS1v15SHA256,
            signed as CFData, signature as CFData, nil
        )
        return valid ? nil : "the developer's signature is wrong"
    }
}
