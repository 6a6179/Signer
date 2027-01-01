import SignerLibrary
import SignerRepos
import SwiftUI

/// Where to go from the list of repos.
enum RepoPlace: Hashable {
    case repo(UUID)
    case app(UUID, Repo.App.ID)
    case versions(UUID, Repo.App.ID)
}

struct ReposView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if search.isEmpty {
                        ForEach(model.repos) { entry in
                            NavigationLink(value: RepoPlace.repo(entry.id)) { RepoRow(entry: entry) }
                        }
                    } else {
                        ForEach(model.repos) { entry in
                            ForEach(found(in: entry)) { RepoAppRow(entry: entry, app: $0) }
                        }
                    }
                }
                .listSectionSeparator(.hidden, edges: .top)
            }
            .listStyle(.plain)
            .overlay {
                if model.repos.isEmpty {
                    empty
                } else if !search.isEmpty, model.repos.allSatisfy({ found(in: $0).isEmpty }) {
                    ContentUnavailableView.search(text: search)
                }
            }
            .navigationTitle("Repos")
            .navigationDestination(for: RepoPlace.self) { place in
                switch place {
                case let .repo(id): RepoView(id: id)
                case let .app(id, app): RepoAppView(repo: id, id: app)
                case let .versions(id, app): VersionsView(repo: id, id: app)
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Repo", systemImage: "plus") { model.sheet = .addRepo("") }
                }
            }
            .searchable(text: $search, prompt: "Search all repos")
            .refreshable { await model.refreshRepos() }
        }
    }

    private func found(in entry: RepoEntry) -> [Repo.App] { entry.repo?.apps(matching: search) ?? [] }

    private var empty: some View {
        ContentUnavailableView {
            Label("No Repos Yet", systemImage: "globe")
        } description: {
            Text("A repo is a list of apps that someone keeps up to date. Signer reads the ones made for AltStore.")
        } actions: {
            Button("Add a Repo…") { model.sheet = .addRepo("") }.buttonStyle(.glassProminent)
        }
    }
}

extension Repo {
    /// Without anything to look for, all of them.
    func apps(matching search: String) -> [App] {
        search.isEmpty ? apps : apps.filter { app in
            app.name.localizedStandardContains(search) || app.developer?.localizedStandardContains(search) == true
                || app.bundleID.localizedStandardContains(search)
        }
    }
}

private struct RepoRow: View {
    @Environment(AppModel.self) private var model
    let entry: RepoEntry

    var body: some View {
        IconRow(icon: entry.repo?.iconURL ?? entry.repo?.apps.first?.iconURL, title: entry.name, subtitle: Text(text)) {
            if entry.isRefreshing { ProgressView() }
        }
        .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { model.remove(entry) } }
    }

    private var text: String {
        if let repo = entry.repo {
            let count = repo.apps.count.of("app", "apps")
            return entry.failure == nil ? count : "\(count) · Couldn't refresh"
        }
        return entry.failure?.title ?? "Loading"
    }
}
