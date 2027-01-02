import CSystemApps
import Foundation
import Synchronization

/// What iOS says about an app that it is installing.
public enum InstallProgress: Sendable, Equatable {
    /// From 0 to 1.
    case running(Double)
    /// It is done with it, whatever became of it. This is the last it said: all of it when that went well.
    case over(Double)

    /// Whether iOS got to the end, and did not only stop somewhere.
    public var isComplete: Bool { if case let .over(fraction) = self { fraction > 0.999 } else { false } }
}

/// Follows one install.
///
/// iOS only gives its progress to others while it is at work, and takes it away at the end. Asking anew then gives the
/// same as if there had never been an install. But whoever still holds the old one can see how it ended.
public final class InstallWatch: Sendable {
    private let last = Mutex<UncheckedProgress?>(nil)

    /// Safe to read from any thread, which the SDK does not say in Swift's terms.
    private struct UncheckedProgress: @unchecked Sendable {
        let progress: Progress
    }

    public init() {}

    public func look(at bundleID: String) -> InstallProgress? { look(SystemAppsInstallProgress(bundleID)) }

    func look(_ current: Progress?) -> InstallProgress? {
        let new = current.map(UncheckedProgress.init)
        return last.withLock { last in
            if let new {
                last = new
                return .running(new.progress.fractionCompleted)
            }
            return last.map { .over($0.progress.fractionCompleted) }
        }
    }
}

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

    /// Whether an app with this tag is on the device. See `AppChanges.tag`.
    public static func contains(tag: String) -> Bool { SystemAppsDeclareType(tag) }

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
