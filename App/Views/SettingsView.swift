import SignerInstall
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.manifestServiceKey) private var manifestService = ""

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
                            ? "iOS only installs apps that a web server describes. This service does that, and sees the name, bundle ID and version of what you install. It never sees the app, your certificate or your password."
                            : "This has to be a plain address that starts with https. Until it is, Signer uses the usual service."
                    )
                }

                Section {
                    LabeledContent("Apps", value: space.formatted(.byteCount(style: .file)))
                } header: {
                    Text("Storage")
                } footer: {
                    if model.unreadable > 0 {
                        Text(
                            "\(model.unreadable.of("thing", "things")) on this device couldn't be read. Signer left everything as it was."
                        )
                    }
                }

                Section {
                    NavigationLink("Install Test") { InstallTestView() }
                } header: {
                    Text("Help")
                } footer: {
                    Text("Installs an app that's signed already and writes down every step.")
                }

                Section("About") {
                    LabeledContent("Version", value: AppVersion.current.text)
                    LabeledContent("Commit", value: AppVersion.current.commit)
                    NavigationLink("Licences") { LicencesView() }
                    Link("Source Code", destination: AppVersion.sourceCode)
                }
            }
            .navigationTitle("Settings")
            .refreshable { await model.lookForNewVersion() }
        }
        .task { await model.lookForNewVersion(olderThan: 600) }
    }

    private var isUsable: Bool { manifestService.isEmpty || Preferences.manifestService(manifestService) != nil }
    private var space: Int64 { model.apps.reduce(0) { $0 + $1.size + ($1.signed?.size ?? 0) } }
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
            Button("Add a Certificate…") { model.sheet = .addCertificate }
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
        if model.releases.hasFailed { return "Couldn't look for updates. Pull down to try again." }
        guard let app = model.releases.app else {
            return model.releases.checked == nil ? "Looking for updates" : "No update found"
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
        ScrollView {
            Text(text).font(.footnote).textSelection(.enabled).padding()
        }
        .navigationTitle("Licences")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var text: String {
        ["THIRD_PARTY_NOTICES.md", "LICENSE"].compactMap { name in
            Bundle.main.url(forResource: name, withExtension: nil).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        }.joined(separator: "\n\n")
    }
}
