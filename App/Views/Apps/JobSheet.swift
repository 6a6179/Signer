import SignerCore
import SignerInstall
import SignerLibrary
import SwiftUI

struct JobSheet: View {
    @Environment(AppModel.self) private var model
    let id: Job.ID
    /// A job that has ended leaves the list when this starts to close, and is still on the screen for a moment.
    @State private var last: Job?

    var body: some View {
        let job = model.jobs.first { $0.id == id } ?? last.flatMap { $0.id == id ? $0 : nil }
        ZStack {
            if let job { JobView(job: job) }
        }
        .onAppear { last = job }
    }
}

private struct JobView: View {
    @Environment(AppModel.self) private var model
    let job: Job

    var body: some View {
        SmallSheet(title: job.name, text: job.text, details: details) {
            AppIcon(url: model.app(job.appID).map(model.icon))
        } status: { indicator } buttons: { buttons }
    }

    @ViewBuilder
    private var indicator: some View {
        switch job.step {
        case .installing(.installed), .signed:
            symbol("checkmark.circle.fill", .green)
        case .installing(.unconfirmed):
            symbol("questionmark.circle.fill", .orange)
        case .failed:
            symbol("xmark.octagon.fill", .red)
        case .installing(.waiting):
            symbol("hand.tap", .tint).symbolEffect(.pulse)
        case .postponed:
            symbol("hourglass", .tint)
        default:
            ProgressRing(progress: job.progress)
        }
    }

    /// VoiceOver leaves it out, because the line above says the same in words.
    private func symbol(_ name: String, _ style: some ShapeStyle) -> some View {
        Image(systemName: name).font(.largeTitle).foregroundStyle(style).accessibilityHidden(true)
    }

    /// What the certificate asks for after an install. Nothing, when Signer itself runs with the same kind of it, because
    /// then somebody has been through that.
    private var advice: String? {
        guard let entry = signed.flatMap({ model.certificate($0.signed.certificate) }) else { return nil }
        return switch entry.profile.kind {
        case .development where AppModel.ownProfile?.kind != .development:
            "Needs Developer Mode, in Settings › Privacy & Security."
        case .enterprise where AppModel.ownProfile?.teamID != entry.profile.teamID:
            "Trust “\(entry.name)” first, in Settings › General › VPN & Device Management."
        default: nil
        }
    }

    private static let reasons = "this device may not be in the profile, or the certificate was revoked."

    private var details: String? {
        switch job.step {
        case .installing(.installing) where isSigner: "Signer closes to finish. Open it again in a moment."
        case .installing(.waiting(isLate: true)) where isSigner && job.route == .link:
            "Tapped Install? Go to the Home Screen. No prompt? Use Safari."
        case .installing(.waiting(isLate: true)) where job.route == .link: "No prompt? Use Safari."
        case .installing(.waiting) where job.route == .safari: "In Safari, tap Open, then Install."
        case .installing(.waiting) where isSigner: "Signer closes afterwards to finish."
        case .installing(.sending): isSigner || !job.goesOnInBackground ? "Keep Signer open." : nil
        case .installing(.installed): isSigner ? "Reopen Signer to use it." : advice
        case .installing(.unconfirmed) where isSigner:
            "Still the old version. If its icon is loading, wait a moment. If not, " + Self.reasons
        case .installing(.unconfirmed): "Check the Home Screen. If it's not there, " + Self.reasons
        case .postponed: model.isBusy(besides: job) ? "Wait for the other jobs first." : nil
        case let .failed(failure): failure.details
        default: nil
        }
    }

    /// Installing a new version of this app ends it, so there will be no last step to show.
    private var isSigner: Bool { signed.map { model.replacesItself($0.signed) } ?? false }

    /// The app with its signed copy. An update may have taken the place of both since the job ended.
    private var signed: (app: LibraryApp, signed: LibraryApp.Signed)? {
        model.app(job.appID).flatMap { app in app.signed.map { (app, $0) } }
    }

    @ViewBuilder
    private var buttons: some View {
        switch job.step {
        case .installing(.installed):
            if let signed, !isSigner {
                MainButton(title: "Open") {
                    model.sheet = nil
                    model.launch(signed.app)
                }
            }
            Button("Done") { model.sheet = nil }.padding(.vertical, 8)
        case .signed:
            if let signed, model.canInstall(signed.signed) {
                MainButton(title: "Install") { model.install(signed.app) }
            }
            Button("Done") { model.sheet = nil }.padding(.vertical, 8)
        case .installing(.unconfirmed), .failed:
            if job.step == .failed(.linkRefused), job.route == .link {
                MainButton(title: "Use Safari") { model.tryAgain(job, by: .safari) }
            } else if case let .failed(failure) = job.step, failure.needsOtherChoices, job.appID != model.successor?.id {
                MainButton(title: "Change and Sign Again") { model.sheet = .sign(job.appID) }
            } else {
                MainButton(title: "Try Again") { model.tryAgain(job) }
            }
            HStack(spacing: 32) {
                if isSigner, let signed { ShareLink("Share IPA", item: model.signedCopy(of: signed.app)) }
                ShareLink("Share Log", item: job.logText)
                Button("Close") { model.sheet = nil }
            }
            .labelStyle(.titleOnly)
            .padding(.vertical, 8)
        case .installing(.waiting(isLate: true)) where job.route == .link:
            MainButton(title: "Use Safari") { model.installThroughSafari(job) }
            Button("Cancel", role: .cancel) { model.cancel(job) }.padding(.vertical, 8)
        case .installing(.waiting):
            HStack(spacing: 32) {
                if job.route == .link { Button("Use Safari") { model.installThroughSafari(job) } }
                Button("Cancel", role: .cancel) { model.cancel(job) }
            }
            .padding(.vertical, 8)
        case .installing(.sending) where isSigner:
            Button("Cancel", role: .cancel) { model.cancel(job) }.padding(.vertical, 8)
        case .installing(.installing) where isSigner:
            // Gets pressed by itself the first time. Whoever comes back too early needs it again.
            MainButton(title: "Close Signer") { InstalledApps.goHome() }
        case .postponed:
            MainButton(title: "Close Signer") { InstalledApps.goHome() }
            Button("Not Now") { model.sheet = nil }.padding(.vertical, 8)
        default:
            MainButton(title: "Continue in Background") { model.sheet = nil }
            Button("Cancel", role: .cancel) { model.cancel(job) }.padding(.vertical, 8)
        }
    }
}

/// The running job in one line.
struct JobBar: View {
    @Environment(AppModel.self) private var model
    let job: Job

    var body: some View {
        Button { model.sheet = .job(job.id) } label: {
            HStack(spacing: 10) {
                AppIcon(url: model.app(job.appID).map(model.icon), size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(job.name).font(.subheadline.weight(.semibold))
                    Text(job.text).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if job.isRunning {
                    ProgressRing(progress: job.progress)
                } else if case .failed = job.step {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                } else if job.step == .installing(.unconfirmed) {
                    Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
                } else if job.step == .postponed {
                    Image(systemName: "hourglass").foregroundStyle(.tint)
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            .padding(.horizontal, 14)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
