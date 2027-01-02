import Foundation
@testable import SignerLibrary
import SignerTestSupport
import Synchronization
import Testing

struct SealedStoreTests {
    private final class Folder {
        let url = FileManager.default.temporaryDirectory.appending(path: "signer-tests-\(UUID().uuidString)")
        init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }
        func callAsFunction(_ path: String) -> URL { url.appending(path: path) }
    }

    /// Stands in for the keychain.
    private final class Keys: KeyStore {
        let all = Mutex<[UUID: Data]>([:]), old = Mutex<[UUID: Data]>([:])
        func save(_ key: Data, for id: UUID) { all.withLock { $0[id] = key } }
        func key(for id: UUID) -> Data? { all.withLock { $0[id] } }
        func remove(_ id: UUID) { all.withLock { $0[id] = nil } }
        func gather(_: UUID) {}
        func oldSecret(for id: UUID) -> Data? { old.withLock { $0[id] } }
        func removeOldSecret(_ id: UUID) { old.withLock { $0[id] = nil } }
    }

    private let secret = CertificateSecret(file: Data("the private key".utf8), password: "open sesame")

    @Test func neitherHalfIsEnough() throws {
        let folder = try Folder(), keys = Keys(), id = UUID()
        let store = try SealedStore(folder: folder("keys"), keys: keys)
        #expect(try store.secret(for: id) == nil)
        try store.save(secret, for: id)
        #expect(try SealedStore(folder: folder("keys"), keys: keys).secret(for: id) == secret)

        let file = folder("keys").appending(path: id.uuidString)
        for half in try [Data(contentsOf: file), #require(keys.key(for: id))] {
            #expect(half.range(of: secret.file) == nil && half.range(of: Data(secret.password.utf8)) == nil)
        }
        let values = try folder("keys").resourceValues(forKeys: [URLResourceKey.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        #expect(try SealedStore(folder: folder("empty"), keys: keys).secret(for: id) == nil)

        try store.remove(id)
        #expect(!FileManager.default.fileExists(atPath: file.path) && keys.all.withLock { $0.isEmpty })
        try store.remove(id)
    }

    /// Other apps can delete what is in a keychain group that they share, or put something else there.
    @Test func survivesOthersInTheKeychain() throws {
        let folder = try Folder(), keys = Keys(), id = UUID(), other = UUID()
        let store = try SealedStore(folder: folder("keys"), keys: keys)
        try store.save(secret, for: id)
        try store.save(CertificateSecret(file: Data("other".utf8), password: ""), for: other)
        let right = try #require(keys.key(for: id))
        for wrong in try [Data(), Data(count: 32), Data(count: 1000), #require(keys.key(for: other))] {
            keys.save(wrong, for: id)
            #expect(try store.secret(for: id) == nil)
        }
        // What an earlier version would have left there counts for nothing once there is a file.
        try keys.old.withLock { $0[id] = try PropertyListEncoder().encode(CertificateSecret(file: Data(), password: "x")) }
        keys.remove(id)
        #expect(try store.secret(for: id) == nil)
        keys.save(right, for: id)
        #expect(try store.secret(for: id) == secret)
        // And it goes as soon as the file has proven to be good.
        #expect(keys.old.withLock { $0.isEmpty })

        // One file in place of another one, with its key.
        let files = [id, other].map { folder("keys").appending(path: $0.uuidString) }
        try FileManager.default.removeItem(at: files[0])
        try FileManager.default.copyItem(at: files[1], to: files[0])
        try keys.save(#require(keys.key(for: other)), for: id)
        #expect(try store.secret(for: id) == nil)
    }

    /// The first versions had everything in the keychain.
    @Test func takesOverWhatWasThere() throws {
        let folder = try Folder(), keys = Keys(), id = UUID(), broken = UUID()
        try keys.old.withLock { try ($0[id], $0[broken]) = (PropertyListEncoder().encode(secret), Data([1, 2])) }
        let store = try SealedStore(folder: folder("keys"), keys: keys)
        store.tidy([id, broken, UUID()])
        #expect(keys.old.withLock { Array($0.keys) } == [broken])
        #expect(try store.secret(for: id) == secret && store.secret(for: broken) == nil)
    }
}
