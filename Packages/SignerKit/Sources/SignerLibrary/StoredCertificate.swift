import Foundation
import Security
import SignerCore
import SignerPipeline

/// A certificate with its profile. The private key is not in here; a `SecretStore` has it, under the same ID.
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

/// What nobody else may ever see of a certificate.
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
