import Foundation
import SignerCore
import SignerPipeline
import SignerRepos

/// An app in the library: the IPA as it came, and what became of it.
public struct LibraryApp: Sendable, Codable, Equatable, Identifiable {
    /// What came out of signing it last.
    public struct Signed: Sendable, Codable, Equatable {
        public var date: Date
        public var bundleID: String
        public var name: String
        public var version: String
        public var certificate: UUID
        /// When iOS stops opening it, because the profile in it ends or the certificate does.
        public var expires: Date
        public var size: Int64
        /// The names of the tweaks in it.
        public var tweaks: [String]?
        /// What iOS knows this copy by. Nil for those from before there was such a thing.
        public var tag: String?
        /// Nil until iOS confirmed that it is on the device.
        public var installed: Date?
        /// Set when its certificate was revoked and is not here any more to say so itself.
        public var isRevoked: Bool?

        public init(
            date: Date, bundleID: String, name: String, version: String, certificate: UUID, expires: Date, size: Int64,
            tweaks: [String] = [], tag: String? = nil
        ) {
            self.date = date
            self.bundleID = bundleID
            self.name = name
            self.version = version
            self.certificate = certificate
            self.expires = expires
            self.size = size
            self.tweaks = tweaks
            self.tag = tag
        }
    }

    public let id: UUID
    public var added: Date
    public var summary: AppSummary
    /// Of the IPA it came in.
    public var size: Int64
    /// Nil when it is not from a repo.
    public var origin: Repo.Origin?
    /// What to do differently when signing it, kept for the next time.
    public var changes = AppChanges()
    public var certificate: UUID?
    public var signed: Signed?
    /// Nil in records from before there were any.
    private var savedAdditions: Additions?

    public var additions: Additions {
        get { savedAdditions ?? Additions() }
        set { savedAdditions = newValue }
    }

    public var name: String { changes.name ?? summary.name }
    public var bundleID: String { changes.bundleID ?? summary.bundleID }
    public var version: String { changes.version ?? summary.version }

    init(summary: AppSummary, size: Int64, origin: Repo.Origin?) {
        id = UUID()
        added = .now
        self.summary = summary
        self.size = size
        self.origin = origin
    }

    public static let originalName = "original.ipa"
    public static let signedName = "signed.ipa"
    public static let iconName = "icon.png"
    static let tweaksName = "Tweaks"
}

public extension LibraryApp {
    /// An IPA that has been looked into, and has no place in the library yet.
    struct Arrival: Sendable {
        let app: LibraryApp
        let icon: Data?
        let file: URL

        public var bundleID: String { app.summary.bundleID }

        func move(into folder: URL) throws {
            try icon?.write(to: folder.appending(path: LibraryApp.iconName))
            try FileManager.default.moveItem(at: file, to: folder.appending(path: LibraryApp.originalName))
        }
    }

    /// Looks into an IPA, which takes a while with a large one. `file` is ours, and moves into the library later.
    @concurrent
    static func arrival(_ file: URL, from origin: Repo.Origin? = nil, workspace: URL) async throws -> Arrival {
        var summary = try await AppSummary(ipa: file, workspace: workspace)
        let icon = summary.icon
        summary.icon = nil
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        var app = LibraryApp(summary: summary, size: Int64(size), origin: origin)
        // An app for the watch only gets installed when the profile lists the watch. Those that were bought never do.
        app.changes.removesWatchApp = summary.hasWatchApp
        try Task.checkCancellation()
        return Arrival(app: app, icon: icon, file: file)
    }
}

public extension RecordFolder<LibraryApp> {
    func add(_ arrival: LibraryApp.Arrival) throws -> LibraryApp {
        try add(arrival.app) { try arrival.move(into: $0) }
        return arrival.app
    }

    /// Puts another version of an app in the place of the one there is. Its tweaks and settings stay. The signed copy
    /// goes, because it is of the old version.
    func replace(_ old: LibraryApp, with arrival: LibraryApp.Arrival) throws -> LibraryApp {
        let new = arrival.app
        var app = old
        app.added = new.added
        app.summary = new.summary
        app.size = new.size
        app.origin = new.origin
        app.signed = nil
        // What was typed in for the version was for the old one. And if there was no app for the watch before, nobody has
        // decided to keep it.
        app.changes.version = nil
        if new.changes.removesWatchApp, !old.summary.hasWatchApp { app.changes.removesWatchApp = true }
        try replace(app) { folder, oldFolder in
            try arrival.move(into: folder)
            let tweaks = oldFolder.appending(path: LibraryApp.tweaksName)
            guard FileManager.default.fileExists(atPath: tweaks.path) else { return }
            // These share their contents with the ones they were copied from, and take no space.
            try FileManager.default.copyItem(at: tweaks, to: folder.appending(path: LibraryApp.tweaksName))
        }
        return app
    }
}
