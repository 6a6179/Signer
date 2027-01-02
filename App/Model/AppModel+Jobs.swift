import Foundation
import SignerCore
import SignerInstall
import SignerLibrary
import SignerPipeline
import UIKit

extension AppModel {
    /// The one to show in the tab bar: whatever runs, or else what ended and nobody has looked at yet. One with a problem
    /// comes first then.
    var currentJob: Job? { jobs.first(where: \.isRunning) ?? jobs.last(where: \.hasProblem) ?? jobs.last }

    /// One that did not end well while nobody was looking. Nil as long as something else lies over the screen.
    var unseenProblem: Job? { sheet == nil && failure == nil ? jobs.last(where: \.hasProblem) : nil }

    func job(for app: LibraryApp) -> Job? { jobs.first { $0.appID == app.id && $0.isRunning } }

    /// Signs with what is set for the app, and then installs it.
    func sign(_ app: LibraryApp, installs: Bool) { start(Job(app, signs: true, installs: installs)) }

    /// Installs what was signed before.
    func install(_ app: LibraryApp) {
        start(Job(app, name: app.signed?.name, signs: false, installs: true))
    }

    private func start(_ job: Job) {
        // Nobody has seen yet what went wrong with the others that are still here.
        jobs.removeAll { !$0.isRunning && (!$0.hasProblem || $0.appID == job.appID) }
        jobs.append(job)
        sheet = .job(job.id)
        let previous = lastJob
        job.task = Task {
            await previous?.value
            await run(job)
        }
        lastJob = job.task
    }

    func cancel(_ job: Job) {
        job.task?.cancel()
        jobs.removeAll { $0.id == job.id }
        if sheet == .job(job.id) { sheet = nil }
    }

    /// Goes the same way as before, unless there is a reason to try another one.
    func tryAgain(_ job: Job, by route: Installer.Route? = nil) {
        guard let app = app(job.appID) else { return }
        // Nobody has agreed yet to what has taken its place since then. It may even pose as Signer.
        guard app.added == job.arrival || app.id == successor?.id else { return sheet = .sign(app.id) }
        // What was signed already stays signed.
        start(Job(
            app, name: job.name, signs: needsSigning(app, job), installs: job.installs, route: route ?? job.route
        ))
    }

    private func needsSigning(_ app: LibraryApp, _ job: Job) -> Bool {
        // A new version can have taken the place of the one that was signed.
        guard let signed = app.signed else { return true }
        guard job.signs else { return false }
        // It was, when that happened during this job.
        return signed.certificate != app.certificate || signed.date < job.started
            || !FileManager.default.fileExists(atPath: signedCopy(of: app).path)
    }

    /// For when no prompt came up. The app stays signed, only the way of asking changes.
    func installThroughSafari(_ job: Job) {
        job.note("Trying again through Safari")
        job.route = .safari
        job.installing?.cancel()
    }

    // MARK: - Running

    private func run(_ job: Job) async {
        do {
            try Task.checkCancellation()
            if job.signs { try await sign(job) }
            if job.installs {
                try await install(job)
            } else {
                job.step = .signed
            }
        } catch is CancellationError {
            // Whoever cancels a job also takes it off the list. If it is still there, it was iOS.
            job.step = .failed(.stopped)
        } catch {
            job.step = .failed(Failure(error))
        }
    }

    private func sign(_ job: Job) async throws {
        guard let app = app(job.appID) else { throw CancellationError() }
        guard let entry = certificate(app.certificate) else { throw Failure.noCertificate }
        job.step = .signing(.unpacking, 0)
        job.note("\(app.bundleID) \(app.version), \(app.size.formatted(.byteCount(style: .file)))")

        let background = BackgroundTime(title: "Signing \(app.name)") { job.task?.cancel() }
        defer { background.end() }

        guard let secret = try secrets.secret(for: entry.id) else { throw Failure.keyIsGone }
        let signing = try await SigningJob(
            ipa: original(of: app), changes: app.changes.fitting(entry.profile, app.summary),
            identity: Self.identity(secret, for: entry.profile), profile: entry.profile, additions: additions(for: app),
            signer: Self.itself
        )
        let tweaks = app.additions.active.map(\.name)
        if !tweaks.isEmpty { job.note("With \(tweaks.formatted())") }
        let workspace = workspace
        let result = try await latest { report in
            try await signing.run(in: workspace, progress: report)
        } update: { (step: SigningJob.Progress) in
            job.step = .signing(step.stage, step.fraction)
            background.report(step.fraction, job.text)
        }

        defer { try? FileManager.default.removeItem(at: result.ipa) }
        // Whoever stopped it at the last moment keeps the copy from before.
        try Task.checkCancellation()

        // The settings and tweaks can be others by now, and those must not get lost.
        guard var current = self.app(job.appID) else { throw CancellationError() }
        let output = signedCopy(of: current)
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: result.ipa, to: output)
        let size = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        current.signed = LibraryApp.Signed(
            date: .now, bundleID: result.bundleID, name: result.name, version: result.version, certificate: entry.id,
            expires: entry.expires, size: Int64(size), tweaks: tweaks, tag: result.tag
        )
        save(current)
    }

    @concurrent
    private static func identity(
        _ secret: CertificateSecret, for profile: ProvisioningProfile
    ) async throws -> SigningIdentity { try secret.identity(for: profile) }

    private static func openLink(_ url: URL) async -> Bool {
        await waitUntilInFront()
        guard !Task.isCancelled else { return false }
        return await UIApplication.shared.open(url)
    }

    /// iOS opens links for nobody but the app that is in front. Whoever leaves in the middle of a job gets asked when they
    /// come back.
    static func waitUntilInFront() async {
        guard UIApplication.shared.applicationState != .active else { return }
        for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) { return }
    }

    private func install(_ job: Job) async throws {
        guard let app = app(job.appID) else { throw CancellationError() }
        guard let signed = app.signed else { throw Failure.notSigned }
        job.step = .installing(.preparing)
        await Self.waitUntilInFront()
        try Task.checkCancellation()
        // iOS downloads from us, so we have to keep running when somebody looks at the Home Screen in the meantime.
        let keepAlive = KeepAlive()
        Task {
            guard await !keepAlive.start() else { return }
            job.goesOnInBackground = false
            job.note("Cannot run in the background")
        }
        defer { keepAlive.stop() }
        // As soon as Signer leaves the screen, its next version can take over. Then there is nobody left to download from.
        if releases.isHandedOver { job.goesOnInBackground = false }

        let installer = Installer(
            system: Installer.System(open: Self.openLink), manifestService: Preferences.manifestService
        )
        let item = InstallItem(bundleID: signed.bundleID, name: signed.name, version: signed.version)
        let file = signedCopy(of: app), isItself = replacesItself(signed)
        while true {
            let route = job.route
            let attempt = Task {
                try await latest { report in
                    try await installer.install(file, as: item, tag: signed.tag, by: route) { text in
                        Task { @MainActor in job.note(text) }
                    } report: { report($0) }
                } update: { (step: Installer.Step) in
                    job.step = .installing(step)
                    if step == .installing, isItself { Task { await makeWay(for: job, keepAlive) } }
                }
            }
            job.installing = attempt
            do {
                try await withTaskCancellationHandler { try await attempt.value } onCancel: { attempt.cancel() }
                break
            } catch is CancellationError where job.step == .postponed {
                break
            } catch is CancellationError where !Task.isCancelled && job.route != route {
                continue
            }
        }
        if job.step == .installing(.installed), var app = self.app(job.appID) {
            app.signed?.installed = .now
            save(app)
        }
    }
}

/// Runs `work`, which may report from any thread as often as it likes. Only the newest report gets through to the
/// screen, whenever that has time for it, and none comes after this returns.
func latest<Report: Sendable, Result: Sendable>(
    of work: @escaping @Sendable (@escaping @Sendable (Report) -> Void) async throws -> Result,
    update: (Report) -> Void
) async throws -> Result {
    let (reports, continuation) = AsyncStream.makeStream(of: Report.self, bufferingPolicy: .bufferingNewest(1))
    let task = Task.detached(priority: .userInitiated) {
        defer { continuation.finish() }
        return try await work { continuation.yield($0) }
    }
    return try await withTaskCancellationHandler {
        for await report in reports { update(report) }
        return try await task.value
    } onCancel: {
        task.cancel()
    }
}
