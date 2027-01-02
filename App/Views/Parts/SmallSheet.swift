import SwiftUI

/// A sheet about one thing: its icon, two lines of text and a few buttons. It is only as high as that.
struct SmallSheet<Icon: View, Status: View, Buttons: View>: View {
    let title: String
    let text: String
    /// For what does not fit next to the icon.
    var details: String?
    @ViewBuilder var icon: Icon
    /// Stands at the end, where others have a button.
    @ViewBuilder var status: Status
    @ViewBuilder var buttons: Buttons
    @State private var height: CGFloat = 220
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        icon
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.title3.bold()).lineLimit(typeSize.isAccessibilitySize ? 5 : 2)
                            Text(text).font(.subheadline).foregroundStyle(.secondary)
                                .contentTransition(.opacity).animation(.default, value: text)
                        }
                        Spacer(minLength: 0)
                        status
                    }
                    if let details {
                        Text(details).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 24)
                VStack(spacing: 4) { buttons }.dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            .padding(.top, 32)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityAction(.escape) { dismiss() }
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
    }
}
