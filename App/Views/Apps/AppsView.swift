import SignerInstall
import SignerLibrary
import SwiftUI
import UniformTypeIdentifiers

struct AppsView: View {
    @Environment(AppModel.self) private var model
    @State private var isChoosing = false
    @State private var search = ""
    @State private var path: [UUID] = []

    private var apps: [LibraryApp] {
        search.isEmpty ? model.apps : model.apps.filter {
            $0.name.localizedStandardContains(search) || $0.current.bundleID.localizedStandardContains(search)
        }
    }

    /// Of apps that are not here yet. Otherwise the row of the app shows it.
    private var downloads: [Download] {
        model.downloads.reversed().filter {
            model.copy(for: $0.ticket) == nil && !AppModel.isUpdate($0.ticket.origin)
                && (search.isEmpty || $0.ticket.name.localizedStandardContains(search))
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { list in
                // The newest first, and an app stays where it is when it gets signed. Only its button changes.
                List {
                    Section {
                        if model.arriving > 0 {
                            HStack(spacing: 12) {
                                ProgressView().frame(width: 60, height: 60)
                                Text("Opening…").foregroundStyle(.secondary)
                            }
                        }
                        ForEach(downloads) { DownloadRow(download: $0) }
                        ForEach(apps) { app in
                            NavigationLink(value: app.id) { AppRow(app: app) }.navigationLinkIndicatorVisibility(.hidden)
                        }
                    }
                    .listSectionSeparator(.hidden, edges: .top)
                }
                .listStyle(.plain)
                // For apps that come and go, and not for every letter that is typed into the search field.
                .animation(.default, value: model.apps.map(\.id))
                .overlay {
                    if model.apps.isEmpty, model.downloads.allSatisfy({ AppModel.isUpdate($0.ticket.origin) }),
                       model.arriving == 0 {
                        empty
                    } else if !search.isEmpty, apps.isEmpty, downloads.isEmpty {
                        ContentUnavailableView.search(text: search)
                    }
                }
                .navigationTitle("Apps")
                .navigationDestination(for: UUID.self) { AppDetailView(id: $0) }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Menu("Add App", systemImage: "plus") {
                            Button("Choose a File…", systemImage: "folder") { isChoosing = true }
                            Button("Add from URL…", systemImage: "link") { model.sheet = .addApp("") }
                        }
                    }
                }
                .searchable(text: $search, prompt: "Search")
                // Whoever has just typed in an address wants to see what comes of it, and the list can be long.
                .onChange(of: model.requested) { _, id in
                    guard let id else { return }
                    (search, model.requested) = ("", nil)
                    // Only then, because it may not have been among what was searched for.
                    Task { withAnimation { list.scrollTo(id, anchor: .center) } }
                }
            }
        }
        // The page of an app can be in front of the list, when the address came from a link.
        .onChange(of: model.requested) { _, id in
            if id != nil { path = [] }
        }
        // Another signer may have claimed .ipa files under a type of its own. Allowing every file and looking inside
        // is the only way that always works.
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.ipa, .data]) { result in
            if case let .success(url) = result { model.open(url) }
        }
        .dropDestination(for: URL.self) { urls, _ in urls.forEach(model.open) }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("No Apps Yet", systemImage: "square.stack.3d.up")
        } description: {
            Text("Open an IPA from Files or from a URL, or get an app from a repo.")
        } actions: {
            Button("Choose a File…") { isChoosing = true }.buttonStyle(.glassProminent)
            Button("Add from URL…") { model.sheet = .addApp("") }.buttonStyle(.glass)
            Button("Go to Repos") { model.place = .repos }.buttonStyle(.glass)
        }
    }
}

private struct AppRow: View {
    @Environment(AppModel.self) private var model
    let app: LibraryApp
    @State private var isDeleting = false

    var body: some View {
        let download = model.download(for: app), activity = model.activity(of: app)
        IconRow(
            icon: model.icon(of: app), title: app.name, version: app.current.version,
            subtitle: Text(activity ?? app.current.bundleID),
            lines: activity == nil ? 1 : download?.hasFailed == true ? nil : 2
        ) {
            if let offer = model.offer(for: app, showsValidity: true) { OfferButton(offer) } else { RowNote("Can't sign") }
        }
        // Without the role of a destructive button, which would take the row away before anybody has confirmed it.
        .swipeActions { Button("Delete", systemImage: "trash") { isDeleting = true }.tint(.red) }
        .contextMenu {
            // The button in the row only does one thing, and may say something else. Here is all of it in words.
            if let download {
                Button("Cancel Download", systemImage: "xmark") { model.cancel(download) }
            } else if let (entry, listed, new) = model.update(for: app) {
                Button("Update to \(new.version)", systemImage: "arrow.down.circle") {
                    model.get(new, of: listed, from: entry.saved)
                }
            }
            if model.job(for: app) == nil, let signed = app.signed, model.canInstall(signed) {
                if signed.installed != nil {
                    Button("Open", systemImage: "arrow.up.forward.app") { model.launch(app) }
                }
                InstallButton(app: app, signed: signed)
            }
            if app.obstacle == nil { Button("Sign…", systemImage: "signature") { model.sheet = .sign(app.id) } }
            if app.signed != nil {
                ShareLink(item: model.signedCopy(of: app)) { Label("Share Signed IPA", systemImage: "square.and.arrow.up") }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { isDeleting = true }
        }
        .deleteConfirmation(for: app, isPresented: $isDeleting) { model.remove(app) }
    }
}

extension View {
    func deleteConfirmation(
        for app: LibraryApp, isPresented: Binding<Bool>, delete: @escaping () -> Void
    ) -> some View {
        confirmationDialog("Delete \(app.name) from Signer?", isPresented: isPresented, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: delete)
        } message: {
            Text("If it's on your Home Screen, it stays there.")
        }
    }
}

/// For where the button that does the next thing may do another one.
struct InstallButton: View {
    @Environment(AppModel.self) private var model
    let app: LibraryApp
    let signed: LibraryApp.Signed

    var body: some View {
        Button(signed.installed == nil ? "Install" : "Install Again", systemImage: "arrow.down.app") { model.install(app) }
    }
}

extension AppModel {
    /// For the one button that always does the obvious next thing. In the list, that of an app that is signed shows how
    /// long it lasts, as it does in other signers. Nil when there is no such thing.
    func offer(for app: LibraryApp, showsValidity: Bool = false) -> Offer? {
        if let job = job(for: app) {
            return Offer(.progress(job.progress, name: "Show Progress")) { self.sheet = .job(job.id) }
        }
        if let download = download(for: app) { return Offer(download, in: self) }
        let step = nextStep(for: app)
        let validity: Validity? = switch (step, showsValidity ? app.signed.flatMap(validity) : nil) {
        // A newer version is more important than how many days are left, as long as there are any.
        case (.update?, .days?): nil
        case let (_, validity): validity
        }
        func offer(_ word: LocalizedStringKey, action: @escaping () -> Void) -> Offer {
            Offer(validity.map { .validity($0, name: word) } ?? .title(word), action: action)
        }
        return switch step {
        case let .update(entry, listed, version): offer("Update") { self.get(version, of: listed, from: entry.saved) }
        case .sign: offer("Sign") { self.sheet = .sign(app.id) }
        case .install: offer("Install") { self.install(app) }
        case .open: offer("Open") { self.launch(app) }
        case nil: nil
        }
    }
}

extension Offer {
    /// To stop a download, or to try again when it did not work.
    init(_ download: Download, in model: AppModel) {
        if download.hasFailed {
            self.init("Retry") { model.retry(download) }
        } else {
            self.init(.progress(download.fraction, name: "Cancel Download", stops: true)) { model.cancel(download) }
        }
    }
}

private struct DownloadRow: View {
    @Environment(AppModel.self) private var model
    let download: Download

    var body: some View {
        IconRow(
            icon: download.ticket.iconURL, title: download.ticket.name, version: download.ticket.origin?.version,
            subtitle: Text(download.text), lines: download.hasFailed ? nil : 2
        ) {
            OfferButton(Offer(download, in: model))
        }
        .swipeActions {
            Button(download.hasFailed ? "Remove" : "Cancel", systemImage: "xmark", role: .destructive) {
                model.cancel(download)
            }
        }
    }
}
