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
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { last = job }
    }
}

private struct JobView: View {
    @Environment(AppModel.self) private var model
    let job: Job

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                AppIcon(url: model.app(job.appID).map(model.icon), size: 88)
                VStack(spacing: 6) {
                    Text(job.name).font(.title2.bold())
                    Text(job.text).foregroundStyle(.secondary)
                        .contentTransition(.opacity).animation(.default, value: job.text)
                }
                indicator.frame(minHeight: 32)
                if let details {
                    Text(details).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
            .padding(.top, 32)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .bottomBar { buttons }
        .accessibilityAction(.escape) { model.sheet = nil }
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
            if let progress = job.progress {
                ProgressView(value: progress).frame(maxWidth: 260)
            } else {
                ProgressView().controlSize(.large)
            }
        }
    }

    /// VoiceOver leaves it out, because the line above says the same in words.
    private func symbol(_ name: String, _ style: some ShapeStyle) -> some View {
        Image(systemName: name).font(.largeTitle).foregroundStyle(style).accessibilityHidden(true)
    }

    /// What the certificate asks for after an install.
    private var advice: String {
        let entry = signed.flatMap { model.certificate($0.signed.certificate) }
        return switch entry?.profile.kind {
        case .development:
            "If iOS asks for Developer Mode, turn it on in Settings, under Privacy & Security."
        case .enterprise:
            "Before you open it the first time, trust “\(entry?.name ?? "the developer")” in Settings, under General, VPN & Device Management."
        default: "Stay online when you open it the first time, because iOS checks the certificate."
        }
    }

    private var details: String? {
        switch job.step {
        case .installing(.installing) where isSigner:
            "It replaces Signer as soon as this one is closed. Open it again in a moment."
        case .installing(.waiting(isLate: true)) where isSigner && job.route == .link:
            "Nothing happened so far. If you tapped Install, go to the Home Screen. If no prompt came up, try Safari."
        case .installing(.waiting(isLate: true)) where job.route == .link:
            "Nothing happened so far. If no prompt came up, try Safari. If you tapped Cancel, you can stop here."
        case .installing(.waiting) where job.route == .safari: "In Safari, tap Open, and then Install."
        case .installing(.waiting) where isSigner:
            "After that, Signer has to close, because iOS can't replace it while it's open."
        case .installing(.waiting): "The prompt can take a few seconds."
        case .installing(.sending) where isSigner: "Stay in Signer until iOS has all of it."
        case .installing(.sending):
            job.goesOnInBackground ? "You can leave Signer. The download goes on." : "Stay in Signer until iOS has all of it."
        case .installing(.installed) where isSigner: "Close Signer and open it again."
        case .installing(.installed): advice
        case .installing(.unconfirmed) where isSigner:
            "This is still the old version. If its icon on the Home Screen is loading, wait a moment. If not, this device may "
                + "be missing from the profile, or the certificate was revoked."
        case .installing(.unconfirmed):
            "iOS doesn't always say how an install ended. Look at the Home Screen. If the app isn't there, this device may "
                + "be missing from the profile, or the certificate was revoked."
        case .postponed:
            "iOS puts the new version in place once Signer is closed. "
                + (model.jobs.contains(where: \.isRunning)
                    ? "That stops your other jobs, so wait for them."
                    : "If it doesn't, this device may be missing from the profile, or the certificate was revoked.")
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

    private var buttons: some View {
        VStack(spacing: 4) {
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
                    MainButton(title: "Try Through Safari") { model.tryAgain(job, by: .safari) }
                } else {
                    MainButton(title: "Try Again") { model.tryAgain(job) }
                }
                HStack(spacing: 32) {
                    if isSigner, let signed { ShareLink("Share IPA", item: model.signedCopy(of: signed.app)) }
                    ShareLink("Share Log", item: job.logText)
                    Button("Close") { model.sheet = nil }
                }
                .padding(.vertical, 8)
            case .installing(.waiting(isLate: true)) where job.route == .link:
                MainButton(title: "Try Through Safari") { model.installThroughSafari(job) }
                Button("Cancel", role: .cancel) { model.cancel(job) }.padding(.vertical, 8)
            case .installing(.waiting):
                HStack(spacing: 32) {
                    if job.route == .link { Button("No Prompt?") { model.installThroughSafari(job) } }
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
        .padding(.bottom, 8)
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
