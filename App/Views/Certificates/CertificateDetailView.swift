import SignerCore
import SignerLibrary
import SwiftUI

struct CertificateDetailView: View {
    @Environment(AppModel.self) private var model
    let id: UUID

    var body: some View {
        if let entry = model.certificate(id) {
            CertificateDetails(entry: entry)
        } else {
            ContentUnavailableView("This Certificate Is Gone", systemImage: "seal")
        }
    }
}

private struct CertificateDetails: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let entry: CertificateEntry
    @State private var isDeleting = false
    @State private var isChecking = false

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: entry.symbol).font(.system(size: 56)).foregroundStyle(entry.color)
                    Text(entry.name).font(.title2.bold()).multilineTextAlignment(.center)
                    Text(entry.standingText).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
            .listRowBackground(Color.clear)

            Section {
                LabeledContent("Apple says") {
                    if isChecking {
                        ProgressView()
                    } else {
                        switch entry.stored.standing {
                        case .good: Text("Good")
                        case .revoked: Text("Revoked").foregroundStyle(.red)
                        case nil: Text("No answer yet")
                        }
                    }
                }
                Button("Ask Again") {
                    isChecking = true
                    Task {
                        await model.check(entry)
                        isChecking = false
                    }
                }
                .disabled(isChecking || entry.isExpired)
            } footer: {
                if let checked = entry.stored.checked { Text("Asked \(checked, format: .relative(presentation: .named)).") }
            }

            Section("Details") {
                LabeledContent("Kind", value: entry.kindText)
                LabeledContent("Covers", value: entry.scope)
                if let devices = entry.profile.devices { LabeledContent("Devices", value: devices.count.formatted()) }
                LabeledContent("Profile until") { Text(entry.profile.expires, format: .dateTime.day().month().year()) }
                LabeledContent("Certificate until") {
                    Text(entry.certificate.expires, format: .dateTime.day().month().year())
                }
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
                Button("Delete Certificate", systemImage: "trash", role: .destructive) { isDeleting = true }
                    .foregroundStyle(.red)
                    .confirmationDialog(
                        "Delete this certificate and its key?",
                        isPresented: $isDeleting,
                        titleVisibility: .visible
                    ) {
                        Button("Delete", role: .destructive) {
                            dismiss()
                            model.remove(entry)
                        }
                    } message: {
                        Text(
                            entry.isUsable
                                ? "Signed apps keep working. To sign with it again you need the .p12 and its password."
                                : "Apps signed with it don't open any more. Sign them again with another certificate."
                        )
                    }
            }
        }
        .lateNavigationTitle(entry.name)
    }
}
