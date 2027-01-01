import SwiftUI
import UniformTypeIdentifiers

struct InstallTestView: View {
    @State private var test = InstallTest()
    @State private var isChoosing = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            appSection
            if test.subject != nil {
                installSection
            }
            if !test.lines.isEmpty {
                logSection
            }
        }
        .navigationTitle("Install Test")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !test.lines.isEmpty {
                ToolbarItem {
                    ShareLink("Share Log", item: test.logText)
                }
            }
        }
        // Another signer on the device may have claimed .ipa files under a type of its own. Allowing every file and
        // looking at what was chosen is the only way that always works.
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.ipa, .data]) { result in
            guard case let .success(url) = result else { return }
            Task { await test.choose(url) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: test.sceneChanged(to: "in front")
            case .inactive: test.sceneChanged(to: "behind something")
            case .background: test.sceneChanged(to: "in the background")
            @unknown default: break
            }
        }
    }

    private var appSection: some View {
        Section {
            if let subject = test.subject {
                VStack(alignment: .leading, spacing: 4) {
                    Text(subject.info.name).font(.headline)
                    Text("\(subject.info.bundleID) · \(subject.info.version)")
                    Text(InstallTest.describe(subject.profile, for: subject.info.bundleID))
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
            Button(test.subject == nil ? "Choose a Signed IPA…" : "Choose Another…") { isChoosing = true }
                .disabled(test.running != nil || test.isReading)
        } header: {
            Text("App")
        } footer: {
            if let problem = test.problem {
                Text(problem).foregroundStyle(.red)
            } else if test.isReading {
                Text("Reading…")
            } else if test.subject == nil {
                Text(
                    "Sign Probe with your certificate in the signer you already use, save the IPA to Files, and choose it here.",
                )
            }
        }
    }

    private var installSection: some View {
        Section {
            if test.running != nil {
                LabeledContent {
                    Button("Stop", role: .destructive) { test.stop() }
                } label: {
                    ProgressView(value: test.sent ?? 0) {
                        Text(test.sent == nil ? "Waiting for iOS" : "iOS is downloading the app")
                            .font(.subheadline)
                    }
                }
            } else {
                Button("Install with the Link") { test.start(.link) }
                Button("Install through Safari") { test.start(.safari) }
            }
        } header: {
            Text("Install")
        } footer: {
            Text("Try both. Tap Install when iOS asks, and check that Probe opens afterwards.")
        }
    }

    private var logSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(test.lines) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.time, format: .dateTime.minute().second().secondFraction(.fractional(1)))
                            .foregroundStyle(.secondary)
                        Text(line.text)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.caption.monospaced())
            .textSelection(.enabled)
        } header: {
            HStack {
                Text("Log")
                Spacer()
                Button("Clear") { test.clear() }
                    .font(.subheadline)
                    .disabled(test.running != nil)
            }
        }
    }
}

#Preview {
    NavigationStack { InstallTestView() }
}
