import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.place) {
            Tab("Apps", systemImage: "square.stack.3d.up", value: .apps) { AppsView() }
            Tab("Repos", systemImage: "globe", value: .repos) { ReposView() }
            Tab("Certificates", systemImage: "checkmark.seal", value: .certificates) { CertificatesView() }
            Tab("Settings", systemImage: "gearshape", value: .settings) { SettingsView() }
                .badge(model.newVersion == nil ? 0 : 1)
        }
        .tabViewStyle(.sidebarAdaptable)
        .modifier(JobAccessory())
        .sheet(item: $model.sheet) { sheet in
            Group {
                switch sheet {
                case let .sign(id): SignSheet(appID: id)
                case let .job(id): JobSheet(id: id)
                case .addCertificate: AddCertificateSheet()
                case let .addApp(address): AddAppSheet(address: address)
                case let .addRepo(address): AddRepoSheet(address: address)
                case .addTweak: AddTweakSheet()
                case let .deleteApp(id): DeleteAppSheet(id: id)
                case let .deleteCertificate(id): DeleteCertificateSheet(id: id)
                case let .removeRepo(id): RemoveRepoSheet(id: id)
                }
            }
            // A sheet that is about to close stays when the next one is of the same kind, and would keep its texts.
            .id(sheet)
            .alert($model.failure)
        }
        // An alert from down here would close the sheet above it.
        .alert(Binding { model.sheet == nil ? model.failure : nil } set: { model.failure = $0 })
        .onOpenURL { model.open($0) }
    }
}

/// The running job, above the tab bar on every screen.
private struct JobAccessory: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: model.currentJob != nil) {
                if let job = model.currentJob { JobBar(job: job) }
            }
        } else {
            // The first iOS 26 cannot hide an empty one. The rows of the apps show how it goes, but not how it went.
            content.onChange(of: model.unseenProblem?.id) { _, id in
                if let id { model.sheet = .job(id) }
            }
        }
    }
}
