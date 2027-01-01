import Foundation
import Observation
import SignerInstall
import SignerLibrary
import SignerPipeline

/// Signing or installing one app, from the tap on the button until iOS is done with it.
@Observable
final class Job: Identifiable {
    enum Step: Equatable {
        /// Another job comes first.
        case queued
        case signing(SigningJob.Stage, Double)
        case installing(Installer.Step)
        /// iOS has the next version of Signer, and waits for this one to be closed. Others are still at work here.
        case postponed
        /// Signed, and that was all it had to do.
        case signed
        case failed(Failure)
    }

    let id = UUID()
    let started = Date.now
    let appID: UUID
    /// When the IPA came in that it is about. Another one can take its place later.
    let arrival: Date
    let name: String
    let signs: Bool
    let installs: Bool

    var step = Step.queued { didSet { note(oldValue) } }
    /// What happened when, for people who ask for help with a problem.
    private(set) var log: [String] = []
    @ObservationIgnored var task: Task<Void, Never>?
    /// Set to start the install over in another way.
    @ObservationIgnored var installing: Task<Void, any Error>?
    var route: Installer.Route
    /// Whether it goes on when Signer is not in front.
    var goesOnInBackground = true

    init(_ app: LibraryApp, name: String? = nil, signs: Bool, installs: Bool, route: Installer.Route = .link) {
        (appID, arrival) = (app.id, app.added)
        self.name = name ?? app.name
        self.signs = signs
        self.installs = installs
        self.route = route
    }

    var isRunning: Bool {
        switch step {
        case .signed, .failed, .postponed, .installing(.installed), .installing(.unconfirmed): false
        default: true
        }
    }

    /// Whether it ended in a way that somebody has to know about.
    var hasProblem: Bool {
        switch step {
        case .failed, .postponed, .installing(.unconfirmed): true
        default: false
        }
    }

    /// From 0 to 1, or nil when nobody knows how far it is.
    var progress: Double? {
        switch step {
        case let .signing(_, fraction): fraction
        case let .installing(.sending(fraction)): fraction
        default: nil
        }
    }

    var text: String {
        switch step {
        case .queued: "Waiting for another job"
        case .signing(.unpacking, _): "Unpacking"
        case .signing(.signing, _): "Signing"
        case .signing(.checking, _): "Checking the signature"
        case .signing(.packing, _): "Packing"
        case .installing(.preparing): "Getting ready to install"
        case .installing(.waiting): "Tap Install when iOS asks"
        case .installing(.sending): "iOS is downloading the app"
        case .installing(.installing): "iOS is installing the app"
        case .installing(.installed): "Installed"
        case .installing(.unconfirmed): "Couldn't confirm the install"
        case .postponed: "Signer has to be closed"
        case .signed: "Signed"
        case let .failed(failure): failure.title
        }
    }

    func note(_ text: String) {
        log.append("\(Date.now.formatted(.iso8601.time(includingFractionalSeconds: true)))  \(text)")
    }

    private func note(_ old: Step) {
        // Only when it says something new. The fractions in between are noise.
        switch (old, step) {
        case let (.signing(first, _), .signing(second, _)) where first == second: return
        case (.installing(.sending), .installing(.sending)): return
        case let (_, .failed(failure)): note("FAILED: \(failure.title) \(failure.details ?? "")")
        default: note(text)
        }
    }

    var logText: String {
        let device = "Signer \(AppVersion.current.text), \(AppVersion.current.commit), \(DeviceSummary.system)"
        return ([device] + log).joined(separator: "\n")
    }
}
