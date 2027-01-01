import CloudKit
import SwiftUI

/// The app that gets installed in the phone tests. It is made to lose as much as possible by being signed again, and
/// says how it copes. Together with the tweak in `Tweak/`, it tries everything that Signer puts into apps.
@main
struct ProbeApp: App {
    var body: some Scene {
        WindowGroup { ProbeView() }
    }
}

private struct ProbeView: View {
    @State private var checks: [Check] = []
    @State private var cloud: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Probe is running", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                }
                Section {
                    ForEach(checks) { check in
                        LabeledContent {
                            Text(check.details)
                        } label: {
                            Label {
                                Text(check.name)
                            } icon: {
                                Image(systemName: check.isGood ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(check.isGood ? .green : .red)
                            }
                        }
                    }
                    // Last and only by hand, because without help this ends the app.
                    Button(cloud ?? "Try iCloud") { tryCloud() }.disabled(cloud != nil)
                } header: {
                    Text("Checks")
                } footer: {
                    Text("All green with the tweak and the launch fixes. Red is fine for whatever was left out.")
                }
                Section {
                    LabeledContent("Installed", value: installed)
                    LabeledContent("Version", value: "\(info("CFBundleShortVersionString")) (\(info("CFBundleVersion")))")
                    LabeledContent("Commit", value: info("SignerGitSHA"))
                    LabeledContent("Bundle ID", value: Bundle.main.bundleIdentifier ?? "?")
                }
            }
            .navigationTitle("Probe")
        }
        .task { checks = Check.all() }
    }

    private func tryCloud() {
        let container = CKContainer.default()
        cloud = "iCloud didn't end the app"
        container.accountStatus { _, _ in }
    }

    private var installed: String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: Bundle.main.bundlePath)
        guard let date = attributes?[.creationDate] as? Date else { return "?" }
        return date.formatted(date: .abbreviated, time: .standard)
    }

    private func info(_ key: String) -> String { Bundle.main.infoDictionary?[key] as? String ?? "?" }
}
