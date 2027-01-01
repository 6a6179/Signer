import CryptoKit
import Foundation
import SignerStrings

/// The list of all files in a bundle with their hashes, `_CodeSignature/CodeResources`. The signature covers the list,
/// and through it everything in the bundle that is not code.
enum ResourceSeal {
    struct Hashes: Sendable, Equatable {
        /// Only the older half of the list has these.
        var sha1: Data
        var sha256: Data
    }

    static let folderName = "_CodeSignature"
    static let path = "_CodeSignature/CodeResources"

    /// `items` are all files in the bundle, relative to it. `hashes` has one for each of them that is not a link.
    static func make(
        items: [FileTree.Item], executable: String, hashes: (String) -> Hashes?, target: (String) throws -> String
    ) throws -> Data {
        var old: [String: Any] = [:]
        var new: [String: Any] = [:]
        for item in items where !isLeftOut(item.path, executable: executable) {
            let optional: [String: Any] = isOptional(item.path) ? ["optional": true] : [:]
            switch item.kind {
            case .link:
                guard isListed(item.path) else { continue }
                new[item.path] = try ["symlink": target(item.path)].merging(optional) { first, _ in first }
            case .file:
                guard let hash = hashes(item.path) else {
                    throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: item.path])
                }
                if !isPerLanguageVersion(item.path) {
                    old[item.path] = optional.isEmpty ? hash.sha1
                        : optional.merging(["hash": hash.sha1]) { first, _ in first }
                }
                if isListed(item.path) {
                    new[item.path] = optional.merging(["hash2": hash.sha256]) { first, _ in first }
                }
            }
        }
        return try PropertyListSerialization.data(
            fromPropertyList: [
                "files": old, "files2": new, "rules": PropertyList.dictionary(oldRules).foundationValue,
                "rules2": PropertyList.dictionary(newRules).foundationValue,
            ] as [String: Any],
            format: .xml, options: 0
        )
    }

    // MARK: - Rules

    // The system goes by the rules in the list itself when it checks a bundle. These are the ones Apple's tools write
    // for bundles without a folder for resources, which is what they all are on iOS. The functions below say the same.

    private static let oldRules: [String: PropertyList] = [
        "^version.plist$": .boolean(true),
        "^.*": .boolean(true),
        "^.*\\.lproj/": .dictionary(["optional": .boolean(true), "weight": .real(1000)]),
        "^Base\\.lproj/": .dictionary(["weight": .real(1010)]),
        "^.*\\.lproj/locversion.plist$": .dictionary(["omit": .boolean(true), "weight": .real(1100)]),
    ]

    private static let newRules: [String: PropertyList] = [
        "^.*": .boolean(true),
        ".*\\.dSYM($|/)": .dictionary(["weight": .real(11)]),
        "^(.*/)?\\.DS_Store$": .dictionary(["omit": .boolean(true), "weight": .real(2000)]),
        "^Info\\.plist$": .dictionary(["omit": .boolean(true), "weight": .real(20)]),
        "^version\\.plist$": .dictionary(["weight": .real(20)]),
        "^embedded\\.provisionprofile$": .dictionary(["weight": .real(20)]),
        "^PkgInfo$": .dictionary(["omit": .boolean(true), "weight": .real(20)]),
        "^.*\\.lproj/": .dictionary(["optional": .boolean(true), "weight": .real(1000)]),
        "^Base\\.lproj/": .dictionary(["weight": .real(1010)]),
        "^.*\\.lproj/locversion.plist$": .dictionary(["omit": .boolean(true), "weight": .real(1100)]),
    ]

    /// The program is covered by the signature directly, and the list cannot contain itself.
    private static func isLeftOut(_ path: String, executable: String) -> Bool {
        path == executable || path == "CodeResources"
            || [folderName, "_MASReceipt"].contains { path.path(in: $0) != nil }
    }

    /// Languages may be removed from an app later, except for the one everything else falls back to.
    private static func isOptional(_ path: String) -> Bool {
        path.utf8.contains(".lproj/".utf8) && path.path(in: "Base.lproj") == nil
    }

    private static func isPerLanguageVersion(_ path: String) -> Bool {
        path.hasSuffix(".lproj/locversion.plist")
    }

    private static func isListed(_ path: String) -> Bool {
        !(path == "Info.plist" || path == "PkgInfo" || path == ".DS_Store" || path.hasSuffix("/.DS_Store")
            || isPerLanguageVersion(path))
    }
}

/// Hashes files several at a time, which is what takes the longest with a large app.
enum FileHasher {
    /// `finished` gets the size of each file when it is done.
    static func hashes(
        of files: [(path: String, url: URL, size: Int)], finished: @escaping @Sendable (Int) -> Void
    ) async throws -> [String: ResourceSeal.Hashes] {
        try await withThrowingTaskGroup(of: (String, ResourceSeal.Hashes).self) { group in
            var waiting = files.sorted { $0.size > $1.size }[...]
            func start() {
                guard let file = waiting.popFirst() else { return }
                group.addTask {
                    let hashes = try hash(file.url)
                    finished(file.size)
                    return (file.path, hashes)
                }
            }
            for _ in 0 ..< min(6, ProcessInfo.processInfo.activeProcessorCount) { start() }

            var results: [String: ResourceSeal.Hashes] = [:]
            while let (path, hashes) = try await group.next() {
                results[path] = hashes
                start()
            }
            return results
        }
    }

    static func hash(_ file: URL) throws -> ResourceSeal.Hashes {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var sha1 = Insecure.SHA1(), sha256 = SHA256()
        while let piece = try autoreleasepool(invoking: { try handle.read(upToCount: 1 << 20) }), !piece.isEmpty {
            try Task.checkCancellation()
            sha1.update(data: piece)
            sha256.update(data: piece)
        }
        return ResourceSeal.Hashes(sha1: Data(sha1.finalize()), sha256: Data(sha256.finalize()))
    }
}
