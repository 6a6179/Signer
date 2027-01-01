import SignerLibrary
import SignerRepos
import SwiftUI

struct RepoView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    @State private var search = ""
    @State private var isRemoving = false

    private var entry: RepoEntry? { model.repos.first { $0.id == id } }

    var body: some View {
        List {
            if let entry, let repo = entry.repo {
                Section {
                    if search.isEmpty, let about = repo.about ?? repo.subtitle {
                        Text(about).foregroundStyle(.secondary)
                    }
                    ForEach(repo.apps(matching: search)) { RepoAppRow(entry: entry, app: $0) }
                    if search.isEmpty, repo.skipped > 0 {
                        Text("\(repo.skipped.of("entry", "entries")) of this repo can't be read.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .listSectionSeparator(.hidden, edges: .top)
            }
        }
        .listStyle(.plain)
        .overlay {
            if let entry, entry.repo == nil {
                if let failure = entry.failure {
                    ContentUnavailableView {
                        Label(failure.title, systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(failure.details ?? "")
                    } actions: {
                        Button("Try Again") { Task { await model.refreshRepos() } }.buttonStyle(.glass)
                    }
                } else {
                    ProgressView()
                }
            } else if let repo = entry?.repo, !search.isEmpty, repo.apps(matching: search).isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationTitle(entry?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Search this repo")
        .refreshable { await model.refreshRepos() }
        .toolbar {
            if let entry {
                Menu("More", systemImage: "ellipsis") {
                    if let website = entry.repo?.website { Link(destination: website) { Label(
                        "Website",
                        systemImage: "safari"
                    ) } }
                    ShareLink("Share Repo", item: entry.saved.address)
                    Button("Remove Repo", systemImage: "trash", role: .destructive) { isRemoving = true }
                }
            }
        }
        .confirmationDialog("Remove \(entry?.name ?? "this repo")?", isPresented: $isRemoving, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                dismiss()
                if let entry { model.remove(entry) }
            }
        } message: {
            Text("Apps you got from it stay, and get no more updates.")
        }
    }
}

struct RepoAppRow: View {
    let entry: RepoEntry
    let app: Repo.App

    var body: some View {
        NavigationLink(value: RepoPlace.app(entry.id, app.id)) {
            IconRow(
                icon: app.iconURL,
                title: app.name,
                subtitle: Text(app.line ?? app.developer ?? "Version \(app.versions[0].version)")
            ) {
                GetButton(entry: entry, app: app)
            }
        }
        .navigationLinkIndicatorVisibility(.hidden)
    }
}

/// Gets an app, shows how far that is, or says why it cannot be had.
struct GetButton: View {
    @Environment(AppModel.self) private var model
    let entry: RepoEntry
    let app: Repo.App
    /// Nil for the newest one that runs here.
    var version: Repo.Version?
    var isProminent = false

    var body: some View {
        if let offer {
            OfferButton(offer, isProminent: isProminent).disabled(isBusyElsewhere)
        } else {
            RowNote(obstacle)
        }
    }

    private var wanted: Repo.Version? { version ?? app.latest(for: AppModel.system) }
    private var download: Download? { model.download(of: app, in: entry.saved) }

    /// Another version of it is on its way. There is only room for one of them.
    private var isBusyElsewhere: Bool { download.map { !$0.hasFailed && !isFor(wanted, $0) } ?? false }

    private func isFor(_ version: Repo.Version?, _ download: Download) -> Bool {
        download.ticket.origin?.version == version?.version && download.ticket.origin?.build == version?.build
    }

    private var offer: Offer? {
        if let download, isFor(wanted, download) { return Offer(download, in: model) }
        guard !app.needsPatreon, let wanted, wanted.runs(on: AppModel.system) else { return nil }
        let copy = model.copy(of: app, in: entry.saved), origin = copy?.origin
        if let copy, origin?.version == wanted.version, origin?.build == wanted.build {
            return Offer("View") {
                model.place = .apps
                model.sheet = .sign(copy.id)
            }
        }
        // Somebody can have a newer version than the one that is offered, for instance a beta.
        let isUpdate = version == nil && origin
            .map { app.update(over: $0.version, build: $0.build, for: AppModel.system) != nil } ?? false
        return Offer(isUpdate ? "Update" : "Get") { model.get(wanted, of: app, from: entry.saved) }
    }

    private var obstacle: LocalizedStringKey {
        if app.needsPatreon { return "Patreon only" }
        return switch wanted?.obstacle(on: AppModel.system) ?? app.obstacle(on: AppModel.system) {
        case let .needs(system): "Needs iOS \(system)"
        case let .lastSupported(system): "Up to iOS \(system)"
        case nil: "Not available"
        }
    }
}
