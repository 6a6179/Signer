import Foundation

/// Takes a signed app all the way onto the device, and says how far it is.
public struct Installer: Sendable {
    public enum Step: Sendable, Equatable {
        /// Starting the server, and making sure that the manifest service does its part.
        case preparing
        /// iOS has the link and asks whether to install the app. It never says that somebody declined, so all there is
        /// to notice is that nothing happens: `isLate` is true when that has taken suspiciously long.
        case waiting(isLate: Bool)
        /// iOS is downloading the app from us. From 0 to 1.
        case sending(Double)
        /// iOS has all of it and is busy.
        case installing
        case installed
        /// iOS never said what became of it.
        case unconfirmed
    }

    public enum Problem: Error, Equatable {
        case cannotServe(String)
        case unusableManifestService
        case manifest(Manifest.Problem)
        /// iOS did not even open the link.
        case linkRefused
        /// Nobody accepted the install for a very long time.
        case noAnswer
    }

    public enum Route: Sendable {
        /// Straight from here.
        case link
        /// Through a page in Safari, for when iOS ignores the link.
        case safari
    }

    /// What has to be asked of iOS and of the network. Tests answer in their place.
    public struct System: Sendable {
        public var open: @Sendable (URL) async -> Bool
        public var record: @Sendable (_ bundleID: String) async -> InstalledApps.Record?
        public var progress: @Sendable (_ bundleID: String) async -> Double?
        public var checkManifest: @Sendable (InstallLink) async throws(Manifest.Problem) -> Void

        public init(
            open: @escaping @Sendable (URL) async -> Bool,
            record: @escaping @Sendable (String) async -> InstalledApps.Record? = Self.record,
            progress: @escaping @Sendable (String) async -> Double? = Self.progress,
            checkManifest: @escaping @Sendable (InstallLink) async throws(Manifest.Problem) -> Void = Self.checkManifest
        ) {
            self.open = open
            self.record = record
            self.progress = progress
            self.checkManifest = checkManifest
        }

        /// These wait for another process, so they stay off the main thread.
        @concurrent public static func record(_ bundleID: String) async -> InstalledApps.Record? {
            InstalledApps.record(of: bundleID)
        }

        @concurrent public static func progress(_ bundleID: String) async -> Double? {
            InstalledApps.installProgress(of: bundleID)
        }

        @concurrent public static func checkManifest(_ link: InstallLink) async throws(Manifest.Problem) {
            try await Manifest.check(link)
        }
    }

    struct Patience: Sendable {
        var untilLate: Duration = .seconds(60)
        var forAnAnswer: Duration = .seconds(600)
        /// Between two pieces of the app that iOS downloads.
        var forMore: Duration = .seconds(120)
        /// From when iOS has everything until it is done with it. It checks every single file, which takes a while.
        var forTheRest: Duration = .seconds(90)
        var bytesPerSecond: Int64 = 20 << 20
        var betweenLooks: Duration = .milliseconds(500)
    }

    private let system: System
    private let manifestService: URL
    private let patience: Patience

    public init(system: System, manifestService: URL = InstallLink.defaultManifestService) {
        self.init(system: system, manifestService: manifestService, patience: Patience())
    }

    init(system: System, manifestService: URL = InstallLink.defaultManifestService, patience: Patience) {
        self.system = system
        self.manifestService = manifestService
        self.patience = patience
    }

    private enum Signal: Sendable {
        case server(LoopbackServer.Event)
        case look(InstalledApps.Record?, progress: Double?)
    }

    /// Returns after the last step, which is `installed` or `unconfirmed`. Cancelling it stops the server, and with it
    /// a download that is still running.
    public func install(
        _ file: URL, as item: InstallItem, by route: Route, report: @escaping @Sendable (Step) -> Void
    ) async throws {
        report(.preparing)
        let server: LoopbackServer
        do {
            server = try await LoopbackServer(serving: file)
        } catch {
            throw Problem.cannotServe(String(describing: error))
        }
        do {
            try await install(from: server, item, route, report)
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }

    private func install(
        from server: LoopbackServer, _ item: InstallItem, _ route: Route, _ report: @escaping @Sendable (Step) -> Void
    ) async throws {
        guard let link = try? InstallLink(item: item, ipaURL: server.ipaURL, manifestService: manifestService) else {
            throw Problem.unusableManifestService
        }
        await server.setPage(for: link)
        do {
            try await system.checkManifest(link)
        } catch {
            throw Problem.manifest(error)
        }
        try Task.checkCancellation()

        let before = await system.record(item.bundleID)
        let isOpen = await system.open(route == .link ? link.installURL : server.pageURL)
        try Task.checkCancellation()
        guard isOpen else { throw Problem.linkRefused }
        report(.waiting(isLate: false))

        // Two things say how it goes, the server and iOS. They come together here, one after the other.
        let (signals, continuation) = AsyncStream.makeStream(of: Signal.self)
        let watching = Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { for await event in server.events { continuation.yield(.server(event)) } }
                group.addTask {
                    while await (try? Task.sleep(for: patience.betweenLooks)) != nil {
                        await continuation.yield(.look(
                            system.record(item.bundleID), progress: system.progress(item.bundleID)
                        ))
                    }
                }
            }
        }
        defer { watching.cancel() }
        try await follow(signals, since: before, report)
    }

    private func follow(
        _ signals: AsyncStream<Signal>, since before: InstalledApps.Record?, _ report: @Sendable (Step) -> Void
    ) async throws {
        let clock = ContinuousClock()
        let start = clock.now
        var lastPiece: ContinuousClock.Instant?
        var end: (sent: ContinuousClock.Instant, limit: Duration)?
        var isLate = false

        for await signal in signals {
            switch signal {
            case let .server(.failed(reason)):
                throw Problem.cannotServe(reason)
            case .server(.requested(method: "GET", _)):
                if lastPiece == nil { report(.sending(0)) }
                lastPiece = clock.now
            case let .server(.sent(bytes, total)):
                lastPiece = clock.now
                guard end == nil else { continue }
                if bytes < total {
                    report(.sending(Double(bytes) / Double(total)))
                } else {
                    end = (clock.now, patience.forTheRest + .seconds(total / patience.bytesPerSecond))
                    report(.installing)
                }
            case .server:
                continue
            case let .look(record, progress):
                // Every copy of an app gets a new folder. While iOS is busy the new one may be there already.
                let isNew = record?.path != nil && record?.path != before?.path && record?.isInstalled != false
                if let end {
                    if isNew, progress == nil || progress == 1 { return report(.installed) }
                    if clock.now - end.sent > end.limit { return report(.unconfirmed) }
                } else if let lastPiece {
                    if clock.now - lastPiece > patience.forMore { return report(.unconfirmed) }
                } else if clock.now - start > patience.forAnAnswer {
                    throw Problem.noAnswer
                } else if !isLate, clock.now - start > patience.untilLate {
                    isLate = true
                    report(.waiting(isLate: true))
                }
            }
        }
        throw CancellationError()
    }
}
