import Foundation
import SignerCore
import SignerInstall
import SignerLibrary
import SignerRepos
import UIKit

/// What is known about the releases of Signer.
struct Releases {
    /// As the newest one describes it. Nil as long as nobody has looked, and when there is none.
    var app: Repo.App?
    /// When that was.
    var checked: Date?
    var isChecking = false
    /// Whether the last look did not work. What was there before stays.
    var hasFailed = false
    /// Whether iOS has one that it can put in place of this one as soon as that is closed.
    var isHandedOver = false
}

/// Signer replaces itself the way it installs any app, with three differences. The new version has to be the same app to
/// iOS, down to the last letter of its identifier. Nobody has to choose anything. And iOS only does it once this one is
/// out of the way.
extension AppModel {
    /// Signer as it was signed for this device. Nil when its signature does not say.
    static let itself = InstalledCopy(.main)
    /// What it was signed with. Nil in the simulator.
    static let ownProfile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { try? ProvisioningProfile(file: $0) }

    /// Stands for a repo in downloads of the next version. Somebody can have added the real one, like any other.
    private static let origin = URL(string: "signer:update")!

    /// Whether something is the next version of Signer, and not an app that somebody wants to have on the list.
    static func isUpdate(_ origin: Repo.Origin?) -> Bool { origin?.repo == Self.origin }

    // MARK: - Is there one?

    /// The newest version, unless this one is as new.
    var newVersion: Repo.Version? {
        releases.app?.update(over: AppVersion.current.number, build: AppVersion.current.build, for: Self.system)
    }

    func lookForNewVersion(olderThan age: TimeInterval = 0) async {
        guard !releases.isChecking, (releases.checked ?? .distantPast) < .now - age else { return }
        releases.isChecking = true
        defer { releases.isChecking = false }
        do {
            let repo = try await fetcher.fetch(Preferences.releases)?.repo
            releases.app = repo?.apps.first { $0.bundleID == AppVersion.bundleID }
        } catch RepoProblem.refused(status: 404) {
            // No release, or none that says anything.
            releases.app = nil
        } catch {
            // Leaving the page in the middle of it says nothing about the releases.
            if !Task.isCancelled { releases.hasFailed = true }
            return
        }
        (releases.checked, releases.hasFailed) = (.now, false)
    }

    // MARK: - Getting it

    var updateDownload: Download? { downloads.first { Self.isUpdate($0.ticket.origin) } }

    /// Whether an app takes the place of Signer when it gets installed. The name alone is not enough for iOS.
    func replacesItself(_ bundleID: String, with profile: ProvisioningProfile?) -> Bool {
        guard bundleID == Bundle.main.bundleIdentifier else { return false }
        guard let itself = Self.itself, let profile else { return true }
        return itself.isReplaced(by: bundleID, with: profile)
    }

    /// Whether nothing but Signer can be signed with a profile. That is so when Signer has the app ID of a profile for one
    /// app all to itself, because every other app would get that as well.
    func isTaken(_ profile: ProvisioningProfile) -> Bool {
        guard let itself = Self.itself, profile.isForOneApp else { return false }
        return itself.ownGroups.contains(profile.identifier(for: ""))
    }

    func replacesItself(_ signed: LibraryApp.Signed) -> Bool {
        replacesItself(signed.bundleID, with: certificate(signed.certificate)?.profile)
    }

    /// Those that the next version could be signed with, as far as they still can sign anything. The best one comes first.
    /// It is good for all devices that this version is for, asks for nothing that this one did not, and lasts longest.
    var ownCertificates: [CertificateEntry] {
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        func flaws(_ profile: ProvisioningProfile) -> Int {
            guard let own = Self.ownProfile else { return 0 }
            return (profile.reaches(devicesOf: own) ? 0 : 2) + (profile.asksForMore(than: own) ? 1 : 0)
        }
        return certificates
            .filter { $0.profile.signs(bundleID) && replacesItself(bundleID, with: $0.profile) }
            .sorted { (flaws($0.profile), $1.expires) < (flaws($1.profile), $0.expires) }
    }

    private var ownCertificate: CertificateEntry? { ownCertificates.first(where: \.canInstall) }

    /// Why Signer cannot get its next version by itself.
    var updateObstacle: String? {
        guard ownCertificate == nil else { return nil }
        guard let old = ownCertificates.first else {
            return "Add the certificate that Signer was signed with, or install the new version by hand."
        }
        return "The certificate that Signer was signed with no longer works (\(old.standingText)). Add a new one, or install the new version by hand."
    }

    /// Gets the newest version, signs it and hands it to iOS, as far as that has not happened yet.
    func replaceItself() {
        guard let app = releases.app, let version = newVersion else { return }
        if let successor, successor.origin?.version == version.version, successor.origin?.build == version.build {
            putInPlace(successor)
        } else {
            let ticket = Downloader.Ticket(app, version, from: Self.origin)
            wantedUpdate = ticket.id
            start(ticket, insteadOf: updateDownload)
        }
    }

    /// Whether an update is this version by now, or an even older one.
    static func isOutdated(_ origin: Repo.Origin?) -> Bool {
        guard let origin else { return true }
        let current = AppVersion.current
        return !Repo.Version.isLater((origin.version, origin.build), than: (current.number, current.build))
    }

    /// Everything in Signer is open to whatever takes its place.
    func check(_ new: LibraryApp.Arrival, for ticket: Downloader.Ticket) throws {
        guard new.bundleID == ticket.origin?.bundleID else {
            throw Failure("This isn't Signer", "There's another app in the release, so Signer deleted it.")
        }
    }

    /// Goes on with an update that has just been downloaded, as soon as somebody is there.
    func goOn(with ticket: Downloader.Ticket) async {
        // One from before the last start can be days old. It is ready then, and nothing happens by itself.
        guard ticket.id == wantedUpdate else { return }
        await Self.waitUntilInFront()
        // Unless they are in the middle of something else by now.
        if sheet == nil, let successor { putInPlace(successor) }
    }

    private func putInPlace(_ successor: LibraryApp) {
        guard let entry = ownCertificate else { return }
        var app = successor
        app.changes.bundleID = Bundle.main.bundleIdentifier
        // Some people give their apps other names.
        app.changes.name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        app.additions.hasFixes = false
        app.certificate = entry.id
        save(app)
        sign(app, installs: true)
    }

    /// Gets this version out of the way. iOS has the next one by now, and waits until nobody looks at this one and it has
    /// nothing left to do.
    func makeWay(for job: Job, _ keepAlive: KeepAlive) async {
        releases.isHandedOver = true
        // Time for the last bytes to arrive, and to read what is going to happen.
        try? await Task.sleep(for: .seconds(2.5))
        keepAlive.stop()
        var hasLeft = false
        while job.step == .installing(.installing) {
            if isBusy(besides: job) {
                // They would never get their turn. And as long as they are at work, there is nothing to wait for here.
                job.step = .postponed
                job.installing?.cancel()
            } else {
                if !hasLeft, UIApplication.shared.applicationState != .background { InstalledApps.goHome() }
                hasLeft = true
                // Whoever comes back too early can start others.
                try? await Task.sleep(for: .seconds(0.5))
            }
        }
        // Otherwise nobody knows by now what iOS has made of it.
        releases.isHandedOver = job.step == .postponed
    }
}
