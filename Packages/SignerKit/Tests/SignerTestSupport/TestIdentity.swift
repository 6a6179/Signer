import CryptoKit
import Foundation
import Security
@testable import SignerCore

/// Made-up certificates: a root, one that signs developers' certificates, and a developer's. The keys only exist in
/// memory. Nothing here goes near a keychain.
public struct TestIdentity: @unchecked Sendable {
    public let key: SecKey
    public let root: Data
    public let intermediate: Data
    public let certificate: Data

    public static let shared: Result<TestIdentity, any Error> = Result { try TestIdentity() }

    public static func identity() throws -> SigningIdentity {
        let test = try shared.get()
        return try SigningIdentity(
            key: test.key, certificate: test.certificate, others: [test.intermediate, test.root]
        )
    }

    public static let commonName = "iPhone Developer: Nobody (ABCDE12345)"

    public init(expires: String = "20400101000000Z", ellipticCurve: Bool = false) throws {
        func makeKey(_ type: CFString, _ size: Int) throws -> SecKey {
            let attributes = [
                kSecAttrKeyType: type, kSecAttrKeySizeInBits: size, kSecAttrIsPermanent: false,
            ] as [CFString: Any] as CFDictionary
            return try need(SecKeyCreateRandomKey(attributes, nil))
        }
        let rootKey = try makeKey(kSecAttrKeyTypeRSA, 2048), intermediateKey = try makeKey(kSecAttrKeyTypeRSA, 2048)
        key = try ellipticCurve ? makeKey(kSecAttrKeyTypeECSECPrimeRandom, 256) : makeKey(kSecAttrKeyTypeRSA, 2048)

        let rootName = Self.name([(ObjectIdentifier.commonName, "Test Root")])
        let intermediateName = Self.name([(ObjectIdentifier.commonName, "Test Developer Relations")])
        let leafName = Self.name([
            (ObjectIdentifier.commonName, Self.commonName), (ObjectIdentifier.organizationalUnit, "TEAM123456"),
        ])
        let marker = DER.sequence(ObjectIdentifier.developerRelations, DER.octets(DER.null))
        root = try Self.certificate(1, rootName, rootKey, by: rootName, rootKey, expires, [Self.authority])
        intermediate = try Self.certificate(
            2, intermediateName, intermediateKey, by: rootName, rootKey, expires, [Self.authority, marker]
        )
        certificate = try Self.certificate(1000, leafName, key, by: intermediateName, intermediateKey, expires, [])
    }

    /// Says that a certificate may sign others.
    private static let authority = DER.sequence(
        DER.element(DER.Tag.objectIdentifier, Data([0x55, 0x1D, 0x13])), DER.element(DER.Tag.boolean, Data([0xFF])),
        DER.octets(DER.sequence(DER.element(DER.Tag.boolean, Data([0xFF]))))
    )

    private static func name(_ parts: [(Data, String)]) -> Data {
        DER.element(DER.Tag.sequence, parts.map { DER.setOf([DER.sequence($0.0, DER.utf8($0.1))]) }.reduce(Data(), +))
    }

    private static func certificate(
        _ serial: Int64, _ subject: Data, _ key: SecKey, by issuer: Data, _ issuerKey: SecKey, _ expires: String,
        _ extensions: [Data]
    ) throws -> Data {
        let publicKey = try need(SecKeyCopyPublicKey(key))
        let keyData = try need(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data
        let isEC = SecKeyIsAlgorithmSupported(key, .sign, .ecdsaSignatureMessageX962SHA256)
        let ellipticCurve = DER.sequence(
            DER.element(DER.Tag.objectIdentifier, Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01])),
            DER.element(DER.Tag.objectIdentifier, Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]))
        )
        let algorithm = isEC ? ellipticCurve : DER.sequence(ObjectIdentifier.rsa, DER.null)
        let signatureAlgorithm = DER.sequence(ObjectIdentifier.rsaWithSHA256, DER.null)
        // Two digits for the year, which is what the standard asks for until 2050.
        func time(_ text: String) -> Data { DER.element(DER.Tag.shortTime, Data(text.dropFirst(2).utf8)) }
        let extensionList = extensions.isEmpty ? Data()
            : DER.element(0xA3, DER.element(DER.Tag.sequence, extensions.reduce(Data(), +)))
        let body = DER.element(DER.Tag.sequence, [
            DER.element(DER.Tag.explicit0, DER.integer(2)), DER.integer(serial), signatureAlgorithm, issuer,
            DER.sequence(time("20200101000000Z"), time(expires)), subject,
            DER.sequence(algorithm, DER.element(0x03, Data([0]) + keyData)), extensionList,
        ].reduce(Data(), +))
        let signature = try need(
            SecKeyCreateSignature(issuerKey, .rsaSignatureMessagePKCS1v15SHA256, body as CFData, nil)
        ) as Data
        return DER.sequence(body, signatureAlgorithm, DER.element(0x03, Data([0]) + signature))
    }

    /// The key as a file, for making a .p12 with another tool.
    public var privateKey: Data {
        get throws { try need(SecKeyCopyExternalRepresentation(key, nil)) as Data }
    }

    /// Several of them in one .p12, the way Keychain Access exports more than one certificate. The openssl of macOS cannot
    /// do that, so this puts the parts of its files together and signs the whole with the password again.
    public static func file(_ identities: [TestIdentity], password: String) throws -> Data {
        var parts = Data()
        for identity in identities {
            // A sequence of the version, the contents and the code that the password makes of them.
            var file = try first(in: identity.file(password: password)).reader
            _ = try file.next(DER.Tag.integer)
            var info = try file.next(DER.Tag.sequence).reader
            _ = try info.next(DER.Tag.objectIdentifier)
            let wrapped = try first(in: info.next(DER.Tag.explicit0).contents).octets()
            parts += try first(in: wrapped).contents
        }
        let contents = DER.element(DER.Tag.sequence, parts), salt = Data("saltsalt".utf8)
        let code = HMAC<Insecure.SHA1>.authenticationCode(
            for: contents, using: SymmetricKey(data: macKey(password: password, salt: salt))
        )
        let sha1 = DER.element(DER.Tag.objectIdentifier, Data([0x2B, 0x0E, 0x03, 0x02, 0x1A]))
        return DER.sequence(
            DER.integer(3),
            DER.sequence(ObjectIdentifier.data, DER.element(DER.Tag.explicit0, DER.octets(contents))),
            DER.sequence(
                DER.sequence(DER.sequence(sha1, DER.null), DER.octets(Data(code))),
                DER.octets(salt),
                DER.integer(1)
            )
        )
    }

    private static func first(in data: Data) throws -> DER.Element {
        var reader = DER(data)
        return try reader.next()
    }

    /// The standard has a way of its own to make a key out of a password. With a single round it is not much of one.
    private static func macKey(password: String, salt: Data) -> Data {
        func filled(_ data: Data) -> Data { Data((0 ..< 64).map { data[$0 % data.count] }) }
        let text = Data(password.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] } + [0, 0])
        return Data(Insecure.SHA1.hash(data: Data(repeating: 3, count: 64) + filled(salt) + filled(text)))
    }

    /// All of it as a .p12, made with the openssl of macOS. That one only knows the older ciphers. Files from newer
    /// versions, with AES and SHA-256, were tried by hand on macOS and in the iOS 26.5 simulator, and both read them.
    /// What neither reads is AES with a key derived through SHA-1.
    public func file(password: String, options: [String] = []) throws -> Data {
        try Programs.withFolder { folder in
            func pem(_ data: Data, _ kind: String) -> String {
                let lines = data.base64EncodedString(options: .lineLength64Characters)
                return "-----BEGIN \(kind)-----\n\(lines)\n-----END \(kind)-----\n"
            }
            let input = folder.appending(path: "in.pem"), output = folder.appending(path: "out.p12")
            let text = try pem(privateKey, "RSA PRIVATE KEY") + pem(certificate, "CERTIFICATE")
                + pem(intermediate, "CERTIFICATE") + pem(root, "CERTIFICATE")
            try Data(text.utf8).write(to: input)
            try Programs.run("/usr/bin/openssl", [
                "pkcs12", "-export", "-in", input.path, "-out", output.path, "-passout", "pass:\(password)",
            ] + options)
            return try Data(contentsOf: output)
        }
    }
}
