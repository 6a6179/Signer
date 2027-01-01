import Foundation
import Observation
import SignerArchive
import SignerCore
import SignerInstall
import UIKit

/// Installs an app that is already signed with as little as it takes, and writes down everything that happens.
///
/// This is for finding out why an install does not work somewhere: whether iOS takes an app that a public manifest
/// service describes and this device serves, whether the link has to be opened from Safari, and what iOS's private
/// progress calls still say. It has the server, the link and the manifest in common with what happens after signing. Who
/// waits for what and for how long is up to `Installer` there, and up to the person who looks at it here.
@Observable
final class InstallTest {
    enum Route: String {
        case link = "install link"
        case safari = "Safari"
    }

    struct Subject: Sendable {
        var info: IPAInfo
        var profile: ProvisioningProfile?
        var file: URL
    }

    struct Line: Identifiable, Sendable {
        let id: Int
        let time: Date
        let text: String
    }

    private(set) var subject: Subject?
    private(set) var problem: String?
    private(set) var isReading = false
    private(set) var lines: [Line] = []
    private(set) var running: Route?
    /// How much of the app iOS has downloaded, from 0 to 1. Nil before it asks for it.
    private(set) var sent: Double?

    private let keepAlive = KeepAlive()
    private var job: Task<Void, Never>?
    private var loggedTenths = 0

    // MARK: - Choosing an app

    func choose(_ url: URL) async {
        isReading = true
        problem = nil
        defer { isReading = false }
        do {
            subject = try await Self.read(url)
        } catch {
            subject = nil
            problem = Self.describe(error)
        }
    }

    /// Copies the file first, because access to it ends when the person leaves the picker behind.
    @concurrent
    private static func read(_ url: URL) async throws -> Subject {
        let opened = url.startAccessingSecurityScopedResource()
        defer {
            if opened {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let folder = URL.temporaryDirectory.appending(path: "install-test", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: "app.ipa")

        // Coordinating is what makes iCloud Drive and other providers download the file.
        var coordination: NSError?
        var copying: Result<Void, any Error> = .success(())
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordination) { source in
            copying = Result { try FileManager.default.copyItem(at: source, to: copy) }
        }
        if let coordination {
            throw coordination
        }
        try copying.get()

        let info = try IPAInfo(contentsOf: copy)
        let profile = info.profile.flatMap { try? ProvisioningProfile(file: $0) }
        return Subject(info: info, profile: profile, file: copy)
    }

    // MARK: - Installing

    func start(_ route: Route) {
        guard let subject, running == nil else { return }
        running = route
        sent = nil
        loggedTenths = 0
        job = Task {
            await install(subject, by: route)
            running = nil
        }
    }

    func stop() {
        guard running != nil else { return }
        log("Stopped by hand")
        job?.cancel()
    }

    private func install(_ subject: Subject, by route: Route) async {
        let info = subject.info
        log("———  \(route == .link ? "Install link" : "Through Safari")  ———")
        log("Signer \(AppVersion.current.text), \(AppVersion.current.commit)")
        log(DeviceSummary.system)
        await log("Network: \(DeviceSummary.network())")
        log("App: \(info.bundleID) \(info.version), \(info.fileSize.formatted(.byteCount(style: .file)))")
        log("Profile: \(Self.describe(subject.profile, for: info.bundleID))")

        do {
            let server = try await LoopbackServer(serving: subject.file)
            defer { Task { await server.stop() } }
            let item = InstallItem(bundleID: info.bundleID, name: info.name, version: info.version)
            let link = try InstallLink(item: item, ipaURL: server.ipaURL)
            await server.setPage(for: link)

            let clock = ContinuousClock()
            let before = clock.now
            try await Manifest.check(link)
            log("Manifest service is fine (\((clock.now - before).formatted(.units(allowed: [.milliseconds]))))")

            await log("Playing silence: \(keepAlive.start() ? "yes" : "NO, stay in the app")")
            defer { keepAlive.stop() }

            let earlier = await Self.status(of: info.bundleID)
            log("Before: \(Self.describe(earlier.record))")
            let opened = await UIApplication.shared.open(route == .link ? link.installURL : server.pageURL)
            log(opened ? "iOS took the link" : "iOS would NOT open the link")

            await withTaskGroup(of: Void.self) { group in
                group.addTask { for await event in server.events {
                    await self.note(event)
                } }
                group.addTask { await self.watch(info.bundleID, since: earlier) }
                await group.next()
                group.cancelAll()
            }
        } catch {
            log("FAILED: \(Self.describe(error))")
        }
    }

    private func note(_ event: LoopbackServer.Event) {
        switch event {
        case .openedPage:
            log("Safari opened the page")
        case let .requested(method, range):
            log("iOS asks for the app: \(method)\(range.map { ", \($0)" } ?? "")")
        case let .sent(bytes, total):
            let fraction = Double(bytes) / Double(total)
            sent = fraction
            let tenths = Int(fraction * 10)
            if tenths > loggedTenths {
                loggedTenths = tenths
                log("Sent \(tenths * 10) %")
            }
        case let .failed(reason):
            log("The server stopped: \(reason)")
        }
    }

    private struct Status: Sendable, Equatable {
        var progress: Double?
        var record: InstalledApps.Record?
    }

    /// Off the main thread, because these calls wait for another process.
    @concurrent
    private static func status(of bundleID: String) async -> Status {
        Status(
            progress: InstalledApps.installProgress(of: bundleID),
            record: InstalledApps.record(of: bundleID),
        )
    }

    /// Writes down every change in what iOS says about the app, until a new copy of it is installed.
    private func watch(_ bundleID: String, since earlier: Status) async {
        var last = earlier
        let deadline = ContinuousClock.now + .seconds(600)
        while ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(300))
            let now = await Self.status(of: bundleID)
            if now.progress.map({ Int($0 * 20) }) != last.progress.map({ Int($0 * 20) }) {
                log(
                    "iOS progress: \(now.progress.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "none")",
                )
            }
            if now.record != last.record {
                log("Now: \(Self.describe(now.record))")
            }
            last = now
            let isNewCopy = now.record?.path != nil && now.record?.path != earlier.record?.path
            if isNewCopy, now.record?.isInstalled != false, now.progress == nil || now.progress == 1 {
                log("INSTALLED: iOS lists a new copy")
                return
            }
        }
    }

    /// Whether Signer is in front says when the install prompt came up and when it was answered.
    func sceneChanged(to description: String) {
        guard running != nil else { return }
        log("Signer is now \(description)")
    }

    // MARK: - The log

    var logText: String {
        lines
            .map {
                "\($0.time.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3))))  \($0.text)"
            }
            .joined(separator: "\n")
    }

    func clear() {
        lines = []
    }

    private func log(_ text: String) {
        lines.append(Line(id: (lines.last?.id ?? 0) + 1, time: .now, text: text))
    }

    private static func describe(_ record: InstalledApps.Record?) -> String {
        guard let record else { return "iOS says nothing about the app" }
        let parts = [
            record.isInstalled.map { $0 ? "installed" : "not installed" },
            record.version.map { "version \($0)" },
            record.build.map { "build \($0)" },
            record.path.map { "folder \($0.split(separator: "/").dropLast().last?.prefix(8) ?? "?")" },
            record.registered.map { "since \($0.formatted(date: .omitted, time: .standard))" },
        ]
        return parts.compactMap(\.self).joined(separator: ", ")
    }

    static func describe(_ profile: ProvisioningProfile?, for bundleID: String) -> String {
        guard let profile else { return "none, so iOS will refuse this app" }
        let kind = switch profile.kind {
        case .development: "development"
        case .adHoc: "ad hoc"
        case .enterprise: "enterprise"
        case .appStore: "App Store only, so iOS will refuse this app"
        }
        let scope = profile.isWildcard ? "any app ID" : "one app ID"
        let covered = profile.covers(bundleID) ? "" : ", does NOT cover \(bundleID)"
        let expiry = profile.expires < .now ? "EXPIRED" : "expires"
        let date = profile.expires.formatted(date: .abbreviated, time: .omitted)
        return "\(kind), \(scope)\(covered), \(expiry) \(date)"
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case IPAInfo.Problem.unreadable: "That file isn't an IPA, or it's damaged."
        case IPAInfo.Problem.noApp: "There's no app in that file."
        case let IPAInfo.Problem.incomplete(what): "The app in that file is missing its \(what)."
        case let Manifest.Problem.unreachable(code): "The manifest service can't be reached (\(code.rawValue))."
        case let Manifest.Problem.refused(status): "The manifest service answered with error \(status)."
        case let Manifest.Problem.wrongContents(what): "The manifest service sent something wrong: \(what)."
        case let LoopbackServer.ServerError.cannotListen(reason): "The local server didn't start: \(reason)"
        default: error.localizedDescription
        }
    }
}
