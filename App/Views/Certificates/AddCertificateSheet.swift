import SignerCore
import SwiftUI

struct AddCertificateSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var isChoosing = false
    @State private var password = ""
    @State private var isWorking = false
    @State private var problem: Failure?
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    part("Certificate", ".p12", isThere: model.draft.file != nil, detail: nil)
                    part(
                        "Provisioning profile",
                        ".mobileprovision",
                        isThere: model.draft.profile != nil,
                        detail: model.draft.profile?.name
                    )
                    Button(isComplete ? "Choose Others…" : "Choose Files…") { isChoosing = true }
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        // Next to the password when there is a field for it, because most of the time that is what is wrong.
                        if model.draft.file == nil { problemText }
                        Text("You get both from whoever made the certificate. Choose them together or one after the other.")
                    }
                }
                if model.draft.file != nil {
                    Section {
                        SecureField("Password", text: $password).focused($isTyping).submitLabel(.done).onSubmit(add)
                    } footer: {
                        VStack(alignment: .leading, spacing: 8) {
                            problemText
                            Text("The key and the password stay in the keychain of this device.")
                        }
                    }
                }
            }
            .navigationTitle("Add Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            .bottomBar {
                MainButton(title: "Add") { add() }.disabled(!isComplete || isWorking)
            }
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result else { return }
            problem = nil
            Task {
                for url in urls {
                    do { try await model.addToDraft(url) } catch { problem = Failure(error) }
                }
                // One too many does no harm when the right ones are there.
                if isComplete { problem = nil }
                isTyping = model.draft.file != nil
            }
        }
        // Unless this one only makes way for the next, which has a file in it that was just opened.
        .onDisappear { if model.sheet != .addCertificate { model.draft = CertificateDraft() } }
        .interactiveDismissDisabled(isWorking)
    }

    @ViewBuilder
    private var problemText: some View {
        if let problem { Text("\(problem.title). \(problem.details ?? "")").foregroundStyle(.red) }
    }

    private var isComplete: Bool { model.draft.file != nil && model.draft.profile != nil }

    private func part(_ title: LocalizedStringKey, _ ending: String, isThere: Bool, detail: String?) -> some View {
        HStack {
            Image(systemName: isThere ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isThere ? Color.green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail ?? ending).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isThere ? "Chosen" : "Missing")
    }

    private func add() {
        guard isComplete, !isWorking else { return }
        isWorking = true
        problem = nil
        Task {
            defer { isWorking = false }
            do {
                try await model.addCertificate(password: password)
                dismiss()
            } catch {
                problem = Failure(error)
                if error as? SigningIdentity.Problem == .wrongPassword { password = "" }
                isTyping = true
            }
        }
    }
}
