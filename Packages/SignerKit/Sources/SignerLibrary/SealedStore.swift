import CryptoKit
import Foundation
import Security
import Synchronization

/// Keys and passwords in files that only open with another key, which is in the keychain of this device. They are in no
/// backup and on no other device.
///
/// Either half is worth nothing alone, and there is a reason for having two. With a profile for one app, all apps have the
/// same identifier, and the keychain lets every one of them read, change and delete what is stored under it. What it does
/// not give them is the folder of this app.
public final class SealedStore: SecretStore {
    private let folder: URL
    private let keys: any KeyStore
    #if os(macOS)
        /// A Mac with a locked screen lets nobody write such a file, and the tests should not care.
        private static let writing: Data.WritingOptions = .atomic
    #else
        private static let writing: Data.WritingOptions = [.atomic, .completeFileProtection]
    #endif
    /// The two halves have to change together.
    private let lock = Mutex(())

    public init(folder: URL, keys: any KeyStore) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var folder = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        self.folder = folder
        self.keys = keys
    }

    private func file(_ id: UUID) -> URL { folder.appending(path: id.uuidString) }
    /// Ties the contents to the name, so that no file can stand in for another one.
    private func name(_ id: UUID) -> Data { Data(id.uuidString.utf8) }

    public func save(_ secret: CertificateSecret, for id: UUID) throws {
        try lock.withLock { _ in try seal(secret, for: id) }
    }

    private func seal(_ secret: CertificateSecret, for id: UUID) throws {
        let key = SymmetricKey(size: .bits256)
        let box = try AES.GCM.seal(PropertyListEncoder().encode(secret), using: key, authenticating: name(id))
        guard let sealed = box.combined else { throw CryptoKitError.incorrectParameterSize }
        try keys.save(key.withUnsafeBytes { Data($0) }, for: id)
        do {
            try sealed.write(to: file(id), options: Self.writing)
        } catch {
            try? keys.remove(id)
            throw error
        }
    }

    public func secret(for id: UUID) throws -> CertificateSecret? {
        try lock.withLock { _ in
            guard FileManager.default.fileExists(atPath: file(id).path) else { return try adopt(id) }
            guard let key = try keys.key(for: id) else { return nil }
            let sealed = try Data(contentsOf: file(id))
            // Somebody else who can write to the keychain group can have put another key there. That is as good as none.
            guard let box = try? AES.GCM.SealedBox(combined: sealed),
                  let secret = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: name(id))
            else { return nil }
            let result = try PropertyListDecoder().decode(CertificateSecret.self, from: secret)
            // Still there when something came between the two steps of `adopt`.
            keys.removeOldSecret(id)
            return result
        }
    }

    /// Earlier versions had the whole secret in the keychain.
    private func adopt(_ id: UUID) throws -> CertificateSecret? {
        guard let old = try keys.oldSecret(for: id),
              let secret = try? PropertyListDecoder().decode(CertificateSecret.self, from: old) else { return nil }
        try seal(secret, for: id)
        keys.removeOldSecret(id)
        return secret
    }

    public func remove(_ id: UUID) throws {
        try lock.withLock { _ in
            try keys.remove(id)
            keys.removeOldSecret(id)
            guard FileManager.default.fileExists(atPath: file(id).path) else { return }
            try FileManager.default.removeItem(at: file(id))
        }
    }

    /// Brings everything into its final form that an earlier version, or one that was signed in another way, has left.
    public func tidy(_ ids: [UUID]) {
        for id in ids {
            keys.gather(id)
            _ = try? secret(for: id)
        }
    }
}

/// Where the keys to the files are.
public protocol KeyStore: Sendable {
    func save(_ key: Data, for id: UUID) throws
    func key(for id: UUID) throws -> Data?
    func remove(_ id: UUID) throws
    /// Moves one to where it belongs by now.
    func gather(_ id: UUID)
    func oldSecret(for id: UUID) throws -> Data?
    func removeOldSecret(_ id: UUID)
}

/// The keychain of this device.
///
/// No test runs this. It would write to the keychain of the Mac it runs on.
public struct KeychainKeys: KeyStore {
    public struct Problem: Error, Equatable {
        public var status: OSStatus
    }

    private static let service = "signer.keys", oldService = "signer.certificates"

    /// Nil when nobody knows what this app is called in its signature. Without a name, iOS takes the first group in the
    /// signature. Some signers put the same one into every app.
    private let group: String?

    public init(group: String? = nil) { self.group = group }

    /// Wherever it is. Looking for something goes through all groups.
    private func item(_ id: UUID, _ service: String = service) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: id.uuidString,
            kSecUseDataProtectionKeychain: true,
        ]
    }

    public func save(_ key: Data, for id: UUID) throws {
        try remove(id)
        var item = item(id)
        item[kSecValueData] = key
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

    public func key(for id: UUID) throws -> Data? {
        // In the other groups, somebody else can have one of the same name.
        var first = item(id)
        first[kSecAttrAccessGroup] = group
        return try (group == nil ? nil : try? read(first)) ?? read(item(id))
    }

    private func read(_ item: [CFString: Any]) throws -> Data? {
        var query = item
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Problem(status: status) }
        return data
    }

    public func remove(_ id: UUID) throws {
        let status = SecItemDelete(item(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Problem(status: status) }
    }

    public func gather(_ id: UUID) {
        guard let group else { return }
        SecItemUpdate(item(id) as CFDictionary, [kSecAttrAccessGroup: group] as CFDictionary)
    }

    public func oldSecret(for id: UUID) throws -> Data? { try read(item(id, Self.oldService)) }
    public func removeOldSecret(_ id: UUID) { SecItemDelete(item(id, Self.oldService) as CFDictionary) }
}
