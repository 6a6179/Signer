import SwiftUI

/// A row with an icon, two lines of text and something at the end. With very large text the end moves below.
struct IconRow<Trailing: View>: View {
    let icon: URL?
    let title: String
    /// Stands behind the title, smaller.
    var version: String?
    let subtitle: Text
    /// How many lines the subtitle gets. Nil for what has to be read to the end, such as a problem.
    var lines: Int? = 2
    @ViewBuilder var trailing: Trailing
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            HStack(spacing: 12) {
                AppIcon(url: icon)
                VStack(alignment: .leading, spacing: 3) {
                    heading.font(.headline).lineLimit(isLarge ? nil : 2)
                    subtitle.font(.subheadline).foregroundStyle(.secondary).lineLimit(isLarge ? nil : lines)
                        // Only bundle IDs get a single line, and those of two copies of an app differ at the end.
                        .truncationMode(lines == 1 ? .middle : .tail)
                }
                // Many bundle IDs are just about as long as the space for them.
                .allowsTightening(true)
                // The text can get longer while the row is on the screen, and lists do not always notice.
                .fixedSize(horizontal: false, vertical: lines == nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            trailing
        }
        .padding(.vertical, 4)
        // VoiceOver reads a row as one thing, and offers what the button at its end does as an action.
        .accessibilityActions { trailing }
    }

    private var heading: Text {
        guard let version else { return Text(title) }
        return Text("\(Text(title)) \(Text(version).font(.subheadline).foregroundStyle(.secondary))")
    }
}

/// A few words at the end of a row, where others have a button.
struct RowNote: View {
    private let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View { Text(text).font(.subheadline).foregroundStyle(.secondary) }
}

/// For the footer below something that cannot be used, with the reason.
struct Warning: View {
    let failure: Failure

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(failure.title, systemImage: "xmark.octagon.fill").font(.subheadline.bold()).foregroundStyle(.red)
            if let details = failure.details { Text(details) }
        }
        .padding(.top, 4)
    }
}

/// The large button at the bottom of a sheet that everything on it leads to.
struct MainButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 4)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .frame(maxWidth: 480)
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
    }
}

extension Int {
    /// "1 app", "5 apps".
    func of(_ one: String, _ many: String) -> String { self == 1 ? "1 \(one)" : "\(formatted()) \(many)" }

    /// When something happens that is this many days away: "today", "in 5 days".
    var fromToday: String { self == 0 ? "today" : "in \(of("day", "days"))" }
}

/// For pages that begin with a large name of their own: the bar only shows it once that has scrolled away.
private struct LateTitle: ViewModifier {
    let title: String
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 60 } action: {
                isShown = $1
            }
            .navigationTitle(isShown ? title : "")
            .navigationBarTitleDisplayMode(.inline)
    }
}

extension View {
    func lateNavigationTitle(_ title: String) -> some View { modifier(LateTitle(title: title)) }

    /// Buttons that stay at the bottom of a sheet. As in all bars, their text grows less than the rest does, or there
    /// would be nothing left of the sheet.
    func bottomBar(@ViewBuilder _ buttons: () -> some View) -> some View {
        safeAreaBar(edge: .bottom) { buttons().dynamicTypeSize(...DynamicTypeSize.accessibility1) }
    }

    /// Shows a problem until somebody has read it.
    func alert(_ failure: Binding<Failure?>) -> some View {
        alert(
            failure.wrappedValue?.title ?? "", isPresented: Binding { failure.wrappedValue != nil } set: { isShown in
                if !isShown { failure.wrappedValue = nil }
            }
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            if let details = failure.wrappedValue?.details { Text(details) }
        }
    }
}

/// For the address of something on the web, with a button that pastes one.
struct AddressField: View {
    let example: String
    @Binding var text: String
    var whenPasted: () -> Void = {}

    var body: some View {
        HStack {
            TextField(example, text: $text)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            PasteButton(payloadType: String.self) { texts in
                text = texts.first ?? ""
                whenPasted()
            }
            .labelStyle(.iconOnly).buttonBorderShape(.capsule)
        }
    }
}
