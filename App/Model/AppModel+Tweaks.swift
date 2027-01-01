import Foundation
import SignerArchive
import SignerLibrary
import SignerPipeline
import SignerTweaks

/// A tweak that was opened from somewhere else, and is waiting for somebody to say which app gets it.
struct TweakOffer: Identifiable {
    let tweak: Tweak
    /// Where it was taken apart.
    let folder: URL

    var id: UUID { tweak.id }
}

extension AppModel {
    // MARK: - Adding

    /// Takes a tweak apart. `file` is a copy of ours, and `name` is what it was called.
    func offer(_ file: URL, named name: String) async throws -> TweakOffer {
        let folder = workspace.appending(path: "Tweaks/\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            return try await TweakOffer(tweak: Self.unpack(file, named: name, into: folder), folder: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    @concurrent
    private static func unpack(_ file: URL, named name: String, into folder: URL) async throws -> Tweak {
        try Tweak(file, named: name, into: folder)
    }

    /// Adds files that somebody picked for an app. One that is no good does not keep the others out.
    func addTweaks(_ urls: [URL], to id: UUID) async {
        arrivingTweaks[id, default: 0] += 1
        defer { arrivingTweaks[id, default: 0] -= 1 }
        for url in urls {
            do {
                let copy = try await IncomingFile.copy(url, into: workspace.appending(path: "Inbox"))
                defer { try? FileManager.default.removeItem(at: copy) }
                guard [.library, .debianPackage].contains(IncomingFile(copy)) else {
                    throw Failure.notATweak(url.lastPathComponent)
                }
                try await give(offer(copy, named: url.lastPathComponent), to: id)
            } catch {
                show(error)
            }
        }
    }

    func give(_ offer: TweakOffer, to id: UUID) throws {
        guard let index = apps.firstIndex(where: { $0.id == id }) else { return }
        try appStore.add(offer.tweak, from: offer.folder, to: &apps[index])
    }

    func withdrawOffers() {
        for offer in tweakOffers { try? FileManager.default.removeItem(at: offer.folder) }
        tweakOffers = []
    }

    // MARK: - Changing

    func change(_ id: UUID, _ change: (inout LibraryApp.Additions) -> Void) {
        guard var app = app(id) else { return }
        change(&app.additions)
        save(app)
    }

    func removeTweak(_ tweak: UUID, from id: UUID) {
        guard let index = apps.firstIndex(where: { $0.id == id }) else { return }
        do {
            try appStore.remove(tweak, from: &apps[index])
        } catch {
            show(error)
        }
    }

    // MARK: - Looking into them

    /// What can be told about the tweaks of an app, by their ID.
    func reports(for app: LibraryApp) async -> [UUID: TweakReport] {
        let folders = app.additions.tweaks.map { appStore.folder(of: $0.id, in: app.id) }
        return await Self.reports(for: app, folders, ipa: original(of: app))
    }

    @concurrent
    private static func reports(for app: LibraryApp, _ folders: [URL], ipa: URL) async -> [UUID: TweakReport] {
        guard !folders.isEmpty else { return [:] }
        let files = (try? IPAArchive.paths(in: ipa)) ?? []
        let all = zip(app.additions.tweaks, folders).map { (tweak: $0, folder: $1) }
        var reports: [UUID: TweakReport] = [:]
        for tweak in app.additions.tweaks {
            // Paused ones are not there to help out.
            let present = all.filter { $0.tweak.id == tweak.id || !app.additions.paused.contains($0.tweak.id) }
            reports[tweak.id] = TweakReport(tweak, among: present, bundleID: app.summary.bundleID, files: files)
        }
        return reports
    }

    // MARK: - Signing

    /// What goes into an app along with its signature.
    func additions(for app: LibraryApp) -> SigningJob.Additions {
        SigningJob.Additions(
            runtime: Bundle.main.bundleURL.appending(path: "Runtime"),
            tweaks: app.additions.active.map { (tweak: $0, folder: appStore.folder(of: $0.id, in: app.id)) },
            hasFixes: app.additions.hasFixes
        )
    }
}
