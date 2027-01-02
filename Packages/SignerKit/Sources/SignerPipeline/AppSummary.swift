import Foundation
import SignerArchive
import SignerCore
import SignerStrings

/// What there is to know about an app before it gets signed.
public struct AppSummary: Sendable, Codable, Equatable {
    public struct Part: Sendable, Codable, Equatable, Identifiable {
        public enum Kind: String, Sendable, Codable {
            case app
            case appExtension
            case watchApp
        }

        public var id: String { path }
        /// Empty for the app itself.
        public var path: String
        public var kind: Kind
        public var bundleID: String
        public var name: String
        /// Nil when it came without a signature.
        public var entitlements: [String: PropertyList]?

        /// A small app for the App Store to show before somebody gets the real one.
        var isClip: Bool { path.path(in: "AppClips") != nil }
    }

    public var bundleID: String
    public var name: String
    public var version: String
    public var build: String
    /// The oldest iOS it runs on, as it is written in the app.
    public var minimumOS: String?
    /// The app and everything in it that iOS starts by itself, with the app first.
    public var parts: [Part]
    /// Still locked to the App Store account that bought it.
    public var isEncrypted: Bool
    /// Why it cannot run on any iPhone or iPad.
    public var obstacle: AppBundle.Obstacle?
    /// A picture in PNG format.
    public var icon: Data?

    public var extensions: [Part] { parts.filter { $0.kind == .appExtension } }
    public var hasWatchApp: Bool { parts.contains { $0.kind == .watchApp } }

    /// Looks into an IPA. Only the few files this needs get unpacked, into `workspace`, and are gone again afterwards.
    public init(ipa: URL, workspace: URL) async throws {
        // Which files those are is written in the Info.plist of every bundle.
        let infos = try IPAArchive.read(ipa, where: { $0 == "Info.plist" || $0.hasSuffix(".appex/Info.plist")
                || $0.hasSuffix(".app/Info.plist")
        })
        guard infos.count <= 500 else { throw AppBundle.Problem.tooMuch }
        var wanted = Set(infos.keys)
        for (path, data) in infos {
            guard let executable = PropertyList(contents: data)?.dictionaryValue?["CFBundleExecutable"]?.stringValue else {
                continue
            }
            wanted.insert((path as NSString).deletingLastPathComponent.isEmpty ? executable
                : (path as NSString).deletingLastPathComponent + "/" + executable)
        }

        let folder = workspace.appending(path: "look-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = wanted
        let unpacked = try await IPAArchive.unpack(ipa, into: folder, only: { files.contains($0) })

        var app: AppBundle?
        do {
            // The library reads all of this again on every start, so there has to be an end to it.
            app = try AppBundle(folder: unpacked, room: 1 << 20)
        } catch AppBundle.Problem.encrypted {
            app = nil
        }
        isEncrypted = app == nil
        obstacle = app?.main.obstacle

        let main = infos["Info.plist"].flatMap { PropertyList(contents: $0)?.dictionaryValue } ?? [:]
        // All of these end up on the screen, and somebody else decides how long they are.
        func text(_ key: String) -> String? {
            main[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0.cut(to: 300) }
        }
        guard let bundleID = text("CFBundleIdentifier") else { throw AppBundle.Problem.noInfo(path: "") }
        self.bundleID = bundleID
        name = text("CFBundleDisplayName") ?? text("CFBundleName") ?? text("CFBundleExecutable") ?? bundleID
        build = text("CFBundleVersion") ?? "1"
        version = text("CFBundleShortVersionString") ?? build
        minimumOS = text("MinimumOSVersion")
        parts = (app?.parts ?? []).filter(\.isProgram).reversed().map { part in
            let kind: Part.Kind = part.path.isEmpty ? .app : part.path.path(in: "Watch") != nil ? .watchApp : .appExtension
            return Part(
                path: part.path, kind: kind, bundleID: part.bundleID.cut(to: 300), name: part.name,
                entitlements: part.entitlements
            )
        }
        icon = Self.icon(named: main, in: ipa)
    }

    /// The largest of the pictures that the app names as its icon.
    private static func icon(named info: [String: PropertyList], in ipa: URL) -> Data? {
        var names: [String] = info["CFBundleIconFiles"]?.stringsValue ?? []
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            let icon = info[key]?.dictionaryValue?["CFBundlePrimaryIcon"]?.dictionaryValue
            names += icon?["CFBundleIconFiles"]?.stringsValue ?? []
        }
        // They are named without the size of their pixels, and sometimes without the ending. No app has more than a few.
        let stems = names.map { ($0 as NSString).deletingPathExtension }.filter { !$0.isEmpty }.prefix(50)
        guard !stems.isEmpty else { return nil }
        return try? IPAArchive.readLargest(in: ipa, where: { path in
            path.isFileName && path.lowercased().hasSuffix(".png") && stems.contains { path.hasPrefix($0) }
        }, limit: 2 << 20)
    }
}
