import SignerCore
import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// Lets somebody choose files, and hands over copies that iOS has made of them.
    ///
    /// SwiftUI's own `fileImporter` opens files where they are. That does nothing at all, not even fail, in an app whose
    /// app ID in the signature is not its bundle ID. Copies always work, but there are none of folders, so those can only be
    /// chosen when the two are the same.
    func filePicker(
        isPresented: Binding<Bool>, types: [UTType], folders: [UTType] = [], allowsMany: Bool = false,
        take: @escaping ([URL]) -> Void
    ) -> some View {
        modifier(FilePicking(isPresented: isPresented, types: types, folders: folders, allowsMany: allowsMany, take: take))
    }
}

private struct FilePicking: ViewModifier {
    @Binding var isPresented: Bool
    let types: [UTType]
    let folders: [UTType]
    let allowsMany: Bool
    let take: ([URL]) -> Void
    @State private var chosen: [URL] = []
    @State private var isOpen = false

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            isOpen = false
            handOver()
        } content: {
            FilePicker(types: types, folders: folders, allowsMany: allowsMany) { urls in
                chosen = urls
                isPresented = false
                handOver()
            }
            .ignoresSafeArea()
            .onAppear { isOpen = true }
        }
    }

    /// Only once the picker is gone, because what comes next can be another sheet, and there is only room for one. Sometimes
    /// it is gone before it says what was chosen.
    private func handOver() {
        guard !isOpen, !chosen.isEmpty else { return }
        let urls = chosen
        chosen = []
        take(urls)
    }
}

private struct FilePicker: UIViewControllerRepresentable {
    let types: [UTType]
    let folders: [UTType]
    let allowsMany: Bool
    let finish: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let takesFolders = !folders.isEmpty && AppModel.itself?.hasOwnIdentifier != false
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: takesFolders ? types + folders : types, asCopy: !takesFolders
        )
        picker.allowsMultipleSelection = allowsMany
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_: UIDocumentPickerViewController, context: Context) { context.coordinator.finish = finish }
    func makeCoordinator() -> Coordinator { Coordinator(finish) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var finish: ([URL]) -> Void

        init(_ finish: @escaping ([URL]) -> Void) { self.finish = finish }

        func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(urls) }
        func documentPickerWasCancelled(_: UIDocumentPickerViewController) { finish([]) }
    }
}
