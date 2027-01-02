import SignerCore
import SignerLibrary
import SwiftUI

struct CertificatesView: View {
    @Environment(AppModel.self) private var model
    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(model.certificates) { entry in
                        NavigationLink(value: entry.id) { CertificateRow(entry: entry) { path = [entry.id] } }
                            .navigationLinkIndicatorVisibility(.hidden)
                    }
                }
                .listSectionSeparator(.hidden, edges: .top)
            }
            .listStyle(.plain)
            .animation(.default, value: model.certificates.map(\.id))
            .overlay {
                if model.certificates.isEmpty {
                    EmptyPage("No Certificates", symbol: "checkmark.seal.fill", hint: "You need a .p12 and its profile.") {
                        WideButton("Add Certificate", systemImage: "plus") { model.sheet = .addCertificate }
                            .buttonStyle(.glassProminent)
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
    let open: () -> Void

    var body: some View {
        IconRow(
            icon: { CertificateIcon(entry: entry) }, title: model.name(of: entry), subtitle: Text(entry.kindText)
        ) {
            if let validity = entry.validity {
                OfferButton(Offer(.validity(validity, name: "Details"), action: open))
            } else {
                RowNote("Can't install")
            }
        }
        // Without the role of a destructive button, which would take the row away before anybody has confirmed it.
        .swipeActions {
            Button("Delete", systemImage: "trash") { model.sheet = .deleteCertificate(entry.id) }.tint(.red)
        }
    }
}

/// A certificate in the shape that apps have, in the color of how it is doing.
struct CertificateIcon: View {
    let entry: CertificateEntry
    var size: CGFloat = 60

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).fill(entry.color.gradient)
            .overlay {
                Image(systemName: entry.symbol).font(.system(size: size * 0.5, weight: .medium)).foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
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
        if profile.kind == .appStore { return "Can't install apps" }
        return daysLeft < 14 ? "Expires \(daysLeft.fromToday)" : "Expires \(end)"
    }

    /// Nil for one for the App Store, which no number of days helps with.
    var validity: Validity? {
        if stored.standing == .revoked { return .revoked }
        if isExpired { return .expired }
        return canInstall ? .days(daysLeft) : nil
    }

    var symbol: String {
        canInstall ? "checkmark.seal.fill" : "xmark.seal.fill"
    }

    var color: Color { validity?.color ?? .red }
}
