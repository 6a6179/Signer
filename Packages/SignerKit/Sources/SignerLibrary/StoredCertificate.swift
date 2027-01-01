import Foundation
import Security
import SignerCore
import SignerPipeline

/// A certificate with its profile. The private key is not in here; it is in the keychain, under the same ID.
public struct StoredCertificate: Sendable, Codable, Equatable, Identifiable {
    public let id: UUID
    public var added: Date
    /// In DER.
    public var certificate: Data
    /// Those that vouch for it, for asking Apple whether it still counts.
    public var authorities: [Data]
    public var profileFile: Data
    public var standing: Standing?
    public var checked: Date?

    /// What Apple says about a certificate.
    public enum Standing: String, Sendable, Codable {
        case good
        case revoked
    }
}

/// What the keychain keeps for a certificate.
public struct CertificateSecret: Sendable, Codable, Equatable {
    public var file: Data
    public var password: String

    public init(file: Data, password: String) {
        self.file = file
        self.password = password
    }

    /// The one that a profile is for, if there are several in the file.
    public func identity(for profile: ProvisioningProfile) throws(SigningIdentity.Problem) -> SigningIdentity {
        try SigningIdentity(p12: file, password: password, wanted: profile.certificates)
    }
}

public protocol SecretStore: Sendable {
    func save(_ secret: CertificateSecret, for id: UUID) throws
    /// Nil when there is none, for instance because Signer was itself signed by another developer since.
    func secret(for id: UUID) throws -> CertificateSecret?
    func remove(_ id: UUID) throws
}

public extension RecordFolder<StoredCertificate> {
    /// Takes a certificate in after making sure that it can sign with this profile.
    func add(_ secret: CertificateSecret, profile: ProvisioningProfile,
             secrets: some SecretStore) throws -> StoredCertificate {
        let identity = try secret.identity(for: profile)
        try SigningJob.check(identity: identity, profile: profile, bundleIDs: [])
        let stored = StoredCertificate(
            id: UUID(), added: .now, certificate: identity.certificate.encoded,
            authorities: identity.authorities.map(\.encoded), profileFile: profile.file
        )
        try secrets.save(secret, for: stored.id)
        do {
            try add(stored)
        } catch {
            try? secrets.remove(stored.id)
            throw error
        }
        return stored
    }

    func remove(_ id: UUID, secrets: some SecretStore) throws {
        try secrets.remove(id)
        try remove(id)
    }
}

/// Keys and passwords in the keychain of this device. They are in no backup and on no other device.
///
/// No test runs this. It would write to the keychain of the Mac it runs on.
public struct KeychainStore: SecretStore {
    public struct Problem: Error, Equatable {
        public var status: OSStatus
    }

    private static let service = "signer.certificates"

    /// The group they are in, which is the one that has the identifier of this app for a name. That one stays the same
    /// whoever signs the next version, and nobody else has it, unless the identifier is one with a star.
    ///
    /// Without a name, iOS takes the first group in the signature. Some signers put the same one into every app, so that
    /// all of them could read the keys, and a version from another signer could not.
    private let group: String?

    /// `group` is nil when nobody knows what this app is called in its signature.
    public init(group: String? = nil) { self.group = group }

    /// Wherever it is. Looking for something goes through all groups.
    private func item(_ id: UUID) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: Self.service, kSecAttrAccount: id.uuidString,
            kSecUseDataProtectionKeychain: true,
        ]
    }

    public func save(_ secret: CertificateSecret, for id: UUID) throws {
        var item = item(id)
        item[kSecValueData] = try PropertyListEncoder().encode(secret)
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrAccessGroup] = group
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecMissingEntitlement, group != nil {
            // Not what iOS calls it, after all. Any place is better than none.
            item[kSecAttrAccessGroup] = nil
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Problem(status: status) }
    }

    /// Moves those into the group that an earlier version left somewhere else. Others can belong to a second copy of
    /// Signer, which still needs them where they are.
    public func gather(_ ids: [UUID]) {
        guard let group else { return }
        for id in ids { SecItemUpdate(item(id) as CFDictionary, [kSecAttrAccessGroup: group] as CFDictionary) }
    }

    public func secret(for id: UUID) throws -> CertificateSecret? {
        var query = item(id)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Problem(status: status) }
        return try PropertyListDecoder().decode(CertificateSecret.self, from: data)
    }

    public func remove(_ id: UUID) throws {
        let status = SecItemDelete(item(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Problem(status: status) }
    }
}
