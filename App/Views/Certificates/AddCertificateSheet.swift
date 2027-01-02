import SignerCore
import SwiftUI

struct AddCertificateSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var whenAdded: (UUID) -> Void = { _ in }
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
                } footer: {
                    // Next to the password when there is a field for it, because most of the time that is what is wrong.
                    if model.draft.file == nil { problemText }
                }
                if model.draft.file != nil {
                    Section {
                        SecureField("Password", text: $password).focused($isTyping).submitLabel(.done).onSubmit(add)
                            // It is emptied after a wrong one, and that should still say so.
                            .onChange(of: password) { if !password.isEmpty { problem = nil } }
                    } footer: {
                        problemText
                    }
                }
            }
            .navigationTitle("Add Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            .bottomBar {
                if isComplete {
                    MainButton(title: "Add") { add() }.disabled(isWorking)
                } else {
                    MainButton(title: "Choose Files") { isChoosing = true }
                }
            }
        }
        .smallForm(height: model.draft.file == nil ? 340 : 420)
        .filePicker(isPresented: $isChoosing, types: [.data], allowsMany: true) { urls in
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
        if let problem { Text(problem.sentences).foregroundStyle(.red) }
    }

    private var isComplete: Bool { model.draft.file != nil && model.draft.profile != nil }

    private func part(_ title: LocalizedStringKey, _ ending: String, isThere: Bool, detail: String?) -> some View {
        // One button for both files. They are next to each other most of the time, and the picker takes several.
        Button { isChoosing = true } label: {
            HStack(spacing: 12) {
                Image(systemName: isThere ? "checkmark.circle.fill" : "doc.badge.plus").font(.title3).frame(minWidth: 28)
                    .foregroundStyle(isThere ? AnyShapeStyle(.green) : AnyShapeStyle(.tint))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.primary)
                    Text(detail ?? ending).font(.subheadline).foregroundStyle(Color.secondary)
                }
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
                if let id = try await model.addCertificate(password: password) { whenAdded(id) }
                dismiss()
            } catch {
                problem = Failure(error)
                if error as? SigningIdentity.Problem == .wrongPassword { password = "" }
                isTyping = true
            }
        }
    }
}
