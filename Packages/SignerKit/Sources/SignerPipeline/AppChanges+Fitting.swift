import SignerCore

public extension AppChanges {
    /// These changes, and on top of them what it takes to sign the app and everything in it with a profile.
    ///
    /// With a profile for one app, everything keeps its bundle ID and gets the same identifier. Two things do not put up
    /// with that: app clips, whose identifier has to start with the one of the app, and watch apps, which are for another
    /// device and need a profile of their own.
    func fitting(_ profile: ProvisioningProfile, _ app: AppSummary) -> AppChanges {
        var changes = self
        let wanted = bundleID ?? app.bundleID
        if !profile.signs(wanted) {
            // `com.company.*` leaves room for the last part of the old name.
            let pattern = profile.bundleIDPattern, last = wanted.split(separator: ".").last ?? "app"
            let name = last.unicodeScalars.map { AppChanges.isAllowed($0) ? String($0) : "-" }.joined()
            changes.bundleID = String((pattern.dropLast() + name).prefix(AppChanges.longestBundleID))
        }
        let names = changes.bundleIDs(of: app.parts.map { ($0.path, $0.bundleID) })
        func isCovered(_ kind: AppSummary.Part.Kind) -> Bool {
            app.parts.allSatisfy { $0.kind != kind || profile.signs(names[$0.path] ?? "") }
        }
        if profile.isForOneApp {
            if app.hasWatchApp { changes.removesWatchApp = true }
            if app.parts.contains(where: \.isClip) { changes.removesClips = true }
        }
        if !isCovered(.appExtension) { changes.removesExtensions = true }
        if !isCovered(.watchApp) { changes.removesWatchApp = true }
        return changes
    }
}

/// What signing an app with a certain profile is going to do to it.
public struct SigningPreview: Sendable, Equatable {
    /// What the app or one of its extensions could do and will not be able to do any more, by technical name.
    public var lost: [String]
    /// False when the app came without a signature, so that nobody can say what it needs.
    public var isKnown: Bool
    /// Bundle IDs that the profile is not for. iOS does not install the app as long as there are any.
    public var uncovered: [String]

    public init(_ app: AppSummary, _ changes: AppChanges, _ profile: ProvisioningProfile) {
        let main = changes.bundleID ?? app.bundleID
        let parts = app.parts.filter { part in
            switch part.kind {
            case .app: true
            case .appExtension: !changes.removesExtensions && !(part.isClip && changes.removesClips == true)
            case .watchApp: !changes.removesWatchApp
            }
        }
        let names = changes.bundleIDs(of: parts.map { ($0.path, $0.bundleID) })
        var lost: Set<String> = []
        uncovered = []
        for part in parts {
            let bundleID = names[part.path] ?? ""
            if !profile.signs(bundleID) { uncovered.append(bundleID) }
            lost.formUnion(EntitlementPlan(
                requested: part.entitlements, profile: profile, bundleID: bundleID, mainBundleID: main
            ).lost)
        }
        self.lost = lost.sorted()
        isKnown = app.parts.first?.entitlements != nil
    }
}
