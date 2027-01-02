import SignerCore
import SignerInstall
import SignerLibrary
import SignerPipeline
import SignerRepos

extension AppModel {
    /// What somebody most likely wants to do with an app next.
    enum NextStep {
        case update(RepoEntry, Repo.App, Repo.Version)
        case sign, install, open

        enum Kind { case update, sign, install, open }

        var kind: Kind {
            switch self {
            case .update: .update
            case .sign: .sign
            case .install: .install
            case .open: .open
            }
        }
    }

    /// Nil when nobody can do anything with it.
    func nextStep(for app: LibraryApp) -> NextStep? {
        if let update = update(for: app) { return .update(update.entry, update.app, update.version) }
        guard app.obstacle == nil else { return nil }
        guard let signed = app.signed, canInstall(signed) else { return .sign }
        return signed.installed == nil ? .install : .open
    }

    /// Whether iOS still opens what was signed.
    func isUsable(_ signed: LibraryApp.Signed) -> Bool { signed.expires > WallClock.now && !isRevoked(signed) }

    /// What was signed for the App Store is fine, and still only gets onto a device from there.
    func canInstall(_ signed: LibraryApp.Signed) -> Bool {
        isUsable(signed) && certificate(signed.certificate)?.profile.kind != .appStore
    }

    func isRevoked(_ signed: LibraryApp.Signed) -> Bool {
        signed.isRevoked == true || certificate(signed.certificate)?.stored.standing == .revoked
    }

    /// Nil for what was signed for the App Store, because no number of days makes iOS open that.
    func validity(of signed: LibraryApp.Signed) -> Validity? {
        if isRevoked(signed) { return .revoked }
        guard isUsable(signed) else { return .expired }
        return canInstall(signed) ? .days(signed.expires.days(after: WallClock.now)) : nil
    }

    /// What is going on with an app at the moment, which takes the place of its bundle ID for that long.
    func activity(of app: LibraryApp) -> String? {
        if let job = job(for: app) { return job.text }
        return download(for: app).map { ($0.hasFailed ? "Couldn't update. " : "") + $0.text }
    }

    /// Opens the app, as far as iOS lets others do that.
    func launch(_ app: LibraryApp) {
        guard let bundleID = app.signed?.bundleID, !InstalledApps.open(bundleID) else { return }
        failure = Failure(
            "iOS didn't open it",
            "Open \(app.name) from the Home Screen. If it isn't there, install it again."
        )
    }
}

extension LibraryApp {
    /// What every app is shown with next to its name. An IPA has nothing in it that would describe the app any better.
    /// Repos do, but not every app comes from one.
    var current: (version: String, bundleID: String) {
        signed.map { ($0.version, $0.bundleID) } ?? (version, bundleID)
    }

    /// Why nobody can sign it, whatever the certificate.
    var obstacle: Failure? {
        if summary.isEncrypted { return Failure(AppBundle.Problem.encrypted(path: "")) }
        return summary.obstacle.map { Failure(SigningJob.Problem.cannotRun($0)) }
    }
}
