import SwiftUI

@main
struct SignerApp: App {
    /// Only fails when iOS will not let the app create its own folders.
    @State private var model = Result { try AppModel() }
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            switch model {
            case let .success(model):
                // Apps stay in memory for days, so the start alone is not enough.
                RootView().environment(model).onChange(of: phase, initial: true) {
                    if phase == .active { Task { await model.lookForNewVersion(olderThan: 6 * 3600) } }
                }
            case let .failure(error):
                ContentUnavailableView {
                    Label("Signer Can't Start", systemImage: "externaldrive.badge.xmark")
                } description: {
                    Text(Failure(error).details ?? error.localizedDescription)
                } actions: {
                    Button("Try Again") { model = Result { try AppModel() } }.buttonStyle(.glassProminent)
                }
            }
        }
        .backgroundTask(.urlSession(AppModel.downloadSession)) {
            // iOS started the app to hand over finished downloads. It may end it again as soon as this returns.
            guard let downloader = await (try? model.get())?.downloader else { return }
            await withCheckedContinuation { continuation in
                downloader.finishBackgroundWork { continuation.resume() }
            }
        }
    }
}
