import SignerCore
import SignerLibrary
import SwiftUI

struct CertificatesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            List(model.certificates) { entry in
                NavigationLink(value: entry.id) { CertificateRow(entry: entry) }
            }
            .overlay {
                if model.certificates.isEmpty {
                    ContentUnavailableView {
                        Label("No Certificates Yet", systemImage: "checkmark.seal")
                    } description: {
                        Text("Signing takes a certificate (.p12) and the provisioning profile that belongs to it.")
                    } actions: {
                        Button("Add a Certificate…") { model.sheet = .addCertificate }.buttonStyle(.glassProminent)
                    }
                }
            }
            .navigationTitle("Certificates")
            .navigationDestination(for: UUID.self) { CertificateDetailView(id: $0) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Certificate", systemImage: "plus") { model.sheet = .addCertificate }
                }
            }
            .refreshable { for entry in model.certificates { await model.check(entry) } }
        }
    }
}

private struct CertificateRow: View {
    @Environment(AppModel.self) private var model
    let entry: CertificateEntry

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.symbol).font(.title2).foregroundStyle(entry.color).frame(width: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.name(of: entry)).font(.headline)
                Text("\(entry.kindText) · \(entry.standingText)").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

extension CertificateEntry {
    var kindText: String {
        switch profile.kind {
        case .development: "Development"
        case .adHoc: "Ad hoc"
        case .enterprise: "Enterprise"
        case .appStore: "App Store only"
        }
    }

    var standingText: String {
        let end = expires.formatted(date: .abbreviated, time: .omitted)
        if isExpired { return "Expired \(end)" }
        if stored.standing == .revoked { return "Revoked by Apple" }
        if profile.kind == .appStore { return "Can't install apps on devices" }
        return daysLeft < 14 ? "Expires \(daysLeft.fromToday)" : "Expires \(end)"
    }

    var symbol: String {
        canInstall ? "checkmark.seal.fill" : "xmark.seal.fill"
    }

    var color: Color {
        canInstall ? Validity.days(daysLeft).color : .red
    }
}
