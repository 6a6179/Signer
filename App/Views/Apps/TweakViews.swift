import SignerLibrary
import SignerTweaks
import SwiftUI

/// The tweaks of an app, as a part of the sheet that signs it.
struct TweaksSection: View {
    @Environment(AppModel.self) private var model
    let app: LibraryApp
    let reports: [UUID: TweakReport]
    let isAdding: Bool
    let add: () -> Void

    var body: some View {
        Section {
            ForEach(app.additions.tweaks) { tweak in
                NavigationLink { TweakView(appID: app.id, tweakID: tweak.id) } label: {
                    TweakRow(
                        tweak: tweak, report: reports[tweak.id], isPaused: app.additions.paused.contains(tweak.id)
                    )
                }
            }
            .onMove { from, to in model.change(app.id) { $0.tweaks.move(fromOffsets: from, toOffset: to) } }
            .onDelete { offsets in
                offsets.map { app.additions.tweaks[$0].id }.forEach { model.removeTweak($0, from: app.id) }
            }
            HStack {
                Button("Add Tweaks…", systemImage: "plus", action: add).disabled(isAdding)
                if isAdding {
                    Spacer()
                    ProgressView()
                }
            }
        } header: {
            Text("Tweaks")
        } footer: {
            if !app.additions.tweaks.isEmpty { Text(TweakView.warning) }
        }
    }
}

private struct TweakRow: View {
    let tweak: Tweak
    let report: TweakReport?
    let isPaused: Bool

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(tweak.name)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: {
            if isPaused {
                Image(systemName: "pause.circle").foregroundStyle(.secondary)
            } else if let report {
                Image(systemName: report.verdict.symbol).foregroundStyle(report.verdict.color)
            } else {
                ProgressView()
            }
        }
    }

    private var subtitle: String {
        [tweak.version.map { "Version \($0)" }, isPaused ? "Off" : report?.verdict.text]
            .compactMap(\.self).joined(separator: " · ")
    }
}

struct TweakView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let appID: UUID
    let tweakID: UUID
    @State private var report: TweakReport?

    static let warning = "A tweak can see and do everything that the app can. Only add those you trust."

    var body: some View {
        if let app = model.app(appID), let tweak = app.additions.tweaks.first(where: { $0.id == tweakID }) {
            List {
                Section {
                    if let report {
                        Label {
                            Text(report.verdict.text).font(.headline)
                        } icon: {
                            Image(systemName: report.verdict.symbol).foregroundStyle(report.verdict.color)
                        }
                        ForEach(report.findings, id: \.self) { Text($0.text(for: app.summary.bundleID)) }
                    }
                } footer: {
                    Text("This is an estimate. Only trying it shows whether it works.")
                }

                Section {
                    Toggle("Use This Tweak", isOn: Binding { !app.additions.paused.contains(tweak.id) } set: { isOn in
                        model.change(appID) { if isOn { $0.paused.remove(tweak.id) } else { $0.paused.insert(tweak.id) } }
                    })
                } footer: {
                    Text("Changes count from the next time you sign the app.")
                }

                Section("Details") {
                    if let version = tweak.version { LabeledContent("Version", value: version) }
                    ForEach(tweak.libraries, id: \.self) { LabeledContent("Loads", value: $0) }
                    ForEach(tweak.targets, id: \.self) { LabeledContent("Made for", value: $0) }
                }
                .textSelection(.enabled)

                Section {
                    Button("Remove Tweak", systemImage: "trash", role: .destructive) {
                        dismiss()
                        model.removeTweak(tweak.id, from: appID)
                    }
                    .foregroundStyle(.red)
                }
            }
            .navigationTitle(tweak.name)
            .navigationBarTitleDisplayMode(.inline)
            .task { report = await model.reports(for: app)[tweak.id] }
        }
    }
}

/// For a tweak that was opened from somewhere else: which app gets it?
struct AddTweakSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !model.tweakOffers.isEmpty, !apps.isEmpty {
                    Section {
                        ForEach(apps.filter(isMeant) + apps.filter { !isMeant($0) }) { app in
                            Button { giveAll(to: app) } label: {
                                IconRow(
                                    icon: model.icon(of: app), title: app.name, version: app.current.version,
                                    subtitle: Text(app.current.bundleID), lines: 1
                                ) {
                                    if isMeant(app) { RowNote("Made for it") }
                                }
                            }
                            .tint(.primary)
                        }
                    } header: {
                        Text("Which app gets \(model.tweakOffers.map { "“\($0.tweak.name)”" }.formatted())?").textCase(nil)
                    } footer: {
                        Text(TweakView.warning)
                    }
                }
            }
            .overlay {
                if apps.isEmpty {
                    ContentUnavailableView(
                        "No Apps Yet", systemImage: "square.stack.3d.up",
                        description: Text("A tweak changes an app, so add the app first. Then open the tweak again.")
                    )
                }
            }
            .navigationTitle("Add Tweak")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .onDisappear { model.withdrawOffers() }
    }

    /// Those that can be signed at all.
    private var apps: [LibraryApp] { model.apps.filter { $0.obstacle == nil } }

    private func isMeant(_ app: LibraryApp) -> Bool {
        model.tweakOffers.contains { $0.tweak.targets.contains(app.summary.bundleID) }
    }

    private func giveAll(to app: LibraryApp) {
        do {
            for offer in model.tweakOffers { try model.give(offer, to: app.id) }
            model.sheet = .sign(app.id)
        } catch {
            dismiss()
            model.show(error)
        }
    }
}

// MARK: - In words

extension TweakReport.Verdict {
    var text: String {
        switch self {
        case .shouldWork: "Should work"
        case .mayNotWork: "May not work"
        case .wontLoad: "Won't load"
        }
    }

    var symbol: String {
        switch self {
        case .shouldWork: "checkmark.circle.fill"
        case .mayNotWork: "exclamationmark.triangle.fill"
        case .wontLoad: "xmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .shouldWork: .green
        case .mayNotWork: .orange
        case .wontLoad: .red
        }
    }
}

private extension TweakReport.Finding {
    /// "Orion.framework/Orion" says the same thing twice.
    private static func plain(_ name: String) -> String { name.split(separator: "/").first.map(String.init) ?? name }

    func text(for bundleID: String) -> String {
        switch self {
        case let .damaged(name): "\(name) is damaged."
        case let .wrongKind(name): "\(name) wasn't made for iPhones."
        case let .encrypted(name): "\(name) is encrypted, so only its developer can use it."
        case let .missing(names):
            "It needs \(names.map(Self.plain).formatted()), and nothing here has \(names.count == 1 ? "that" : "those"). If there's a package with \(names.count == 1 ? "it" : "them"), add it too."
        case .hooksFunctions:
            "It changes C functions. Signer can do that for functions of iOS, but not for those inside of the app."
        case .changesCode:
            "It rewrites code while the app runs. iOS doesn't allow that, so this part of it does nothing."
        case let .replaced(name, other, _):
            "“\(other)” comes with another \(Self.plain(name)), and the app only gets that one. The tweak further up in the list wins."
        case .onlyLibraries: "Nothing in it runs in an app by itself. It only has libraries that other tweaks can use."
        case let .madeFor(targets):
            "It was made for \(targets.count > 3 ? "\(targets.count) other apps" : targets.formatted()). This app is \(bundleID)."
        }
    }
}
