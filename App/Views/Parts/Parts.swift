import SwiftUI

/// A row with an icon, two lines of text and something at the end. With very large text the end moves below.
struct IconRow<Icon: View, Trailing: View>: View {
    @ViewBuilder let icon: Icon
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
                icon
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

extension IconRow where Icon == AppIcon {
    init(
        icon: URL?, title: String, version: String? = nil, subtitle: Text, lines: Int? = 2,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            icon: { AppIcon(url: icon) }, title: title, version: version, subtitle: subtitle, lines: lines,
            trailing: trailing
        )
    }
}

/// The top of a page about one thing, the way the App Store has it: a large icon, and next to it the name and a button.
struct PageHeader<Icon: View, Action: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let icon: Icon
    @ViewBuilder let action: Action
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        layout {
            icon
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title2.bold())
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                Spacer(minLength: 8)
                action
            }
            .frame(minHeight: AppIcon.large)
        }
        .padding(.vertical, 8)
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

extension View {
    /// For a sheet with a field or two and a button. It is only as high as that needs, until there is more to see.
    func smallForm(height: CGFloat, hasMore: Bool = false) -> some View { modifier(SmallForm(
        height: height,
        hasMore: hasMore
    )) }
}

private struct SmallForm: ViewModifier {
    @ScaledMetric private var scale = 1
    let height: CGFloat
    let hasMore: Bool

    func body(content: Content) -> some View {
        content
            .contentMargins(.top, 8, for: .scrollContent)
            .scrollBounceBehavior(.basedOnSize)
            .presentationDetents(hasMore ? [.medium, .large] : [.height(height * scale)])
            // Without it, sheets that are not at full height are glass, and the fields on that are hard to see.
            .presentationBackground(Color(.systemGroupedBackground))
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
