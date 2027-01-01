import BackgroundTasks
import Foundation
import os

/// Lets a job go on when somebody leaves the app in the middle of it. iOS shows it as a Live Activity in the meantime.
///
/// iOS only allows that under this app's own bundle ID, which is not the one in its Info.plist when somebody signed
/// Signer under another one. The way out is the same as for installs: playing silence.
final class BackgroundTime {
    private var task: BGContinuedProcessingTask?
    private var hasEnded = false
    private var fraction = 0.0
    private let keepAlive = KeepAlive()
    private static let logger = Logger(subsystem: "cat.string.signer", category: "background")

    /// `onExpire` is called when iOS wants the job to end, or when somebody stops it from outside of the app.
    init(title: String, onExpire: @escaping () -> Void) {
        // Every job needs a name of its own, because iOS ends an app that registers the same one twice.
        let name = "\(Bundle.main.bundleIdentifier ?? "").job.\(UUID().uuidString)"
        let isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { task in
            MainActor.assumeIsolated { self.begin(task as? BGContinuedProcessingTask, onExpire) }
        }
        do {
            guard isRegistered else { throw BGTaskScheduler.Error(.notPermitted) }
            try BGTaskScheduler.shared.submit(
                BGContinuedProcessingTaskRequest(identifier: name, title: title, subtitle: "Starting")
            )
        } catch {
            Self.logger.info("no time in the background, playing silence: \(error)")
            Task { [keepAlive] in await keepAlive.start() }
        }
    }

    private func begin(_ task: BGContinuedProcessingTask?, _ onExpire: @escaping () -> Void) {
        guard let task else { return }
        // It may only start once the job is over.
        guard !hasEnded else { return task.setTaskCompleted(success: true) }
        self.task = task
        task.progress.totalUnitCount = 1000
        task.expirationHandler = { Task { @MainActor in onExpire() } }
        report(fraction, nil)
    }

    func report(_ fraction: Double, _ text: String?) {
        self.fraction = fraction
        guard let task else { return }
        task.progress.completedUnitCount = Int64(fraction * 1000)
        if let text, task.subtitle != text { task.updateTitle(task.title, subtitle: text) }
    }

    func end() {
        hasEnded = true
        task?.setTaskCompleted(success: true)
        task = nil
        keepAlive.stop()
    }
}
