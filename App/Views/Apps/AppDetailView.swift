import SignerCore
import SignerLibrary
import SwiftUI

struct AppDetailView: View {
    @Environment(AppModel.self) private var model
    let id: UUID

    var body: some View {
        if let app = model.app(id) {
            AppDetails(app: app)
        } else {
            ContentUnavailableView("This App Is Gone", systemImage: "square.dashed")
        }
    }
}

private struct AppDetails: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let app: LibraryApp
    @State private var isDeleting = false

    var body: some View {
        List {
            Section {
                VStack(spacing: 14) {
                    AppIcon(url: model.icon(of: app), size: 96)
                    VStack(spacing: 4) {
                        Text(app.name).font(.title2.bold()).multilineTextAlignment(.center)
                        Text(model.activity(of: app) ?? "\(app.current.version) · \(app.current.bundleID)")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    if let offer = model.offer(for: app) { OfferButton(offer, isProminent: true) }
                }
                .frame(maxWidth: .infinity)
            } footer: {
                if let obstacle = app.obstacle { Warning(failure: obstacle) }
            }
            .listRowBackground(Color.clear)

            if let signed = app.signed { signedSection(signed) }

            Section("App") {
                LabeledContent("Version", value: "\(app.summary.version) (\(app.summary.build))")
                if let new = model.update(for: app)?.version {
                    // Some repos have several builds of a version, and others give the same number twice.
                    let build = new.build.flatMap { $0 == new.version ? nil : " (\($0))" } ?? ""
                    LabeledContent("Available", value: new.version + build)
                }
                LabeledContent("Bundle ID", value: app.summary.bundleID)
                LabeledContent("Size", value: app.size.formatted(.byteCount(style: .file)))
                if let minimum = app.summary.minimumOS { LabeledContent("Needs", value: "iOS \(minimum)") }
                if !app.summary.extensions.isEmpty {
                    LabeledContent("Extensions", value: app.summary.extensions.count.formatted())
                }
                if let origin = app.origin {
                    LabeledContent("From", value: origin.repo.host() ?? origin.repo.absoluteString)
                    if origin.bundleID != app.summary.bundleID {
                        LabeledContent("Listed as", value: origin.bundleID)
                    }
                }
            }
            .textSelection(.enabled)

            let abilities = Abilities.names(for: app.summary.parts.flatMap { $0.entitlements.map { Array($0.keys) } ?? [] })
            if !abilities.isEmpty {
                Section("Made to Use") { ForEach(abilities, id: \.self) { Text($0) } }
            }

            Section {
                ShareLink(item: model.original(of: app)) { Label("Share Original IPA", systemImage: "square.and.arrow.up") }
                Button("Delete App", systemImage: "trash", role: .destructive) { isDeleting = true }
                    .foregroundStyle(.red)
                    .deleteConfirmation(for: app, isPresented: $isDeleting) {
                        dismiss()
                        model.remove(app)
                    }
            }
        }
        .lateNavigationTitle(app.name)
        .toolbar {
            if app.obstacle == nil {
                ToolbarItem(placement: .primaryAction) { Button("Sign…") { model.sheet = .sign(app.id) } }
            }
        }
    }

    private func signedSection(_ signed: LibraryApp.Signed) -> some View {
        // The large button may offer the same, unless it is about a download.
        let isNext = if model.download(for: app) == nil, case .install = model.nextStep(for: app) { true } else { false }
        return Section {
            if signed.version != app.summary.version { LabeledContent("Version", value: signed.version) }
            LabeledContent("Bundle ID", value: signed.bundleID)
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
            if !isNext, model.job(for: app) == nil, model.canInstall(signed) {
                InstallButton(app: app, signed: signed)
            }
            ShareLink(item: model.signedCopy(of: app)) { Label("Share Signed IPA", systemImage: "square.and.arrow.up") }
        } header: {
            Text("Signed Copy")
        } footer: {
            if model.isUsable(signed), !model.canInstall(signed) {
                Text("It's signed for the App Store, and iOS only installs it from there.")
            }
        }
        .textSelection(.enabled)
    }
}
