import SignerLibrary
import SignerRepos
import SwiftUI

/// The page of an app in a repo, in the order the App Store has it.
struct RepoAppView: View {
    @Environment(AppModel.self) private var model
    let repo: UUID
    let id: Repo.App.ID

    var body: some View {
        if let entry = model.repos.first(where: { $0.id == repo }),
           let app = entry.repo?.apps.first(where: { $0.id == id }) {
            RepoAppPage(entry: entry, app: app)
        } else {
            ContentUnavailableView(
                "This App Is Gone",
                systemImage: "square.dashed",
                description: Text("The repo no longer lists it.")
            )
        }
    }
}

private struct RepoAppPage: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let entry: RepoEntry
    let app: Repo.App

    private var version: Repo.Version { app.latest(for: AppModel.system) ?? app.versions[0] }

    var body: some View {
        List {
            header.listRowSeparator(.hidden)
            let screenshots = sizeClass == .regular && !app.iPadScreenshots.isEmpty ? app.iPadScreenshots : app.screenshots
            if !screenshots.isEmpty {
                Screenshots(screenshots: screenshots).listRowInsets(EdgeInsets()).listRowSeparator(.hidden, edges: .top)
            }
            news
            if let about = app.about { part("About") { LongText(text: about) } }
            part("Information") { information }
            permissions
        }
        .listStyle(.plain)
        .lateNavigationTitle(app.name)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            AppIcon(url: app.iconURL, size: 110)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).font(.title2.bold())
                if let line = app.subtitle ?? app.developer { Text(line).font(.subheadline).foregroundStyle(.secondary) }
                Spacer(minLength: 8)
                GetButton(entry: entry, app: app, isProminent: true)
            }
            .frame(minHeight: 110)
        }
        .padding(.vertical, 8)
    }

    private var news: some View {
        part("What's New") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(version.title)
                    Spacer()
                    if let date = version.date { Text(date, format: .dateTime.day().month().year()) }
                }
                .font(.subheadline).foregroundStyle(.secondary)
                if let notes = version.notes { LongText(text: notes) }
                if app.versions.count > 1 {
                    // A link of its own inside of a row, without the arrow that would belong to all of it.
                    NavigationLink("All \(app.versions.count) Versions", value: RepoPlace.versions(entry.id, app.id))
                        .navigationLinkIndicatorVisibility(.hidden).foregroundStyle(.tint)
                }
            }
        }
    }

    private var information: some View {
        VStack(spacing: 10) {
            if let developer = app.developer { LabeledContent("Developer", value: developer) }
            if let size = version.size { LabeledContent("Size", value: size.formatted(.byteCount(style: .file))) }
            if let minimum = version.minimumOS { LabeledContent("Needs", value: "iOS \(minimum)") }
            if let maximum = version.maximumOS { LabeledContent("Last supported", value: "iOS \(maximum)") }
            LabeledContent("Bundle ID", value: app.bundleID)
            LabeledContent("Repo", value: entry.name)
            LabeledContent("Checksum", value: version.sha256 == nil ? "None" : "Gets checked")
        }
        .font(.subheadline)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private var permissions: some View {
        let abilities = Abilities.names(for: app.entitlements)
        if !app.privacy.isEmpty || !abilities.isEmpty {
            part("The Repo Says It Uses") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(app.privacy.sorted { $0.key < $1.key }, id: \.key) { key, text in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Abilities.accessName(for: key))
                            Text(text).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    ForEach(abilities, id: \.self) { Text($0) }
                }
                .font(.subheadline)
            }
        }
    }

    private func part(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(.vertical, 8)
    }
}

/// A few lines of it until somebody wants the rest.
struct LongText: View {
    let text: String
    var style = HierarchicalShapeStyle.primary
    @State private var isOpen = false
    @State private var height = CGFloat.zero
    @State private var wholeHeight = CGFloat.zero

    var body: some View {
        // While there are only four lines, none of them should be empty.
        let short = text.replacing(/\n\s*\n/, with: "\n")
        VStack(alignment: .leading, spacing: 4) {
            Text(isOpen ? text : short).font(.subheadline).lineLimit(isOpen ? nil : 4).foregroundStyle(style)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .background(alignment: .top) {
                    // Only laying it out tells whether something is missing. It takes no space and nobody sees it, and
                    // the start is enough to fill four lines of any screen.
                    if !isOpen {
                        Text(short.prefix(1500)).font(.subheadline).fixedSize(horizontal: false, vertical: true).hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wholeHeight = $0 }
                    }
                }
            if !isOpen, wholeHeight > height + 1 {
                Button("More") { withAnimation { isOpen = true } }.font(.subheadline).buttonStyle(.borderless)
            }
        }
    }
}

private struct Screenshots: View {
    let screenshots: [Repo.Screenshot]
    private let height: CGFloat = 380

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 12) {
                ForEach(Array(screenshots.enumerated()), id: \.offset) { _, screenshot in
                    let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                    Picture(url: screenshot.url, length: max(height, width(of: screenshot)), isWhole: true) {
                        Rectangle().fill(.fill.tertiary).frame(width: width(of: screenshot))
                    }
                    .frame(height: height)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .frame(height: height)
        .padding(.vertical, 12)
        .accessibilityElement()
        .accessibilityLabel(screenshots.count.of("screenshot", "screenshots"))
    }

    /// Until the picture is there. Then it has its own, because few repos say how large theirs are.
    private func width(of screenshot: Repo.Screenshot) -> CGFloat {
        guard let width = screenshot.width, let height = screenshot.height else { return height * 9 / 19.5 }
        return min(700, self.height * width / height)
    }
}

/// Every version a repo has of an app, for going back to an older one.
struct VersionsView: View {
    @Environment(AppModel.self) private var model
    let repo: UUID
    let id: Repo.App.ID

    var body: some View {
        List {
            if let entry = model.repos.first(where: { $0.id == repo }),
               let app = entry.repo?.apps.first(where: { $0.id == id }) {
                Section {
                    ForEach(app.versions) { version in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(version.title).font(.headline)
                                    Text(details(of: version)).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                GetButton(entry: entry, app: app, version: version)
                            }
                            if let notes = version.notes { LongText(text: notes, style: .secondary) }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listSectionSeparator(.hidden, edges: .top)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Versions")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func details(of version: Repo.Version) -> String {
        [
            version.date?.formatted(date: .abbreviated, time: .omitted), version.size?.formatted(.byteCount(style: .file)),
            version.isBeta ? "Beta" : nil,
        ].compactMap(\.self).joined(separator: " · ")
    }
}
