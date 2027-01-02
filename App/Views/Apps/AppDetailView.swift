import SignerCore
import SignerLibrary
import SignerRepos
import SwiftUI

struct AppDetailView: View {
    @Environment(AppModel.self) private var model
    let id: UUID

    var body: some View {
        WhileThere(model.app(id)) { AppDetails(app: $0) }
    }
}

private struct AppDetails: View {
    @Environment(AppModel.self) private var model
    let app: LibraryApp

    var body: some View {
        let update = model.update(for: app)?.version
        List {
            Section {
                PageHeader(title: app.name, subtitle: model.activity(of: app) ?? version(with: update)) {
                    AppIcon(url: model.icon(of: app), size: AppIcon.large)
                } action: {
                    if let offer = model.offer(for: app) { OfferButton(offer, isProminent: true) }
                }
                .listRowInsets(EdgeInsets())
            } footer: {
                if let obstacle = app.obstacle { Warning(failure: obstacle) }
            }
            .listRowBackground(Color.clear)

            if let signed = app.signed { signature(signed) }

            Section("Information") {
                LabeledContent("Bundle ID", value: app.summary.bundleID)
                LabeledContent("Size", value: app.size.formatted(.byteCount(style: .file)))
                if let minimum = app.summary.minimumOS { LabeledContent("Requires", value: "iOS \(minimum)") }
                if !app.summary.extensions.isEmpty {
                    LabeledContent("Extensions", value: app.summary.extensions.count.formatted())
                }
                if let origin = app.origin {
                    let repo = model.repos.first { $0.saved.address == origin.repo }?.name
                    LabeledContent("Repo", value: repo ?? origin.repo.host() ?? origin.repo.absoluteString)
                }
            }
            .textSelection(.enabled)

            let permissions = Abilities.permissions(for: app.summary.parts.flatMap {
                $0.entitlements.map { Array($0.keys) } ?? []
            })
            if !permissions.isEmpty {
                Section("Permissions") { ForEach(permissions, id: \.self) { Text($0) } }
            }

            Section {
                if let signed = app.signed {
                    if !offers(.install), model.job(for: app) == nil, model.canInstall(signed) { InstallButton(
                        app: app,
                        signed: signed
                    ) }
                    ShareLink(item: model.signedCopy(of: app)) {
                        Label("Share Signed IPA", systemImage: "square.and.arrow.up")
                    }
                }
                ShareLink(item: model.original(of: app)) {
                    Label(app.signed == nil ? "Share IPA" : "Share Original IPA", systemImage: "square.and.arrow.up")
                }
                Button("Delete App", systemImage: "trash", role: .destructive) { model.sheet = .deleteApp(app.id) }
                    .foregroundStyle(.red)
            }
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .lateNavigationTitle(app.name)
        .toolbar {
            if app.obstacle == nil, !offers(.sign) {
                ToolbarItem(placement: .primaryAction) { Button("Sign") { model.sheet = .sign(app.id) } }
            }
        }
    }

    /// Whether the large button does this already. While something is going on, that is what it is about.
    private func offers(_ step: AppModel.NextStep.Kind) -> Bool {
        model.download(for: app) == nil && model.job(for: app) == nil && model.nextStep(for: app)?.kind == step
    }

    /// Some repos have several builds of a version, and others give the same number twice.
    private func version(with update: Repo.Version?) -> String {
        let current = app.current.version
        guard let update else { return current }
        guard update.version == current else { return "\(current) → \(update.version)" }
        return update.build.map { "\(current) → \(update.version) (\($0))" } ?? current
    }

    private func signature(_ signed: LibraryApp.Signed) -> some View {
        Section {
            if signed.bundleID != app.summary.bundleID { LabeledContent("Bundle ID", value: signed.bundleID) }
            LabeledContent("Certificate", value: model.certificate(signed.certificate).map(model.name(of:)) ?? "Deleted")
            if let tweaks = signed.tweaks, !tweaks.isEmpty { LabeledContent("Tweaks", value: tweaks.formatted()) }
            if model.isRevoked(signed) {
                LabeledContent("Status") { Text("Certificate revoked").foregroundStyle(.red) }
            } else {
                LabeledContent(model.isUsable(signed) ? "Expires" : "Expired") {
                    Text(signed.expires, format: .dateTime.day().month().year())
                        .foregroundStyle(model.isUsable(signed) ? Color.secondary : .red)
                }
            }
        } header: {
            Text("Signature")
        } footer: {
            if model.isUsable(signed), !model.canInstall(signed) {
                Text("Signed for the App Store. iOS doesn't install it from here.")
            }
        }
        .textSelection(.enabled)
    }
}
