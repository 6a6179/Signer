import Foundation
import SignerTweaks

public extension LibraryApp {
    /// What gets put into an app when it is signed.
    struct Additions: Sendable, Codable, Equatable {
        /// In the order they get loaded in. Their files are in the folder of the app.
        public var tweaks: [Tweak] = []
        /// Those that stay out for now.
        public var paused: Set<UUID> = []
        /// Whether to help the app over what its new signature does not allow.
        public var hasFixes = true

        public init() {}

        public var active: [Tweak] { tweaks.filter { !paused.contains($0.id) } }
    }
}

public extension RecordFolder<LibraryApp> {
    func folder(of tweak: UUID, in app: UUID) -> URL { file("\(LibraryApp.tweaksName)/\(tweak.uuidString)", of: app) }

    /// Moves a tweak that was taken apart in `folder` to an app. When the app has it already, this is a newer version and
    /// takes its place.
    func add(_ tweak: Tweak, from folder: URL, to app: inout LibraryApp) throws {
        let target = self.folder(of: tweak.id, in: app.id)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder, to: target)

        var changed = app, old: UUID?
        if let index = app.additions.tweaks.firstIndex(where: {
            $0.name == tweak.name || !tweak.libraries.isEmpty && $0.libraries == tweak.libraries
        }) {
            old = app.additions.tweaks[index].id
            changed.additions.tweaks[index] = tweak
        } else {
            changed.additions.tweaks.append(tweak)
        }
        if let old { changed.additions.paused.remove(old) }
        do {
            try save(changed)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        app = changed
        if let old { try? FileManager.default.removeItem(at: self.folder(of: old, in: app.id)) }
    }

    func remove(_ tweak: UUID, from app: inout LibraryApp) throws {
        var changed = app
        changed.additions.tweaks.removeAll { $0.id == tweak }
        changed.additions.paused.remove(tweak)
        try save(changed)
        app = changed
        try? FileManager.default.removeItem(at: folder(of: tweak, in: app.id))
    }
}
