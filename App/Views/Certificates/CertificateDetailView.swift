import SignerCore
import SignerLibrary
import SwiftUI

struct CertificateDetailView: View {
    @Environment(AppModel.self) private var model
    let id: UUID

    var body: some View {
        WhileThere(model.certificate(id)) { CertificateDetails(entry: $0) }
    }
}

private struct CertificateDetails: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    let entry: CertificateEntry
    @State private var isChecking = false

    var body: some View {
        List {
            PageHeader(title: entry.name, subtitle: entry.kindText) {
                CertificateIcon(entry: entry, size: AppIcon.large)
            } action: {
                Text(entry.standingText).font(.subheadline.bold()).foregroundStyle(entry.color.forText(in: colorScheme))
            }
            .accessibilityElement(children: .combine)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

            Section {
                LabeledContent("Revoked") {
                    if isChecking {
                        ProgressView()
                    } else {
                        switch entry.stored.standing {
                        case .good: Text("No")
                        case .revoked: Text("Yes").foregroundStyle(.red)
                        case nil: Text("Unknown")
                        }
                    }
                }
                Button(entry.stored.checked == nil ? "Check Now" : "Check Again") {
                    isChecking = true
                    Task {
                        await model.check(entry)
                        isChecking = false
                    }
                }
                .disabled(isChecking || entry.isExpired)
            } footer: {
                if let checked = entry.stored.checked {
                    Text("Checked \(checked, format: .relative(presentation: .named)).")
                }
            }

            Section("Information") {
                LabeledContent(entry.profile.isForOneApp ? "App ID" : "Covers", value: entry.scope)
                if let devices = entry.profile.devices { LabeledContent("Devices", value: devices.count.formatted()) }
                LabeledContent("Team ID", value: entry.profile.teamID)
                LabeledContent("Profile", value: entry.profile.name)
            }
            .textSelection(.enabled)

            let abilities = Abilities.names(for: entry.profile.entitlements.keys)
            Section("Apps Can Use") {
                if abilities.isEmpty { Text("Only the basics").foregroundStyle(.secondary) }
                ForEach(abilities, id: \.self) { Text($0) }
            }

            Section {
                Button("Delete Certificate", systemImage: "trash", role: .destructive) {
                    model.sheet = .deleteCertificate(entry.id)
                }
                .foregroundStyle(.red)
            }
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .lateNavigationTitle(entry.name)
    }
}
