import SignerCore
import SignerInstall
import SignerLibrary
import SignerPipeline
import SignerTweaks
import SwiftUI

struct SignSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let appID: UUID

    var body: some View {
        NavigationStack {
            Group {
                if let app = model.app(appID) {
                    // When another version takes its place in the meantime, the choices start over with that one.
                    SignForm(app: app).id(app.added)
                } else {
                    ContentUnavailableView("This App Is Gone", systemImage: "square.dashed")
                }
            }
            .navigationTitle("Sign App")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
    }
}

private struct SignForm: View {
    @Environment(AppModel.self) private var model
    let app: LibraryApp
    /// What was typed in here. What the profile demands on top of it is worked out each time.
    @State private var wishes: AppChanges
    @State private var chosen: UUID?
    @State private var isAddingCertificate = false
    @State private var showsOptions = false
    @State private var isChoosingTweaks = false
    @State private var reports: [UUID: TweakReport] = [:]
    /// The team that signed the copy that is on this device already, when that is known.
    @State private var installedTeam: String?
    @AppStorage("certificate") private var lastCertificate = ""

    init(app: LibraryApp) {
        self.app = app
        _wishes = State(initialValue: app.changes)
    }

    /// Without a choice, the one that was used last, unless another one can do more.
    private var entry: CertificateEntry? {
        if let entry = model.certificate(chosen) { return entry }
        let last = [app.certificate, UUID(uuidString: lastCertificate)].compactMap(model.certificate)
        let all = last + model.certificates
        return all.first(where: \.canInstall) ?? all.first(where: \.isUsable) ?? all.first
    }

    /// While they are taken apart, the app would get signed without them.
    private var isAddingTweaks: Bool { model.arrivingTweaks[app.id, default: 0] > 0 }

    var body: some View {
        let entry = entry, obstacle = app.obstacle
        let changes = entry.map { wishes.fitting($0.profile, app.summary) } ?? wishes
        Form {
            Section {
                IconRow(
                    icon: model.icon(of: app), title: changes.name ?? app.summary.name,
                    version: changes.version ?? app.summary.version,
                    subtitle: Text(changes.bundleID ?? app.summary.bundleID), lines: 1
                ) {}
            } footer: {
                if let obstacle { Warning(failure: obstacle) }
            }
            if obstacle == nil {
                certificateSection(entry)
                if let entry { effects(of: changes, entry) }
                TweaksSection(app: app, reports: reports, isAdding: isAddingTweaks) { isChoosingTweaks = true }
                options(changes, entry)
            }
        }
        .bottomBar {
            if obstacle == nil {
                VStack(spacing: 4) {
                    MainButton(title: "Sign & Install") { sign(entry, installs: true) }.disabled(entry?.canInstall != true)
                    Button("Only Sign") { sign(entry, installs: false) }.font(.subheadline).padding(.bottom, 8)
                }
                .disabled(entry?.isUsable != true || !isValid || isAddingTweaks)
            }
        }
        .sheet(isPresented: $isAddingCertificate) { AddCertificateSheet() }
        .fileImporter(
            isPresented: $isChoosingTweaks, allowedContentTypes: [.deb, .data, .framework, .directory],
            allowsMultipleSelection: true
        ) { result in
            guard case let .success(urls) = result else { return }
            Task { await model.addTweaks(urls, to: app.id) }
        }
        .task(id: app.additions) { reports = await model.reports(for: app) }
        .task(id: changes.bundleID ?? app.summary.bundleID) {
            let record = await Installer.System.record(changes.bundleID ?? app.summary.bundleID)
            installedTeam = record?.isInstalled == false ? nil : record?.teamID
        }
    }

    private var isValid: Bool { wishes.bundleID.map(AppChanges.isValid) ?? true }

    private func sign(_ entry: CertificateEntry?, installs: Bool) {
        // Another IPA can have taken its place just now. What it says on the screen is still about the old one.
        guard let entry, model.app(app.id)?.added == app.added else { return }
        var app = app
        app.changes = wishes
        app.certificate = entry.id
        lastCertificate = entry.id.uuidString
        model.save(app)
        model.sign(app, installs: installs)
    }

    // MARK: - Sections

    private func certificateSection(_ entry: CertificateEntry?) -> some View {
        Section {
            if model.certificates.count > 1 {
                Picker("Certificate", selection: Binding { entry?.id } set: { chosen = $0 }) {
                    ForEach(model.certificates) { Text(model.name(of: $0)).tag($0.id as UUID?) }
                }
            } else if let entry {
                LabeledContent("Certificate", value: entry.name)
            } else {
                Button("Add a Certificate…", systemImage: "checkmark.seal") { isAddingCertificate = true }
            }
        } footer: {
            if let entry, !entry.canInstall || entry.daysLeft < 7 {
                Text(entry.standingText).foregroundStyle(entry.canInstall ? .orange : .red)
            }
        }
    }

    @ViewBuilder
    private func effects(of changes: AppChanges, _ entry: CertificateEntry) -> some View {
        let preview = SigningPreview(app.summary, changes, entry.profile)
        let lost = Abilities.names(for: preview.lost)
        let bundleID = changes.bundleID ?? app.summary.bundleID
        Section {
            if !lost.isEmpty {
                DisclosureGroup {
                    ForEach(lost, id: \.self) { Text($0).foregroundStyle(.secondary) }
                } label: {
                    Label {
                        Text("\(lost.count.of("thing", "things")) won't work")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
            }
            if bundleID == Bundle.main.bundleIdentifier {
                let way = entry.profile.isWildcard ? "another bundle ID" : "another certificate"
                let isReplacement = model.replacesItself(bundleID, with: entry.profile)
                Label {
                    Text(
                        isReplacement
                            ? "This replaces Signer, and gets your certificates and everything else in it. Only go on if it's a new version of Signer. Any other app needs \(way)."
                            : "This has the bundle ID of Signer, and iOS doesn't let it replace Signer with this certificate. It needs \(way)."
                    )
                } icon: {
                    Image(systemName: "exclamationmark.shield").foregroundStyle(isReplacement ? .red : .orange)
                }
            } else if let team = installedTeam, team != entry.profile.teamID {
                Label {
                    Text("The copy on this device is from another developer. Delete it first, or change the bundle ID.")
                } icon: {
                    Image(systemName: "person.2").foregroundStyle(.orange)
                }
            }
            if let minimum = app.summary.minimumOS, isNewer(minimum) {
                Label {
                    Text("This app needs iOS \(minimum). You have iOS \(UIDevice.current.systemVersion).")
                } icon: {
                    Image(systemName: "iphone.slash").foregroundStyle(.orange)
                }
            }
        } footer: {
            if !lost.isEmpty {
                Text("“\(entry.name)” doesn't allow them. The rest of the app usually works.")
            } else if !preview.isKnown {
                Text(
                    "This IPA isn't signed, so nobody can say what the app needs. It gets everything the certificate allows."
                )
            }
        }
    }

    private func isNewer(_ system: String) -> Bool {
        UIDevice.current.systemVersion.compare(system, options: .numeric) == .orderedAscending
    }

    private func options(_ changes: AppChanges, _ entry: CertificateEntry?) -> some View {
        Section {
            DisclosureGroup("Options", isExpanded: $showsOptions) {
                LabeledContent("Name") {
                    TextField(app.summary.name, text: $wishes.name.orEmpty).multilineTextAlignment(.trailing)
                }
                LabeledContent("Version") {
                    TextField(app.summary.version, text: $wishes.version.orEmpty).multilineTextAlignment(.trailing)
                        .keyboardType(.numbersAndPunctuation)
                }
                if let entry, !entry.profile.isWildcard {
                    LabeledContent("Bundle ID", value: entry.profile.bundleIDPattern)
                } else {
                    LabeledContent("Bundle ID") {
                        TextField(changes.bundleID ?? app.summary.bundleID, text: $wishes.bundleID.orEmpty)
                            .multilineTextAlignment(.trailing).foregroundStyle(isValid ? Color.primary : .red)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                if !app.summary.extensions.isEmpty {
                    Toggle("Remove Extensions", isOn: forced(\.removesExtensions, changes))
                        .disabled(changes.removesExtensions && !wishes.removesExtensions)
                }
                if app.summary.hasWatchApp {
                    Toggle("Remove Watch App", isOn: forced(\.removesWatchApp, changes))
                        .disabled(changes.removesWatchApp && !wishes.removesWatchApp)
                }
                Toggle(isOn: Binding { app.additions.hasFixes } set: { isOn in
                    model.change(app.id) { $0.hasFixes = isOn }
                }) {
                    Text("Launch Fixes")
                    Text("Keeps the app from closing over things that the certificate doesn't allow")
                }
            }
        } footer: {
            if !isValid {
                Text("A bundle ID has letters, digits, hyphens and dots, like com.example.app.").foregroundStyle(.red)
            } else if let entry, changes != wishes {
                Text(consequence(of: entry.profile, changes))
            } else if showsOptions {
                Text("With another bundle ID, the app gets installed next to the one you have.")
            }
        }
    }

    /// What a profile that does not cover all of it makes of the wishes.
    private func consequence(of profile: ProvisioningProfile, _ changes: AppChanges) -> String {
        let isOne = app.summary.extensions.count == 1, extensions = isOne ? "the extension" : "the extensions"
        var parts: [String] = []
        if changes.bundleID != wishes.bundleID { parts.append("the app gets the ID \(changes.bundleID ?? "")") }
        switch (
            changes.removesExtensions && !wishes.removesExtensions, changes.removesWatchApp && !wishes.removesWatchApp
        ) {
        case (true, true): parts.append("\(extensions) and the watch app have to go")
        case (true, false): parts.append("\(extensions) \(isOne ? "has" : "have") to go")
        case (false, true): parts.append("the watch app has to go")
        case (false, false): break
        }
        return "This certificate only covers \(profile.bundleIDPattern), so \(parts.joined(separator: ", and "))."
    }

    /// Shows what is going to happen, and changes what is wanted.
    private func forced(_ key: WritableKeyPath<AppChanges, Bool>, _ changes: AppChanges) -> Binding<Bool> {
        Binding { changes[keyPath: key] } set: { wishes[keyPath: key] = $0 }
    }
}

extension Binding<String?> {
    /// For text fields, where nothing typed means nothing wanted.
    var orEmpty: Binding<String> {
        Binding<String> { wrappedValue ?? "" } set: { wrappedValue = $0.isEmpty ? nil : $0 }
    }
}
