import Foundation
import Security

/// A developer's certificate with its private key. The key stays inside Apple's Security framework: it is asked to sign
/// something and never handed out.
public struct SigningIdentity: @unchecked Sendable {
    public enum Problem: Error, Equatable {
        case wrongPassword
        /// The file is not a .p12, or there is no certificate with a private key in it.
        case notAnIdentity
        case unsupportedKey
        /// None of Apple's certificates stands behind this one.
        case notFromApple
        case cannotSign(String)
    }

    public let certificate: Certificate
    /// Whoever vouches for the certificate, up to the root.
    public let authorities: [Certificate]
    // Both are immutable and documented as safe to use from any thread, which the SDK does not say in Swift's terms.
    private let key: SecKey
    private let algorithm: SecKeyAlgorithm
    /// The name of the algorithm, as it goes into the signature.
    let algorithmIdentifier: Data
    /// The longest signature the key makes.
    let signatureSize: Int

    /// Whether a file starts like a .p12, which is a sequence that begins with the number 3. Certificates and many other
    /// things are sequences too, and begin with something else.
    public static func isLikely(_ file: Data) -> Bool {
        var start = file.prefix(16)
        guard start.popFirst() == DER.Tag.sequence, let length = start.popFirst() else { return false }
        // Long lengths take more bytes, and this says how many.
        if length > 0x80 { start = start.dropFirst(Int(length & 0x7F)) }
        return start.starts(with: DER.integer(3))
    }

    /// Reads a .p12 file. Nothing goes into a keychain: it only exists in memory.
    ///
    /// There can be several certificates with keys in one, in no particular order. Those that the caller has a use for
    /// are `wanted`.
    public init(p12 file: Data, password: String, wanted: [Data] = []) throws(Problem) {
        let options = [
            kSecImportExportPassphrase: password, kSecImportToMemoryOnly: true,
        ] as [CFString: Any] as CFDictionary
        var imported: CFArray?
        switch SecPKCS12Import(file as CFData, options, &imported) {
        case errSecSuccess: break
        case errSecAuthFailed, errSecPkcs12VerifyFailure: throw .wrongPassword
        default: throw .notAnIdentity
        }

        let found = (imported as? [[CFString: Any]] ?? []).compactMap(Self.contents)
        guard let best = found.first(where: { wanted.contains($0.certificate) }) ?? found.first else {
            throw .notAnIdentity
        }
        try self.init(key: best.key, certificate: best.certificate, others: best.chain)
    }

    private static func contents(of item: [CFString: Any]) -> (key: SecKey, certificate: Data, chain: [Data])? {
        guard let value = item[kSecImportItemIdentity], CFGetTypeID(value as CFTypeRef) == SecIdentityGetTypeID() else {
            return nil
        }
        let identity = value as! SecIdentity // Its type was checked just above; the compiler wants this spelling.
        var certificate: SecCertificate?
        var key: SecKey?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess,
              SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess,
              let certificate, let key
        else { return nil }
        let chain = item[kSecImportItemCertChain] as? [SecCertificate] ?? []
        return (key, SecCertificateCopyData(certificate) as Data, chain.map { SecCertificateCopyData($0) as Data })
    }

    /// `others` are certificates that may belong to the chain. Apple's own are known already.
    init(key: SecKey, certificate: Data, others: [Data] = []) throws(Problem) {
        guard let certificate = try? Certificate(certificate) else { throw .notAnIdentity }
        self.key = key
        self.certificate = certificate

        if SecKeyIsAlgorithmSupported(key, .sign, .rsaSignatureMessagePKCS1v15SHA256) {
            algorithm = .rsaSignatureMessagePKCS1v15SHA256
            algorithmIdentifier = DER.sequence(ObjectIdentifier.rsaWithSHA256, DER.null)
            signatureSize = SecKeyGetBlockSize(key)
        } else if SecKeyIsAlgorithmSupported(key, .sign, .ecdsaSignatureMessageX962SHA256) {
            algorithm = .ecdsaSignatureMessageX962SHA256
            algorithmIdentifier = DER.sequence(ObjectIdentifier.ecdsaWithSHA256)
            // Two numbers of the size of the key, each with a tag, a length and maybe a leading zero.
            signatureSize = 2 * (SecKeyGetBlockSize(key) + 3) + 3
        } else {
            throw .unsupportedKey
        }

        let known = AppleAuthorities.certificates + others.compactMap { try? Certificate($0) }
        var authorities: [Certificate] = []
        var last = certificate
        while last.issuer != last.subject {
            guard authorities.count < 4, let next = known.first(where: { $0.subject == last.issuer }) else {
                throw .notFromApple
            }
            authorities.append(next)
            last = next
        }
        self.authorities = authorities
    }

    func signature(for message: Data) throws(Problem) -> Data {
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, algorithm, message as CFData, &error) else {
            throw .cannotSign(error.map { ($0.takeRetainedValue() as any Error).localizedDescription } ?? "unknown")
        }
        return signature as Data
    }

    /// The team the certificate belongs to.
    public var teamID: String? { certificate.organizationalUnit }
}
