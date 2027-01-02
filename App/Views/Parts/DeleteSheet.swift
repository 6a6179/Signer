import SignerLibrary
import SwiftUI

/// Asks before something is deleted. Both this and the page about it close by themselves once it is gone.
private struct DeleteSheet<Icon: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let text: String
    var verb: LocalizedStringKey = "Delete"
    let delete: () -> Void
    @ViewBuilder var icon: Icon

    var body: some View {
        SmallSheet(title: title, text: text) { icon } status: {} buttons: {
            MainButton(title: verb, action: delete).tint(.red)
            Button("Cancel", role: .cancel) { dismiss() }.padding(.vertical, 8)
        }
    }
}

struct DeleteAppSheet: View {
    @Environment(AppModel.self) private var model
    let id: UUID
    /// Once the app is gone, it has none, and the sheet still takes a moment to close.
    @State private var size: Int64?

    var body: some View {
        WhileThere(model.app(id)) { app in
            let frees = "Frees \((size ?? model.size(of: app)).formatted(.byteCount(style: .file)))."
            DeleteSheet(
                title: "Delete \(app.name)?",
                text: app.signed == nil ? frees : "\(frees) An installed copy stays."
            ) { model.remove(app) } icon: { AppIcon(url: model.icon(of: app)) }
                .onAppear { size = model.size(of: app) }
        }
    }
}

struct DeleteCertificateSheet: View {
    @Environment(AppModel.self) private var model
    let id: UUID

    var body: some View {
        WhileThere(model.certificate(id)) { entry in
            DeleteSheet(
                title: "Delete \(model.name(of: entry))?",
                text: entry.isUsable
                    ? "Apps you signed with it keep working." : "Apps you signed with it need another certificate."
            ) { model.remove(entry) } icon: {
                CertificateIcon(entry: entry)
            }
        }
    }
}

struct RemoveRepoSheet: View {
    @Environment(AppModel.self) private var model
    let id: UUID

    var body: some View {
        WhileThere(model.repos.first { $0.id == id }) { entry in
            DeleteSheet(title: "Remove \(entry.name)?", text: "Its apps stay, but won't update.", verb: "Remove") {
                model.remove(entry)
            } icon: { AppIcon(url: entry.iconURL) }
        }
    }
}

/// For a page or a sheet about something that can be deleted. It closes when that is gone, and looks the same until then.
struct WhileThere<Item: Equatable, Content: View>: View {
    private let item: Item?
    private let content: (Item) -> Content
    @State private var last: Item?
    @Environment(\.dismiss) private var dismiss

    init(_ item: Item?, @ViewBuilder content: @escaping (Item) -> Content) {
        (self.item, self.content) = (item, content)
    }

    var body: some View {
        ZStack {
            if let item = item ?? last { content(item) }
        }
        .onChange(of: item, initial: true) { _, item in
            if let item { last = item } else { dismiss() }
        }
    }
}
