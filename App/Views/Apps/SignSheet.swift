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
    @Environment(\.dynamicTypeSize) private var typeSize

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
        .contentMargins(.top, 8, for: .scrollContent)
        .listSectionSpacing(.compact)
        .bottomBar {
            if obstacle == nil {
                VStack(spacing: 4) {
                    MainButton(title: "Sign & Install") { sign(entry, installs: true) }.disabled(entry?.canInstall != true)
                    Button("Sign Only") { sign(entry, installs: false) }.font(.subheadline).padding(.bottom, 8)
                }
                .disabled(
                    entry?.isUsable != true || !isValid || isAddingTweaks || isRefused(changes, entry) || hasBrokenTweak
                )
            }
        }
        // Whoever adds one here wants to sign with it.
        .sheet(isPresented: $isAddingCertificate) { AddCertificateSheet { chosen = $0 } }
        .filePicker(
            isPresented: $isChoosingTweaks, types: [.deb, .data], folders: [.framework, .directory], allowsMany: true
        ) { urls in
            Task { await model.addTweaks(urls, to: app.id) }
        }
        .task(id: app.additions) { reports = await model.reports(for: app) }
        .task(id: changes.bundleID ?? app.summary.bundleID) {
            let record = await Installer.System.record(changes.bundleID ?? app.summary.bundleID)
            installedTeam = record?.isInstalled == false ? nil : record?.teamID
        }
    }

    /// Signing would end with an error. Anything else that a report says is only an estimate.
    private var hasBrokenTweak: Bool { app.additions.active.contains { reports[$0.id]?.isBroken($0) == true } }

    private var isValid: Bool { wishes.bundleID.map(AppChanges.isValid) ?? true }

    /// Whether it would be too close to Signer with this certificate.
    private func isRefused(_ changes: AppChanges, _ entry: CertificateEntry?) -> Bool {
        let bundleID = changes.bundleID ?? app.summary.bundleID
        if AppModel.itself?.isImitated(by: bundleID) == true { return true }
        guard let entry, model.isTaken(entry.profile) else { return false }
        return !model.replacesItself(bundleID, with: entry.profile)
    }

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
            if let entry {
                // A picker of its own puts longer names below its title, and there they line up with nothing.
                Menu {
                    Picker("Certificate", selection: Binding { entry.id } set: { chosen = $0 }) {
                        ForEach(model.certificates) { Text(model.name(of: $0)).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                    Button("Add Certificate", systemImage: "plus") { isAddingCertificate = true }
                } label: {
                    HStack(spacing: 6) {
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
                        layout {
                            Text("Certificate").foregroundStyle(Color.primary).layoutPriority(1)
                            Text(model.name(of: entry)).lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .trailing)
                        }
                        Image(systemName: "chevron.up.chevron.down").font(.footnote)
                    }
                    .foregroundStyle(Color.secondary)
                }
            } else {
                Button("Add Certificate", systemImage: "checkmark.seal") { isAddingCertificate = true }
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
                        Text("\(lost.count.of("feature", "features")) won't work")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
            }
            if isRefused(changes, entry) {
                Label {
                    Text(
                        model.isTaken(entry.profile)
                            ? "Signer uses the app ID of this certificate itself. \(Failure.ownID)"
                            : "Too close to Signer's own bundle ID. Use another one."
                    )
                } icon: {
                    Image(systemName: "exclamationmark.shield").foregroundStyle(.red)
                }
            } else if bundleID == Bundle.main.bundleIdentifier {
                let way = model.isTaken(entry.profile) ? "another certificate" : "another bundle ID"
                let isReplacement = model.replacesItself(bundleID, with: entry.profile)
                Label {
                    Text(
                        isReplacement
                            ? "This replaces Signer and gets your certificates. Only continue if it's an update of Signer. Other apps need \(way)."
                            : "Signer has this bundle ID already, and this certificate can't replace it. Use \(way)."
                    )
                } icon: {
                    Image(systemName: "exclamationmark.shield").foregroundStyle(isReplacement ? .red : .orange)
                }
            } else if let team = installedTeam, team != entry.profile.teamID {
                Label {
                    Text("Installed with another certificate. Delete it first, or change the bundle ID.")
                } icon: {
                    Image(systemName: "person.2").foregroundStyle(.orange)
                }
            }
            if let minimum = app.summary.minimumOS, isNewer(minimum) {
                Label {
                    Text("Needs iOS \(minimum). You have \(UIDevice.current.systemVersion).")
                } icon: {
                    Image(systemName: "iphone.slash").foregroundStyle(.orange)
                }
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
                LabeledContent("Bundle ID") {
                    TextField(changes.bundleID ?? app.summary.bundleID, text: $wishes.bundleID.orEmpty)
                        .multilineTextAlignment(.trailing).foregroundStyle(isValid ? Color.primary : .red)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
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
                    Text("Stops crashes from missing permissions")
                }
            }
        } footer: {
            if !isValid {
                Text("Use letters, digits, hyphens and dots, like com.example.app.").foregroundStyle(.red)
            } else {
                let notes = [
                    entry.flatMap { consequence(of: $0.profile, changes) },
                    entry.flatMap { limits(of: $0.profile, changes) },
                    showsOptions ? "Another bundle ID installs a second copy." : nil,
                ]
                Text(notes.compactMap(\.self).joined(separator: "\n\n"))
            }
        }
    }

    /// Some parts of iOS go by the app ID in the signature and do not know the app when that is not its bundle ID.
    private func limits(of profile: ProvisioningProfile, _ changes: AppChanges) -> String? {
        guard showsOptions, profile.isForOneApp, !model.isTaken(profile),
              !profile.covers(changes.bundleID ?? app.summary.bundleID) else { return nil }
        return "If opening files or background downloads break, use \(profile.bundleIDPattern). Only one app can have it."
    }

    /// What a profile that is not for all of it makes of the wishes.
    private func consequence(of _: ProvisioningProfile, _ changes: AppChanges) -> String? {
        let removed = [
            changes.removesExtensions && !wishes.removesExtensions
                ? app.summary.extensions.count == 1 ? "extension" : "extensions" : nil,
            changes.removesWatchApp && !wishes.removesWatchApp ? "watch app" : nil,
            changes.removesClips == true && !changes.removesExtensions ? "app clip" : nil,
        ].compactMap(\.self)
        let effects = [
            changes.bundleID == wishes.bundleID ? nil : "changes the bundle ID to \(changes.bundleID ?? "")",
            removed.isEmpty ? nil : "removes the \(removed.formatted())",
        ].compactMap(\.self)
        return effects.isEmpty ? nil : "This certificate \(effects.formatted())."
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
