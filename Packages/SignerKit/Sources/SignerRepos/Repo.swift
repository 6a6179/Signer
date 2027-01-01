import Foundation
import SignerStrings

/// A list of apps that somebody offers for download, in the format that AltStore introduced.
public struct Repo: Sendable, Equatable {
    public struct Screenshot: Sendable, Equatable {
        public var url: URL
        /// In pixels. Nil means the shape of an iPhone held upright.
        public var width: Double?
        public var height: Double?
    }

    public struct Version: Sendable, Equatable, Identifiable {
        /// Its place in the list, which starts with the newest.
        public var id: Int
        public var version: String
        public var build: String?
        /// What the repo wants people to see instead of the two numbers.
        public var title: String
        public var date: Date?
        public var notes: String?
        public var url: URL
        public var size: Int64?
        public var minimumOS: String?
        public var maximumOS: String?
        public var isBeta: Bool
        /// Of the file, as 64 lowercase digits.
        public var sha256: String?

        /// Why a system does not run it, with the version that would.
        public enum Obstacle: Sendable, Equatable {
            case needs(String)
            case lastSupported(String)
        }

        public func obstacle(on system: OperatingSystemVersion) -> Obstacle? {
            let system = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
            if let minimumOS, Self.isNewer(minimumOS, than: system) { return .needs(minimumOS) }
            // `18.3` as the last version includes 18.3.1.
            if let maximumOS, Self.isNewer(system, than: maximumOS), !system.hasPrefix(maximumOS + ".") {
                return .lastSupported(maximumOS)
            }
            return nil
        }

        public func runs(on system: OperatingSystemVersion) -> Bool { obstacle(on: system) == nil }

        public typealias Numbers = (version: String, build: String?)

        /// Goes by nothing but the numbers. The same version can come out again as a later build, for instance after one
        /// that was only for testing.
        public static func isLater(_ new: Numbers, than old: Numbers) -> Bool {
            if isNewer(new.version, than: old.version) { return true }
            guard let build = new.build, let oldBuild = old.build,
                  !isNewer(old.version, than: new.version) else { return false }
            return isNewer(build, than: oldBuild)
        }

        /// Compares numbers with numbers, so that 1.10 comes after 1.9 and 1.0 is the same as 1.
        static func isNewer(_ first: String, than second: String) -> Bool {
            func trimmed(_ text: String) -> String {
                var parts = text.split(separator: ".")
                while parts.last == "0" { parts.removeLast() }
                return parts.joined(separator: ".")
            }
            return trimmed(first).compare(trimmed(second), options: .numeric) == .orderedDescending
        }
    }

    public struct App: Sendable, Equatable, Identifiable {
        /// Not only the bundle ID, since some repos offer several versions of an app by different people.
        public var id: String { "\(bundleID)/\(name)" }
        public var bundleID: String
        public var name: String
        public var developer: String?
        public var subtitle: String?
        public var about: String?
        public var iconURL: URL?
        public var category: String?
        public var isBeta: Bool
        /// Only for those who pay on Patreon, which takes an account there.
        public var needsPatreon: Bool
        public var screenshots: [Screenshot]
        public var iPadScreenshots: [Screenshot]
        /// The newest first.
        public var versions: [Version]
        /// What the app is allowed to do, by the names iOS has for it.
        public var entitlements: [String]
        /// What it says when it asks for access to something, by the key in its Info.plist.
        public var privacy: [String: String]

        /// What the app is, for a list: a few words if the repo has them, or else how the description begins.
        public var line: String? {
            guard subtitle == nil, let about else { return subtitle }
            // Enough for the two lines it gets on a phone, and still short enough to have it read out.
            let start = about.cut(to: 150)
            return start.split(whereSeparator: \.isWhitespace).joined(separator: " ") + (start == about ? "" : "…")
        }

        public func latest(for system: OperatingSystemVersion) -> Version? {
            versions.first { $0.runs(on: system) }
        }

        /// Why there is no version for a system: the first one that it would have to be, or else the last.
        public func obstacle(on system: OperatingSystemVersion) -> Version.Obstacle? {
            guard latest(for: system) == nil else { return nil }
            var first: String?, last: String?
            for version in versions {
                switch version.obstacle(on: system) {
                case let .needs(minimum): if first.map({ Version.isNewer($0, than: minimum) }) ?? true { first = minimum }
                case let .lastSupported(maximum): if last
                    .map({ Version.isNewer(maximum, than: $0) }) ?? true { last = maximum }
                case nil: break
                }
            }
            return first.map(Version.Obstacle.needs) ?? last.map(Version.Obstacle.lastSupported)
        }

        /// What to offer to someone who got `version` from here before. Nil when there is nothing newer.
        public func update(over version: String, build: String?, for system: OperatingSystemVersion) -> Version? {
            guard let latest = latest(for: system) else { return nil }
            if let current = versions.first(where: { $0.version == version && $0.build == build }) {
                return latest.id < current.id ? latest : nil
            }
            return Version.isLater((latest.version, latest.build), than: (version, build)) ? latest : nil
        }
    }

    /// Where an app was downloaded from, which is also where newer versions of it come from.
    public struct Origin: Sendable, Codable, Equatable {
        public var repo: URL
        public var bundleID: String
        public var name: String
        public var version: String
        public var build: String?

        public init(repo: URL, bundleID: String, name: String, version: String, build: String?) {
            self.repo = repo
            self.bundleID = bundleID
            self.name = name
            self.version = version
            self.build = build
        }
    }

    public var name: String
    public var subtitle: String?
    public var about: String?
    public var iconURL: URL?
    public var website: URL?
    /// Bundle IDs.
    public var featured: [String]
    public var apps: [App]
    /// How many entries were too broken to show.
    public var skipped: Int

    public var featuredApps: [App] {
        featured.compactMap { bundleID in apps.first { $0.bundleID == bundleID } }
    }
}

public enum RepoProblem: Error, Equatable {
    case unreachable(URLError.Code)
    case refused(status: Int)
    case tooLarge
    /// The address of a site for people, not of the file for apps.
    case webPage
    case notARepo
}
