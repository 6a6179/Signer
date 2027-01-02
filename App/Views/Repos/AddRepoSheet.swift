import SignerRepos
import SwiftUI

struct AddRepoSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var address: String
    @State private var found: (url: URL, answer: RepoFetcher.Answer)?
    @State private var problem: Failure?
    /// Set while it is being looked up.
    @State private var search: Task<Void, Never>?
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AddressField(example: "example.com/repo.json", text: Binding { address } set: { change(to: $0) }) {
                        look()
                    }
                    .submitLabel(.search).focused($isTyping).onSubmit(look)
                } footer: {
                    if let problem { Text(problem.sentences).foregroundStyle(.red) }
                }
                if let found {
                    let repo = found.answer.repo
                    Section {
                        IconRow(
                            icon: repo.iconURL ?? repo.apps.first?.iconURL, title: repo.name,
                            subtitle: Text("\(repo.apps.count.of("app", "apps")) · \(found.url.host() ?? "")")
                        ) {}
                        if let about = repo.about ?? repo.subtitle {
                            Text(about).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                        }
                    }
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle("Add Repo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            .bottomBar {
                if found == nil {
                    MainButton(title: search == nil ? "Find Repo" : "Looking…", action: look)
                        .disabled(search != nil || address.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    VStack(spacing: 8) {
                        // Here it cannot end up below the button, however much the repo has to say about itself.
                        Text("Only add repos you trust.").font(.footnote).foregroundStyle(.secondary)
                        MainButton(title: "Add Repo", action: add)
                    }
                }
            }
        }
        .smallForm(height: 250, hasMore: found != nil)
        .onAppear { isTyping = address.isEmpty }
    }

    /// What was found or went wrong was about the address from before, and so is what is still being looked up.
    private func change(to new: String) {
        guard new != address else { return }
        search?.cancel()
        (address, found, problem, search) = (new, nil, nil, nil)
    }

    private func look() {
        guard search == nil else { return }
        guard let url = WebAddress.url(from: address) else {
            problem = Failure("That's not a link")
            return
        }
        guard !model.repos.contains(where: { $0.saved.address == url }) else {
            problem = Failure("You already have this repo")
            return
        }
        isTyping = false
        search = Task {
            // Once it is cancelled, all of this is about the next address.
            defer { if !Task.isCancelled { search = nil } }
            do {
                let answer = try await model.fetcher.fetch(url)
                if !Task.isCancelled { withAnimation { found = answer.map { (url, $0) } } }
            } catch {
                if !Task.isCancelled { problem = Failure(error) }
            }
        }
    }

    private func add() {
        guard let found else { return }
        do {
            try model.add(found.answer, from: found.url)
            model.place = .repos
            dismiss()
        } catch {
            problem = Failure(error)
        }
    }
}
