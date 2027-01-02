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
        public var progress: @Sendable (_ bundleID: String) async -> InstallProgress?
        public var isInstalled: @Sendable (_ tag: String) async -> Bool
        public var checkManifest: @Sendable (InstallLink) async throws(Manifest.Problem) -> Void

        public init(
            open: @escaping @Sendable (URL) async -> Bool,
            record: @escaping @Sendable (String) async -> InstalledApps.Record? = Self.record,
            progress: @escaping @Sendable (String) async -> InstallProgress? = Self.progress(),
            isInstalled: @escaping @Sendable (String) async -> Bool = Self.isInstalled,
            checkManifest: @escaping @Sendable (InstallLink) async throws(Manifest.Problem) -> Void = Self.checkManifest
        ) {
            self.open = open
            self.record = record
            self.progress = progress
            self.isInstalled = isInstalled
            self.checkManifest = checkManifest
        }

        /// These wait for another process, so they stay off the main thread.
        @concurrent public static func record(_ bundleID: String) async -> InstalledApps.Record? {
            InstalledApps.record(of: bundleID)
        }

        /// For one install.
        public static func progress() -> @Sendable (String) async -> InstallProgress? {
            let watch = InstallWatch()
            return { @concurrent bundleID in watch.look(at: bundleID) }
        }

        @concurrent public static func isInstalled(_ tag: String) async -> Bool { InstalledApps.contains(tag: tag) }

        @concurrent public static func checkManifest(_ link: InstallLink) async throws(Manifest.Problem) {
            try await Manifest.check(link)
        }
    }

    struct Patience: Sendable {
        var untilLate: Duration = .seconds(60)
        var forAnAnswer: Duration = .seconds(600)
        /// Between two pieces of the app that iOS downloads.
        var forMore: Duration = .seconds(120)
        /// From when iOS has everything, or has last said something, until nobody believes in it any more. It checks every
        /// single file, which takes a while.
        var forTheRest: Duration = .seconds(45)
        /// From when iOS has ended the install without saying that it went well. The app can still turn up.
        var forASurprise: Duration = .seconds(5)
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
        case look(Look)
        /// Comes as regularly, whether iOS answers or not.
        case tick
    }

    /// What iOS says about the app at one moment.
    struct Look: Sendable, Equatable {
        /// Where it is. On a device, iOS only says that about Signer itself.
        var path: String?
        var progress: InstallProgress?
        /// Nil when this copy was there before, because then that says nothing.
        var hasTag: Bool?

        var text: String {
            let state = switch progress {
            case nil: "no progress"
            case let .running(fraction): "at \(Int(fraction * 10) * 10) %"
            case let .over(fraction): "ended at \(Int(fraction * 100)) %"
            }
            return "iOS: \(state), " + (hasTag.map { $0 ? "this copy is there" : "this copy isn't there" } ?? "tag unknown")
        }
    }

    /// Returns after the last step, which is `installed` or `unconfirmed`. Cancelling it stops the server, and with it
    /// a download that is still running.
    public func install(
        _ file: URL, as item: InstallItem, tag: String? = nil, by route: Route,
        note: @escaping @Sendable (String) -> Void = { _ in }, report: @escaping @Sendable (Step) -> Void
    ) async throws {
        report(.preparing)
        let server: LoopbackServer
        do {
            server = try await LoopbackServer(serving: file)
        } catch {
            throw Problem.cannotServe(String(describing: error))
        }
        do {
            try await install(from: server, item, tag, route, note, report)
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }

    private func install(
        from server: LoopbackServer, _ item: InstallItem, _ tag: String?, _ route: Route,
        _ note: @escaping @Sendable (String) -> Void, _ report: @escaping @Sendable (Step) -> Void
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

        // The same copy can be installed twice. Then it has been there all the time.
        var tag = tag
        if let known = tag, await system.isInstalled(known) { tag = nil }
        let before = await system.record(item.bundleID)?.path
        let isOpen = await system.open(route == .link ? link.installURL : server.pageURL)
        try Task.checkCancellation()
        guard isOpen else { throw Problem.linkRefused }
        report(.waiting(isLate: false))

        // Two things say how it goes, the server and iOS. They come together here, one after the other.
        let (signals, continuation) = AsyncStream.makeStream(of: Signal.self)
        let watching = Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { for await event in server.events { continuation.yield(.server(event)) } }
                group.addTask { [tag] in
                    while await (try? Task.sleep(for: patience.betweenLooks)) != nil {
                        let record = await system.record(item.bundleID), progress = await system.progress(item.bundleID)
                        var look = Look(path: record?.isInstalled == false ? nil : record?.path, progress: progress)
                        if let tag { look.hasTag = await system.isInstalled(tag) }
                        continuation.yield(.look(look))
                    }
                }
                group.addTask {
                    while await (try? Task.sleep(for: patience.betweenLooks)) != nil { continuation.yield(.tick) }
                }
            }
        }
        defer { watching.cancel() }
        try await follow(signals, since: before, note, report)
    }

    /// Two things say that an install went well. iOS sets its progress to the end, and to the start when it did not. And it
    /// knows the tag of the new copy. The rest of this is for when neither comes, so that nobody waits forever.
    private func follow(
        _ signals: AsyncStream<Signal>, since before: String?, _ note: @Sendable (String) -> Void,
        _ report: @Sendable (Step) -> Void
    ) async throws {
        // Everything is counted in ticks. While Signer is suspended there are none, and the time does not count.
        var waited = Duration.zero
        var hasAsked = false, isSent = false, isLate = false, limit = patience.forTheRest
        var last = Look(), hasStarted = false, good = 0

        for await signal in signals {
            switch signal {
            case let .server(.failed(reason)):
                throw Problem.cannotServe(reason)
            case .server(.requested(method: "GET", _)):
                if !hasAsked { report(.sending(0)) }
                hasAsked = true
                waited = .zero
            case let .server(.sent(bytes, total)):
                guard !isSent else { continue }
                waited = .zero
                if bytes < total {
                    report(.sending(Double(bytes) / Double(total)))
                } else {
                    isSent = true
                    limit = patience.forTheRest + .seconds(total / patience.bytesPerSecond)
                    report(.installing)
                }
            case .server:
                continue
            case let .look(look):
                if look != last {
                    if look.text != last.text { note(look.text) }
                    if look.progress != last.progress { waited = isSent ? .zero : waited }
                    last = look
                }
                // One that ended before this began was another install.
                if case .running = look.progress { hasStarted = true }
                guard isSent else { continue }
                let isNew = look.path != nil && look.path != before && !look.isBusy
                let isGood = look.hasTag == true || isNew || (hasStarted && look.progress?.isComplete == true)
                good = isGood ? good + 1 : 0
                // Twice, because iOS changes several things one after the other.
                if good == 2 { return report(.installed) }
            case .tick:
                waited += patience.betweenLooks
                if isSent {
                    var limit = limit
                    if hasStarted, case .over = last.progress { limit = min(limit, patience.forASurprise) }
                    if waited > limit, good == 0 { return report(.unconfirmed) }
                } else if hasAsked {
                    if waited > patience.forMore { return report(.unconfirmed) }
                } else if waited > patience.forAnAnswer {
                    throw Problem.noAnswer
                } else if !isLate, waited > patience.untilLate {
                    isLate = true
                    report(.waiting(isLate: true))
                }
            }
        }
        throw CancellationError()
    }
}

private extension Installer.Look {
    var isBusy: Bool { if case let .running(fraction) = progress { fraction > 0 && fraction < 1 } else { false } }
}
