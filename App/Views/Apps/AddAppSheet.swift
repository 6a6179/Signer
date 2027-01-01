import SignerRepos
import SwiftUI

/// Downloads an IPA from wherever somebody has a link to one.
struct AddAppSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var address: String
    @State private var isWrong = false
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AddressField(example: "example.com/app.ipa", text: $address)
                        .submitLabel(.go).focused($isTyping).onSubmit(download)
                } header: {
                    Text("Address")
                } footer: {
                    if isWrong {
                        Text("That's not an address. It looks like example.com/app.ipa.").foregroundStyle(.red)
                    } else {
                        Text("The link has to lead to the IPA itself, and not to a page about it.")
                    }
                }
            }
            .navigationTitle("Add from URL")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            .bottomBar {
                MainButton(title: "Download", action: download)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .presentationDetents([.medium])
        .onAppear { isTyping = address.isEmpty }
        .onChange(of: address) { isWrong = false }
    }

    private func download() {
        guard let url = WebAddress.url(from: address) else {
            (isWrong, isTyping) = (true, true)
            return
        }
        model.get(url)
        model.place = .apps
        dismiss()
    }
}
