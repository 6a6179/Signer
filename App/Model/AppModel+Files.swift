import Foundation
import SignerCore
import SignerLibrary
import SignerPipeline
import SignerRepos

extension AppModel {
    // MARK: - Opening things

    /// Takes whatever somebody opens in Signer or shares with it. A link only ever leads to a question.
    func open(_ url: URL) {
        guard url.isFileURL else {
            guard let address = WebAddress.url(from: url.absoluteString) else { return }
            // Not every address of an app ends in the name of a file, but the link can say that it is one.
            let isApp = url.host()?.lowercased() == "install" || WebAddress.isApp(address)
            sheet = isApp ? .addApp(address.absoluteString) : .addRepo(address.absoluteString)
            return
        }
        arriving += 1
        Task {
            defer { arriving -= 1 }
            do {
                try await take(url)
            } catch {
                show(error)
            }
        }
    }

    private func take(_ url: URL) async throws {
        let copy = try await receive(url)
        defer { try? FileManager.default.removeItem(at: copy) }

        switch IncomingFile(copy) {
        case .app:
            let app = try await appStore.add(LibraryApp.arrival(copy, workspace: workspace))
            apps.insert(app, at: 0)
            place = .apps
            sheet = .sign(app.id)
        case .profile, .identity:
            try addToDraft(IncomingFile(copy), named: url)
            sheet = .addCertificate
        case .library, .debianPackage:
            // Several can be opened at once, and are for the same app then.
            try await tweakOffers.append(offer(copy, named: url.lastPathComponent))
            sheet = .addTweak
        case nil:
            throw Failure.unknownFile(url.lastPathComponent)
        }
    }

    /// Makes a copy of a file that somebody picked or opened, in a folder of ours. If iOS has made one already, that goes,
    /// even when this does not work, because it can be a key.
    func receive(_ url: URL) async throws -> URL {
        defer { if Self.isHandedOver(url) { try? FileManager.default.removeItem(at: url) } }
        return try await IncomingFile.copy(url, into: workspace.appending(path: "Inbox"))
    }

    /// Whether a file is a copy that iOS made for Signer alone, in one of the two folders it has for that. Nobody else
    /// ever deletes those.
    nonisolated static func isHandedOver(_ url: URL) -> Bool {
        let folder = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        return inboxes.contains { $0.resolvingSymlinksInPath().path == folder }
    }

    private nonisolated static var inboxes: [URL] {
        [
            .documentsDirectory.appending(path: "Inbox"),
            .temporaryDirectory.appending(path: "\(Bundle.main.bundleIdentifier ?? "")-Inbox"),
        ]
    }

    /// Deletes what is left in there from when Signer ended too early. Something new can be what it was just opened for.
    static func clearInboxes() {
        for folder in inboxes {
            let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            for file in files ?? [] {
                // When it got here. The other dates are those of the original.
                let values = try? file.resourceValues(forKeys: [.attributeModificationDateKey])
                guard let date = values?.attributeModificationDate, date < .now - 600 else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    // MARK: - Apps

    func save(_ app: LibraryApp) {
        if app.id == successor?.id {
            successor = app
        } else if let index = apps.firstIndex(where: { $0.id == app.id }) {
            apps[index] = app
        } else {
            return
        }
        do {
            try appStore.save(app)
        } catch {
            show(error)
        }
    }

    func remove(_ app: LibraryApp) {
        for job in jobs where job.appID == app.id { cancel(job) }
        if let download = download(for: app) { cancel(download) }
        do {
            try appStore.remove(app.id)
            apps.removeAll { $0.id == app.id }
        } catch {
            show(error)
        }
    }

    /// The next version of an app has its icon in the same place. The date makes it another address.
    func icon(of app: LibraryApp) -> URL {
        let date = URLQueryItem(name: "added", value: "\(app.added.timeIntervalSince1970)")
        return appStore.file(LibraryApp.iconName, of: app.id).appending(queryItems: [date])
    }

    /// Everything that there is of an app, with its signed copy and its tweaks.
    func size(of app: LibraryApp) -> Int64 { appStore.size(of: app.id) }

    func original(of app: LibraryApp) -> URL { appStore.file(LibraryApp.originalName, of: app.id) }
    func signedCopy(of app: LibraryApp) -> URL { appStore.file(LibraryApp.signedName, of: app.id) }

    // MARK: - Certificates

    /// Takes a file somebody chose for a new certificate.
    func addToDraft(_ url: URL) async throws {
        let copy = try await receive(url)
        defer { try? FileManager.default.removeItem(at: copy) }
        try addToDraft(IncomingFile(copy), named: url)
    }

    private func addToDraft(_ file: IncomingFile?, named url: URL) throws {
        switch file {
        case let .profile(profile): draft.profile = profile
        case let .identity(file): draft.file = file
        default: throw Failure(
                "This isn't part of a certificate",
                "“\(url.lastPathComponent)” is neither a .p12 nor a provisioning profile."
            )
        }
    }

    /// Nil when there was nothing to add.
    func addCertificate(password: String) async throws -> UUID? {
        guard let file = draft.file, let profile = draft.profile else { return nil }
        let secret = CertificateSecret(file: file, password: password)
        let stored = try await Self.add(secret, profile, to: certificateStore, secrets)
        guard let entry = CertificateEntry(stored) else { return nil }
        certificates.insert(entry, at: 0)
        // Nobody has to wait for Apple's answer.
        Task { await check(entry) }
        return entry.id
    }

    /// Taking the file apart is slow on purpose, so that passwords cannot be guessed quickly.
    @concurrent
    private static func add(
        _ secret: CertificateSecret, _ profile: ProvisioningProfile, to store: RecordFolder<StoredCertificate>,
        _ secrets: any SecretStore
    ) async throws -> StoredCertificate {
        try store.add(secret, profile: profile, secrets: secrets)
    }

    func remove(_ entry: CertificateEntry) {
        if entry.stored.standing == .revoked {
            // Without the certificate, nothing else says that iOS does not open these any more.
            for var app in apps where app.signed?.certificate == entry.id {
                app.signed?.isRevoked = true
                save(app)
            }
        }
        do {
            try certificateStore.remove(entry.id, secrets: secrets)
            certificates.removeAll { $0.id == entry.id }
        } catch {
            show(error)
        }
    }

    /// Asks Apple about those that have not been asked about for half a day.
    func checkCertificates() async {
        for entry in certificates where !entry.isExpired {
            if let checked = entry.stored.checked, checked > .now - 12 * 3600 { continue }
            await check(entry)
        }
    }

    func check(_ entry: CertificateEntry) async {
        guard let standing = await StandingCheck.standing(of: entry.stored),
              let index = certificates.firstIndex(where: { $0.id == entry.id }) else { return }
        certificates[index].stored.standing = standing
        certificates[index].stored.checked = .now
        try? certificateStore.save(certificates[index].stored)
    }
}

/// The two files that make a certificate. They often come one at a time.
struct CertificateDraft {
    var file: Data?
    var profile: ProvisioningProfile?
}
