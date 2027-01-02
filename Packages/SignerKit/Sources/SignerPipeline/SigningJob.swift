import Foundation
import SignerArchive
import SignerCore
import SignerStrings
import SignerTweaks

/// Everything from an IPA to a signed IPA.
public struct SigningJob: Sendable {
    public enum Stage: Int, Sendable, CaseIterable, Comparable {
        case unpacking
        case signing
        case checking
        case packing

        public static func < (first: Stage, second: Stage) -> Bool { first.rawValue < second.rawValue }

        /// How much of the time it takes, roughly.
        var share: Double {
            switch self {
            case .unpacking: 0.35
            case .signing: 0.35
            case .checking: 0.1
            case .packing: 0.2
            }
        }
    }

    public struct Progress: Sendable, Equatable {
        public var stage: Stage
        /// Of the whole job, from 0 to 1.
        public var fraction: Double
    }

    public enum Problem: Error, Equatable {
        /// The profile is for another app. It names the one it is for.
        case profileDoesNotCover(bundleID: String, pattern: String)
        case certificateNotInProfile
        case certificateExpired(Date)
        case profileExpired(Date)
        case cannotRun(AppBundle.Obstacle)
        /// A part of it would be Signer to the keychain, without taking its place.
        case posesAsSigner(bundleID: String)
        /// Our own check found something wrong with the result. This is a mistake in Signer.
        case badResult([String])
    }

    /// What gets put into the app.
    public struct Additions: Sendable {
        /// The folder with the libraries of ours that go into apps.
        public var runtime: URL
        /// Each with the folder it was taken apart in.
        public var tweaks: [(tweak: Tweak, folder: URL)]
        /// Whether to help the app over what its new signature does not allow.
        public var hasFixes: Bool

        public init(runtime: URL, tweaks: [(tweak: Tweak, folder: URL)] = [], hasFixes: Bool = true) {
            self.runtime = runtime
            self.tweaks = tweaks
            self.hasFixes = hasFixes
        }
    }

    public struct Result: Sendable {
        public var ipa: URL
        public var bundleID: String
        public var name: String
        public var version: String
        /// What each program may do now, by its path in the app.
        public var plans: [String: EntitlementPlan]
        /// What this copy can be told by from others, once it is installed.
        public var tag: String
    }

    public var ipa: URL
    public var changes: AppChanges
    public var identity: SigningIdentity
    public var profile: ProvisioningProfile
    public var additions: Additions?
    /// The app that does this, if it is one and lies on the same device. Nothing it signs gets at what it has in the
    /// keychain, except for a new version of itself.
    public var signer: InstalledCopy?
    /// How much space there is. Nil when it has to look.
    var free: Int64?

    public init(
        ipa: URL, changes: AppChanges = AppChanges(), identity: SigningIdentity, profile: ProvisioningProfile,
        additions: Additions? = nil, signer: InstalledCopy? = nil
    ) {
        self.ipa = ipa
        self.changes = changes
        self.identity = identity
        self.profile = profile
        self.additions = additions
        self.signer = signer
    }

    /// What can be known to go wrong before there is any work done.
    public static func check(
        identity: SigningIdentity, profile: ProvisioningProfile, bundleIDs: [String], at date: Date = .now
    ) throws(Problem) {
        guard profile.certificates.contains(identity.certificate.encoded) else { throw .certificateNotInProfile }
        guard date < identity.certificate.expires else { throw .certificateExpired(identity.certificate.expires) }
        guard date < profile.expires else { throw .profileExpired(profile.expires) }
        for bundleID in bundleIDs where !profile.signs(bundleID) {
            throw .profileDoesNotCover(bundleID: bundleID, pattern: profile.bundleIDPattern)
        }
    }

    /// Works in a folder of its own in `workspace`, and leaves nothing there but the result. `progress` is called from
    /// any thread.
    public func run(in workspace: URL, progress: @escaping @Sendable (Progress) -> Void = { _ in }) async throws -> Result {
        let job = workspace.appending(path: "job-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = job.appending(path: "app"), tweaks = job.appending(path: "tweaks")
        for folder in [folder, tweaks] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: job) }

        // Somebody can remove a tweak while this runs. It still goes in, because it was there when all of this started.
        // These copies share their contents with the originals and take no space.
        var additions = additions
        for (index, (_, original)) in (additions?.tweaks ?? []).enumerated() {
            let copy = tweaks.appending(path: "\(index)")
            try FileManager.default.copyItem(at: original, to: copy)
            additions?.tweaks[index].folder = copy
        }

        func report(_ stage: Stage) -> @Sendable (Double) -> Void {
            let before = Stage.allCases.filter { $0 < stage }.reduce(0) { $0 + $1.share }
            return { fraction in progress(Progress(stage: stage, fraction: min(1, before + fraction * stage.share))) }
        }

        let unpacked = try await IPAArchive.unpack(
            ipa, into: folder, toPackAgain: true, free: free, progress: report(.unpacking)
        )
        let original = try AppBundle(folder: unpacked)
        if let obstacle = original.main.obstacle { throw Problem.cannotRun(obstacle) }
        let tag = AppChanges.newTag()
        var app = try changes.apply(to: original, tag: tag)
        let programs = app.parts.filter(\.isProgram)
        try Self.check(identity: identity, profile: profile, bundleIDs: programs.map(\.bundleID))

        var plans: [String: EntitlementPlan] = [:]
        for part in programs {
            plans[part.path] = EntitlementPlan(
                requested: part.entitlements, profile: profile, bundleID: part.bundleID, mainBundleID: app.main.bundleID,
                signer: signer
            )
        }
        // Every program is in the group that is named after its identifier, whatever its entitlements say. With a profile
        // for one app that can be Signer's, no matter what the program calls itself.
        let isReplacement = signer?.isReplaced(by: app.main.bundleID, with: profile) == true
        for part in programs where signer?.isImitated(by: part.bundleID) == true {
            throw Problem.posesAsSigner(bundleID: part.bundleID)
        }
        // Extensions of the next version of Signer are Signer's own, and such a profile has nothing else to call them.
        for part in programs where !(isReplacement && (part.path.isEmpty || profile.isForOneApp)) {
            guard let identifier = plans[part.path]?.identifier,
                  signer?.ownGroups.contains(identifier) == true else { continue }
            throw Problem.posesAsSigner(bundleID: part.bundleID)
        }
        let edits = try Self.add(additions, to: &app, plans)
        try await BundleSigner(signer: CodeSigner(identity: identity), profile: profile).sign(
            app, entitlements: plans.mapValues(\.granted), edits: edits, progress: report(.signing)
        )

        let checking = report(.checking)
        checking(0)
        let problems = try await BundleCheck.problems(in: unpacked, profile: profile, signer: signer)
        guard problems.isEmpty else { throw Problem.badResult(problems) }
        checking(1)

        let output = workspace.appending(path: "signed-\(UUID().uuidString).ipa")
        do {
            try await IPAArchive.pack(unpacked, into: output, progress: report(.packing))
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        let versions = ["CFBundleShortVersionString", "CFBundleVersion"].compactMap { app.main.info[$0]?.stringValue }
        return Result(
            ipa: output, bundleID: app.main.bundleID, name: app.main.name,
            version: (versions.first ?? "1").cut(to: 300), plans: plans, tag: tag
        )
    }

    /// Puts tweaks and fixes into the unpacked app. Gives back the changes to its load commands that go with them.
    private static func add(
        _ additions: Additions?, to app: inout AppBundle, _ plans: [String: EntitlementPlan]
    ) throws -> [String: BundleSigner.Edit] {
        guard let additions else { return [:] }
        let edits = try TweakInjector(runtime: additions.runtime).add(
            additions.tweaks, fixing: additions.hasFixes ? plans : [:], to: app
        )
        // There are more files to sign now.
        if !edits.isEmpty { app = try AppBundle(folder: app.folder) }
        return edits
    }
}
