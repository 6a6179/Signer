import SignerInstall
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.manifestServiceKey) private var manifestService = ""
    @State private var space: Int64 = 0

    var body: some View {
        NavigationStack {
            List {
                SignerSection()

                Section {
                    TextField(InstallLink.defaultManifestService.absoluteString, text: $manifestService)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .foregroundStyle(isUsable ? Color.primary : .red)
                } header: {
                    Text("Install Service")
                } footer: {
                    Text(
                        isUsable
                            ? "Gets the name, bundle ID and version of apps you install." : "Not an https address. Using the default."
                    )
                }

                Section {
                    LabeledContent("Storage Used", value: space.formatted(.byteCount(style: .file)))
                    NavigationLink("Licences") { LicencesView() }
                    Link(destination: AppVersion.sourceCode) {
                        LabeledContent {
                            Text(AppVersion.current.commit).foregroundStyle(Color.secondary)
                        } label: {
                            Text("Source Code").foregroundStyle(.tint)
                        }
                    }
                } footer: {
                    if model.unreadable > 0 {
                        Text("\(model.unreadable.of("item", "items")) couldn't be read.")
                    }
                }
            }
            .navigationTitle("Settings")
            .refreshable { await model.lookForNewVersion() }
        }
        .task { await model.lookForNewVersion(olderThan: 600) }
        .task(id: model.apps) { space = model.apps.reduce(0) { $0 + model.size(of: $1) } }
    }

    private var isUsable: Bool { manifestService.isEmpty || Preferences.manifestService(manifestService) != nil }
}

/// Signer itself, with the button that puts the next version in its place.
private struct SignerSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var isStuck = false

    /// The largest picture that lies in the app as a file of its own.
    private static let icon = Bundle.main.url(forResource: "AppIcon76x76@2x~ipad", withExtension: "png")

    var body: some View {
        Section {
            IconRow(
                icon: Self.icon, title: "Signer", version: AppVersion.current.number, subtitle: Text(text),
                lines: download?.hasFailed == true ? nil : 2
            ) {
                if let offer { OfferButton(offer) }
            }
            if let version = model.newVersion, let notes = version.notes {
                VStack(alignment: .leading, spacing: 6) {
                    Text("What's New").font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                    LongText(text: notes, style: .secondary)
                }
                .padding(.vertical, 4)
            }
        }
        .alert("Signer Can't Update Itself", isPresented: $isStuck) {
            Button("Add Certificate") { model.sheet = .addCertificate }
            Button("Open Release Page") { openURL(AppVersion.releasePage) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.updateObstacle ?? "")
        }
    }

    private var job: Job? { model.successor.flatMap(model.job) }
    private var download: Download? { model.updateDownload }

    private var text: String {
        if let job { return job.text }
        if let download, !download.hasFailed || model.newVersion != nil {
            return (download.hasFailed ? "Couldn't update. " : "") + download.text
        }
        if model.releases.isHandedOver { return "Close Signer to finish the update" }
        if let version = model.newVersion {
            // After one that was only for testing, the real one has the same number.
            let isLater = version.version == AppVersion.current.number
            return "Version \(version.version)\(isLater ? " (\(version.build ?? ""))" : "") is available"
        }
        if model.releases.hasFailed { return "Couldn't check for updates" }
        guard let app = model.releases.app else {
            return model.releases.checked == nil ? "Checking for updates…" : "No update found"
        }
        guard case let .needs(system) = app.obstacle(on: AppModel.system) else { return "Up to date" }
        return "Version \(app.versions[0].version) needs iOS \(system)"
    }

    private var offer: Offer? {
        if let job { return Offer(.progress(job.progress, name: "Show Progress")) { model.sheet = .job(job.id) } }
        if let download, !download.hasFailed { return Offer(download, in: model) }
        guard model.newVersion != nil else { return nil }
        // Not the same download again. There can be a newer version by now, and the old one gone.
        return Offer(download == nil ? "Update" : "Retry") {
            if model.updateObstacle == nil { model.replaceItself() } else { isStuck = true }
        }
    }
}

/// Signer's own licence and those of what it is made of.
private struct LicencesView: View {
    var body: some View {
        List(Licence.all) { licence in
            NavigationLink {
                ScrollView {
                    Text(licence.text).font(.footnote).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .navigationTitle(licence.name)
                .navigationBarTitleDisplayMode(.inline)
            } label: {
                LabeledContent(licence.name, value: licence.kind)
            }
        }
        .contentMargins(.top, 8, for: .scrollContent)
        .navigationTitle("Licences")
        .navigationBarTitleDisplayMode(.inline)
    }
}
