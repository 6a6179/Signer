import Foundation
import Observation
import SignerCore
import SignerLibrary
import SignerRepos

/// Everything the screens show, and everything that can be done with it.
@Observable
final class AppModel {
    enum Place: Hashable {
        case apps, repos, certificates, settings
    }

    /// What lies over the tabs. There is only ever one, so that nothing gets stuck behind something else.
    enum Sheet: Identifiable, Hashable {
        case sign(UUID)
        case job(Job.ID)
        case addCertificate
        /// Each of these with what is in the field for the address already.
        case addApp(String)
        case addRepo(String)
        case addTweak
        case deleteApp(UUID)
        case deleteCertificate(UUID)
        case removeRepo(UUID)

        var id: Self { self }
    }

    var place = Place.apps
    var sheet: Sheet? {
        didSet {
            // Whoever closes the sheet of a job that has ended has seen how it ended.
            guard sheet != oldValue, case let .job(id) = oldValue else { return }
            jobs.removeAll { $0.id == id && !$0.isRunning }
        }
    }

    /// Shown as an alert.
    var failure: Failure?

    // The newest first.
    var apps: [LibraryApp]
    var certificates: [CertificateEntry]
    /// In the order in which they were added.
    var repos: [RepoEntry]
    var downloads: [Download] = [] { didSet { stayAwakeForDownloads() } }
    /// The one that somebody has just typed in the address of, until the list has moved to it.
    var requested: Download.ID?
    /// Those that were stopped, and may still have something to say.
    @ObservationIgnored var stoppedDownloads: Set<UUID> = []
    var jobs: [Job] = []
    var releases = Releases()
    /// The next version of Signer, from when it has been downloaded until it takes over. It is not among the apps, because
    /// nobody has put it there.
    var successor: LibraryApp?
    /// The download that somebody waits for to go on by itself.
    @ObservationIgnored var wantedUpdate: Download.ID?
    /// Files that were opened and are being copied and looked into.
    var arriving = 0
    /// Parts of a certificate that have been opened so far.
    var draft = CertificateDraft()
    var tweakOffers: [TweakOffer] = []
    /// How many tweaks are still being taken apart, by the app that gets them.
    var arrivingTweaks: [UUID: Int] = [:]
    /// Records on this device that could not be read. They are left alone.
    let unreadable: Int

    let appStore: RecordFolder<LibraryApp>
    let certificateStore: RecordFolder<StoredCertificate>
    let repoStore: RecordFolder<SavedRepo>
    let secrets: any SecretStore
    let downloader: Downloader
    let fetcher = RepoFetcher()
    /// For files that are only needed for a moment.
    let workspace: URL
    /// The job that runs last. The next one waits for it.
    @ObservationIgnored var lastJob: Task<Void, Never>?
    /// The download that is looked into last.
    @ObservationIgnored var lastLook: Task<LibraryApp.Arrival, any Error>?

    init(
        folder: URL = .applicationSupportDirectory, workspace: URL = .temporaryDirectory.appending(path: "work"),
        keys: any KeyStore = KeychainKeys(group: AppModel.itself?.keyGroup)
    ) throws {
        appStore = try RecordFolder(folder.appending(path: "Apps"))
        certificateStore = try RecordFolder(folder.appending(path: "Certificates"))
        repoStore = try RecordFolder(folder.appending(path: "Repos"), isBackedUp: true)
        // Whatever is still in there belongs to an earlier run that did not get to clean up.
        try? FileManager.default.removeItem(at: workspace)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        self.workspace = workspace
        Self.clearInboxes()
        let secrets = try SealedStore(folder: folder.appending(path: "Keys"), keys: keys)
        self.secrets = secrets

        let configuration: URLSessionConfiguration = Self.downloadsByItself
            ? .default : .background(withIdentifier: Self.downloadSession)
        configuration.sessionSendsLaunchEvents = true
        downloader = try Downloader(
            folder: .cachesDirectory.appending(path: "Downloads"), configuration: configuration
        )

        let loaded = (appStore.load(), certificateStore.load(), repoStore.load())
        apps = loaded.0.records.filter { !Self.isUpdate($0.origin) }.sorted { $0.added > $1.added }
        certificates = loaded.1.records.compactMap(CertificateEntry.init).sorted { $0.stored.added > $1.stored.added }
        repos = loaded.2.records.sorted { $0.added < $1.added }.map { RepoEntry(saved: $0) }
        unreadable = loaded.0.unreadable + loaded.1.unreadable + loaded.2.unreadable
        // By now an update is this one, or it is still good for the next try.
        let updates = loaded.0.records.filter { Self.isUpdate($0.origin) }
        successor = updates.first { !Self.isOutdated($0.origin) }
        for app in updates where app.id != successor?.id { try? appStore.remove(app.id) }
        let ids = certificates.map(\.id)
        Task.detached { secrets.tidy(ids) }

        Task { await followDownloads() }
        Task { await loadRepos() }
        Task { await checkCertificates() }
    }

    static let downloadSession = "signer.downloads"
    /// Downloads in the background get stored for the app that is called what the signature says. When that is not the
    /// bundle ID of this one, the files never get here.
    private static let downloadsByItself = itself?.hasOwnIdentifier == false
    /// Plays silence while there is something to download, if iOS does not go on without us.
    @ObservationIgnored private var wakefulness: Task<KeepAlive, Never>?

    /// Whether something would be lost if this app ended now.
    private var isDownloadingByItself: Bool {
        Self.downloadsByItself && downloads.contains { if case .loading = $0.state { true } else { false } }
    }

    /// Whether anything but this job still needs Signer.
    func isBusy(besides job: Job) -> Bool {
        isDownloadingByItself || jobs.contains { $0.isRunning && $0.id != job.id }
    }

    private func stayAwakeForDownloads() {
        guard Self.downloadsByItself else { return }
        let isLoading = isDownloadingByItself
        if isLoading, wakefulness == nil {
            wakefulness = Task {
                let keepAlive = KeepAlive()
                await keepAlive.start()
                return keepAlive
            }
        } else if !isLoading, let old = wakefulness {
            wakefulness = nil
            Task { await old.value.stop() }
        }
    }

    func app(_ id: UUID) -> LibraryApp? { successor?.id == id ? successor : apps.first { $0.id == id } }
    func certificate(_ id: UUID?) -> CertificateEntry? { certificates.first { $0.id == id } }

    /// The same certificate is often there with several profiles. Then the first thing that tells them apart follows.
    func name(of entry: CertificateEntry) -> String {
        let others = certificates.filter { $0.id != entry.id && $0.name == entry.name }
        guard !others.isEmpty else { return entry.name }
        func facts(_ entry: CertificateEntry) -> [String] {
            let day = Date.FormatStyle.dateTime.month().day()
            return [
                entry.profile.name, entry.scope, "added \(entry.stored.added.formatted(day))",
                "added \(entry.stored.added.formatted(day.hour().minute()))",
            ]
        }
        let known = Set(others.flatMap(facts)), own = facts(entry)
        return "\(entry.name) (\(own.first { !known.contains($0) } ?? own[own.count - 1]))"
    }

    /// Shows a problem, unless it is only that somebody changed their mind.
    func show(_ error: any Error) {
        guard !(error is CancellationError), (error as? CocoaError)?.code != .userCancelled else { return }
        failure = Failure(error)
    }
}

/// A certificate with its profile, taken apart for the screens.
struct CertificateEntry: Identifiable, Hashable {
    var stored: StoredCertificate
    let certificate: Certificate
    let profile: ProvisioningProfile

    var id: UUID { stored.id }

    init?(_ stored: StoredCertificate) {
        guard let certificate = try? Certificate(stored.certificate),
              let profile = try? ProvisioningProfile(file: stored.profileFile)
        else { return nil }
        self.stored = stored
        self.certificate = certificate
        self.profile = profile
    }

    static func == (first: Self, second: Self) -> Bool { first.stored == second.stored }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Certificates are called "iPhone Distribution: Company (ABCDE12345)", all of which but the company is noise.
    var name: String {
        if let team = profile.teamName, !team.isEmpty { return team }
        let name = certificate.commonName ?? "Certificate"
        let middle = name.split(separator: ": ", maxSplits: 1).last.map(String.init) ?? name
        return middle.replacing(/\s\([A-Z0-9]{10}\)$/, with: "")
    }

    /// The apps it is for.
    var scope: String { profile.bundleIDPattern == "*" ? "any app" : profile.bundleIDPattern }

    var expires: Date { min(profile.expires, certificate.expires) }
    var daysLeft: Int { expires.days(after: WallClock.now) }
    var isExpired: Bool { expires <= WallClock.now }
    var isUsable: Bool { !isExpired && stored.standing != .revoked }
    /// With a profile for the App Store, only Apple can install what comes out.
    var canInstall: Bool { isUsable && profile.kind != .appStore }
}

struct RepoEntry: Identifiable, Equatable {
    var saved: SavedRepo
    /// Nil until its file has been read.
    var repo: Repo?
    var isRefreshing = false
    /// Why the last refresh did not work. What was there before stays.
    var failure: Failure?

    var id: UUID { saved.id }
    var name: String { repo?.name ?? saved.address.host() ?? "Repo" }
    var iconURL: URL? { repo?.iconURL ?? repo?.apps.first?.iconURL }
}

struct Download: Identifiable {
    enum State {
        case loading(Double?)
        case checking
        /// The version that is there is being signed or installed. This one takes its place afterwards.
        case waiting
        case failed(Failure)
    }

    let ticket: Downloader.Ticket
    var state = State.loading(nil)

    var id: UUID { ticket.id }
    /// How much of it is here, or nil when nobody knows.
    var fraction: Double? { if case let .loading(fraction) = state { fraction } else { nil } }
    var hasFailed: Bool { if case .failed = state { true } else { false } }

    var text: String {
        switch state {
        case let .loading(fraction):
            fraction.map { "Downloading · \($0.formatted(.percent.precision(.fractionLength(0))))" } ?? "Downloading"
        case .checking: "Checking the download"
        case .waiting: "Waiting to update"
        case let .failed(failure): [failure.title, failure.details].compactMap(\.self).joined(separator: ". ")
        }
    }
}
