import CSystemApps
import Foundation

/// What iOS will say about other apps on this device. All of it comes from private calls, so every answer is optional
/// and "nothing" never means that something went wrong.
public enum InstalledApps {
    public struct Record: Sendable, Equatable {
        public var isInstalled: Bool?
        public var version: String?
        public var build: String?
        public var teamID: String?
        /// Changes with every install, because iOS puts each copy of an app in a new folder.
        public var path: String?
        public var registered: Date?
    }

    /// How far iOS is with installing an app, from 0 to 1, or nil when it is not installing it or will not say.
    public static func installProgress(of bundleID: String) -> Double? {
        SystemAppsInstallProgress(bundleID)?.fractionCompleted
    }

    public static func record(of bundleID: String) -> Record? {
        guard let record = SystemAppsRecord(bundleID) else { return nil }
        return Record(
            isInstalled: record["installed"] as? Bool,
            version: record["version"] as? String,
            build: record["build"] as? String,
            teamID: record["team"] as? String,
            path: record["path"] as? String,
            registered: record["registered"] as? Date,
        )
    }

    @discardableResult
    public static func open(_ bundleID: String) -> Bool {
        SystemAppsOpen(bundleID)
    }

    /// Leaves this app for the Home Screen.
    @MainActor @discardableResult
    public static func goHome() -> Bool {
        SystemAppsGoHome()
    }
}
