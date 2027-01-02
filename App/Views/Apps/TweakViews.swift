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
                Button("Add Tweaks", systemImage: "plus", action: add).disabled(isAdding)
                if isAdding {
                    Spacer()
                    ProgressView()
                }
            }
        } header: {
            if !app.additions.tweaks.isEmpty { Text("Tweaks") }
        } footer: {
            if let broken = app.additions.active.first(where: { reports[$0.id]?.isBroken($0) == true }) {
                Text("“\(broken.name)” can't be loaded. Turn it off or remove it.").foregroundStyle(.red)
            } else if !app.additions.tweaks.isEmpty {
                Text(TweakView.warning)
            }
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

    static let warning = "Only add tweaks you trust."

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
                }

                Section {
                    Toggle("Use This Tweak", isOn: Binding { !app.additions.paused.contains(tweak.id) } set: { isOn in
                        model.change(appID) { if isOn { $0.paused.remove(tweak.id) } else { $0.paused.insert(tweak.id) } }
                    })
                    if let version = tweak.version { LabeledContent("Version", value: version) }
                }

                Section {
                    Button("Remove Tweak", systemImage: "trash", role: .destructive) {
                        dismiss()
                        model.removeTweak(tweak.id, from: appID)
                    }
                    .foregroundStyle(.red)
                }
            }
            .contentMargins(.top, 8, for: .scrollContent)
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
                        // Not below the list, where it is out of sight as soon as there are a few apps.
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Which app gets \(model.tweakOffers.map { "“\($0.tweak.name)”" }.formatted())?")
                            Text(TweakView.warning).font(.footnote).fontWeight(.regular)
                        }
                    }
                }
            }
            .overlay {
                if apps.isEmpty {
                    ContentUnavailableView(
                        "No Apps", systemImage: "square.stack.3d.up",
                        description: Text("Add the app first, then open the tweak again.")
                    )
                }
            }
            .navigationTitle("Add Tweak")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .onDisappear { model.withdrawOffers() }
    }

    /// Those that can be signed at all. Signer is not meant for this, and can still get some in its own sheet.
    private var apps: [LibraryApp] {
        model.apps.filter { $0.obstacle == nil && $0.summary.bundleID != Bundle.main.bundleIdentifier }
    }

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

extension TweakReport {
    /// Whether the app cannot even be signed with it, because iOS would not load what it consists of.
    func isBroken(_ tweak: Tweak) -> Bool {
        findings.contains {
            switch $0 {
            case let .damaged(name), let .wrongKind(name), let .encrypted(name): tweak.libraries.contains(name)
            default: false
            }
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
        case let .encrypted(name): "\(name) is encrypted."
        case let .missing(names):
            "Needs \(names.map(Self.plain).formatted()). Add \(names.count == 1 ? "it" : "them") too."
        case .hooksFunctions:
            "Hooks C functions. That works for those of iOS, but not for the app's own."
        case .changesCode:
            "Patches code at runtime, which iOS blocks."
        case let .replaced(name, other, _):
            "“\(other)” has its own \(Self.plain(name)) and wins, because it's further up."
        case .onlyLibraries: "Only has libraries for other tweaks."
        case let .madeFor(targets):
            "Made for \(targets.count > 3 ? "\(targets.count) other apps" : targets.formatted()), not \(bundleID)."
        }
    }
}
