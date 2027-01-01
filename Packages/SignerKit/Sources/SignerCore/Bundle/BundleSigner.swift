import Foundation
import SignerMachO
import Synchronization

/// Signs an unpacked app: everything that is code in it, from the inside out, and the lists of files that go with it.
public struct BundleSigner: Sendable {
    public typealias Edit = @Sendable (inout MachOEditor) throws -> Void

    let signer: CodeSigner
    let profile: ProvisioningProfile

    public init(signer: CodeSigner, profile: ProvisioningProfile) {
        self.signer = signer
        self.profile = profile
    }

    /// `entitlements` are by the path of the part they are for. `edits` change the load commands of single files, by
    /// their path in the app. `progress` goes from 0 to 1 and is called from any thread.
    ///
    /// When this throws, the app is half signed and good for nothing.
    public func sign(
        _ app: AppBundle, entitlements: [String: [String: PropertyList]], edits: [String: Edit] = [:],
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        for part in app.parts {
            // Nothing of an old signature may stay. The lists of files in there would end up in the new lists around
            // them before they are replaced, and the system objects to anything else it finds in that folder.
            let old = part.folder.appending(path: ResourceSeal.folderName)
            if (try? FileManager.default.attributesOfItem(atPath: old.path)) != nil {
                try FileManager.default.removeItem(at: old)
            }
            guard part.isProgram else { continue }
            try profile.file.write(to: part.folder.appending(path: "embedded.mobileprovision"), options: .atomic)
        }

        let items = try FileTree.items(in: app.folder)
        let sizes = Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0.size) })
        let code = app.parts.flatMap { part in ([part.executable] + part.looseCode).map(part.inApp) }
        // Every file gets hashed once, and code has to be read and written on top of that.
        let total = items.reduce(0) { $0 + $1.size } + code.reduce(0) { $0 + (sizes[$1] ?? 0) }
        let done = Mutex(0)
        let advance: @Sendable (Int) -> Void = { size in
            let now = done.withLock { done in
                done += size
                return done
            }
            progress(min(1, Double(now) / Double(max(1, total))))
        }

        var known: [String: ResourceSeal.Hashes] = [:]
        for part in app.parts {
            for name in part.looseCode {
                let path = part.inApp(name)
                let label = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
                try sign(part.folder.appending(path: name), as: SignatureContents(identifier: label), edits[path])
                advance(sizes[path] ?? 0)
            }

            let prefix = part.path.isEmpty ? "" : part.path + "/"
            let own = try FileTree.items(in: part.folder)
            // The program is about to change. The bundle around this one hashes it when it is its turn.
            let missing = own.filter { $0.kind == .file && known[prefix + $0.path] == nil && $0.path != part.executable }
            let hashes = try await FileHasher.hashes(
                of: missing.map { ($0.path, part.folder.appending(path: $0.path), $0.size) }, finished: advance
            )
            for (path, hash) in hashes { known[prefix + path] = hash }

            let seal = try ResourceSeal.make(
                items: own, executable: part.executable, hashes: { known[prefix + $0] },
                target: { try FileManager.default.destinationOfSymbolicLink(atPath: part.folder.appending(path: $0).path) }
            )
            let sealFile = part.folder.appending(path: ResourceSeal.path)
            try FileManager.default.createDirectory(
                at: sealFile.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try seal.write(to: sealFile, options: .atomic)

            let contents = try SignatureContents(
                identifier: part.bundleID.isEmpty ? part.executable : part.bundleID,
                infoPlist: Data(contentsOf: part.infoFile), resources: seal,
                entitlements: part.isProgram ? entitlements[part.path] : nil
            )
            try sign(part.executableFile, as: contents, edits[part.inApp(part.executable)])
            advance(sizes[part.inApp(part.executable)] ?? 0)
        }
        progress(1)
    }

    private func sign(_ file: URL, as contents: SignatureContents, _ edit: Edit?) throws {
        try Task.checkCancellation()
        // Files in an IPA can have any permissions, and this one gets replaced.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        try signer.sign(file, as: contents) { editor in try edit?(&editor) }
    }
}
