import Foundation
import SignerLibrary
import SignerRepos

extension AppModel {
    static var system: OperatingSystemVersion { ProcessInfo.processInfo.operatingSystemVersion }

    // MARK: - Repos

    func loadRepos() async {
        for entry in repos {
            let repo = await repoStore.contents(of: entry.saved)
            change(entry.id) { $0.repo = repo }
        }
        await refreshRepos(olderThan: 3600)
    }

    func refreshRepos(olderThan age: TimeInterval = 0) async {
        await withTaskGroup(of: Void.self) { group in
            for entry in repos where entry.repo == nil || (entry.saved.fetched ?? .distantPast) < .now - age {
                group.addTask { await self.refresh(entry) }
            }
        }
    }

    private func refresh(_ entry: RepoEntry) async {
        change(entry.id) { $0.isRefreshing = true }
        var saved = entry.saved
        // Without a readable file here, "nothing new" would be no help.
        if entry.repo == nil { saved.tag = nil }
        do {
            let (new, repo) = try await repoStore.refresh(saved, with: fetcher)
            change(entry.id) {
                $0.saved = new
                $0.failure = nil
                if let repo { $0.repo = repo }
            }
        } catch {
            // Leaving the page in the middle of it says nothing about the repo.
            if !Task.isCancelled { change(entry.id) { $0.failure = Failure(error) } }
        }
        change(entry.id) { $0.isRefreshing = false }
    }

    private func change(_ id: UUID, _ change: (inout RepoEntry) -> Void) {
        guard let index = repos.firstIndex(where: { $0.id == id }) else { return }
        change(&repos[index])
    }

    func add(_ answer: RepoFetcher.Answer, from address: URL) throws {
        let saved = try repoStore.add(answer, from: address)
        repos.append(RepoEntry(saved: saved, repo: answer.repo))
    }

    func remove(_ entry: RepoEntry) {
        do {
            try repoStore.remove(entry.id)
            repos.removeAll { $0.id == entry.id }
        } catch {
            show(error)
        }
    }

    // MARK: - Apps in them

    /// The copy in the library that was downloaded from this place in a repo.
    func copy(of app: Repo.App, in repo: SavedRepo) -> LibraryApp? { copy(repo.address, app.bundleID, app.name) }

    /// The app that this is another version of.
    func copy(for ticket: Downloader.Ticket) -> LibraryApp? {
        Self.isUpdate(ticket.origin) ? successor : ticket.origin.flatMap { copy($0.repo, $0.bundleID, $0.name) }
    }

    private func copy(_ repo: URL, _ bundleID: String, _ name: String) -> LibraryApp? {
        apps.first { $0.origin?.repo == repo && $0.origin?.bundleID == bundleID && $0.origin?.name == name }
    }

    /// A newer version of an app in the library, with where to get it.
    func update(for app: LibraryApp) -> (entry: RepoEntry, app: Repo.App, version: Repo.Version)? {
        guard let origin = app.origin, let entry = repos.first(where: { $0.saved.address == origin.repo }),
              let listed = entry.repo?.apps.first(where: { $0.bundleID == origin.bundleID && $0.name == origin.name }),
              let version = listed.update(over: origin.version, build: origin.build, for: Self.system)
        else { return nil }
        return (entry, listed, version)
    }

    // MARK: - Downloads

    func download(of app: Repo.App, in repo: SavedRepo) -> Download? { download(repo.address, app.bundleID, app.name) }

    /// Another version of an app in the library that is on its way.
    func download(for app: LibraryApp) -> Download? {
        app.origin.flatMap { download($0.repo, $0.bundleID, $0.name) }
    }

    private func download(_ repo: URL, _ bundleID: String, _ name: String) -> Download? {
        downloads.first {
            $0.ticket.origin?.repo == repo && $0.ticket.origin?.bundleID == bundleID && $0.ticket.origin?.name == name
        }
    }

    func get(_ version: Repo.Version, of app: Repo.App, from repo: SavedRepo) {
        start(Downloader.Ticket(app, version, from: repo.address), insteadOf: download(of: app, in: repo))
    }

    /// Downloads an app from an address that is in no repo.
    func get(_ url: URL) {
        start(Downloader.Ticket(url), insteadOf: downloads.first { $0.ticket.origin == nil && $0.ticket.url == url })
        requested = downloads.last { $0.ticket.url == url }?.id
    }

    func start(_ ticket: Downloader.Ticket, insteadOf old: Download?) {
        if let old {
            guard old.hasFailed else { return }
            cancel(old)
        }
        downloads.append(Download(ticket: ticket))
        downloader.start(ticket)
    }

    func cancel(_ download: Download) {
        stoppedDownloads.insert(download.id)
        downloads.removeAll { $0.id == download.id }
        Task { await downloader.cancel(download.ticket) }
    }

    func retry(_ download: Download) {
        change(download.ticket) { $0.state = .loading(nil) }
        downloader.start(download.ticket)
    }

    private func change(_ ticket: Downloader.Ticket, _ change: (inout Download) -> Void) {
        guard !stoppedDownloads.contains(ticket.id) else { return }
        if let index = downloads.firstIndex(where: { $0.id == ticket.id }) {
            change(&downloads[index])
        } else {
            // From before the app was last closed.
            var download = Download(ticket: ticket)
            change(&download)
            downloads.append(download)
        }
    }

    func followDownloads() async {
        for ticket in await downloader.running() { change(ticket) { _ in } }
        for await event in downloader.events {
            switch event {
            case let .progress(ticket, received, expected):
                change(ticket) { $0.state = .loading(expected.map { min(1, Double(received) / Double($0)) }) }
            case let .checking(ticket):
                change(ticket) { $0.state = .checking }
            case let .finished(ticket):
                // Not in here, because it can take a while, and the other downloads go on in the meantime.
                Task { await take(ticket) }
            case let .failed(ticket, .cancelled):
                downloads.removeAll { $0.id == ticket.id }
            case let .failed(ticket, problem):
                change(ticket) { $0.state = .failed(Failure(problem)) }
                // There can be a newer release by now, and the file of the old one gone.
                if Self.isUpdate(ticket.origin) { Task { await lookForNewVersion() } }
            }
        }
    }

    /// Puts a finished download into the library. If there is another version of the app, this one takes its place.
    private func take(_ ticket: Downloader.Ticket) async {
        defer { downloader.remove(ticket) }
        guard !stoppedDownloads.contains(ticket.id) else { return }
        guard !Self.isUpdate(ticket.origin) || !Self.isOutdated(ticket.origin) else {
            return downloads.removeAll { $0.id == ticket.id }
        }
        do {
            let new = try await look(into: ticket)
            if Self.isUpdate(ticket.origin) { try check(new, for: ticket) }
            // Whatever is going on with the other version gets finished with that one.
            var waitedFor: Task<Void, Never>?
            while let old = copy(for: ticket), job(for: old) != nil, let last = lastJob, last != waitedFor {
                change(ticket) { $0.state = .waiting }
                await last.value
                waitedFor = last
            }
            guard !stoppedDownloads.contains(ticket.id) else { return }
            let app = if let old = copy(for: ticket) { try appStore.replace(old, with: new) } else { try appStore.add(new) }
            downloads.removeAll { $0.id == ticket.id }
            if Self.isUpdate(ticket.origin) {
                successor = app
                await goOn(with: ticket)
            } else {
                apps.removeAll { $0.id == app.id }
                apps.insert(app, at: 0)
            }
        } catch {
            change(ticket) { $0.state = .failed(Failure(error)) }
        }
    }

    /// Looks into one download after the other. If that ends the app, only the one with the reason in it gets the blame.
    private func look(into ticket: Downloader.Ticket) async throws -> LibraryApp.Arrival {
        let previous = lastLook
        let look = Task {
            _ = await previous?.result
            downloader.willOpen(ticket)
            let file = downloader.file(for: ticket)
            let arrival = try await LibraryApp.arrival(file, from: ticket.origin, workspace: workspace)
            downloader.didOpen(ticket)
            return arrival
        }
        lastLook = look
        return try await look.value
    }
}
