import SwiftUI

/// What a list shows as long as there is nothing in it: what belongs here, and how to get it.
struct EmptyPage<Actions: View>: View {
    private let title: LocalizedStringKey
    private let symbol: String
    private let hint: LocalizedStringKey?
    private let actions: Actions
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height

    init(
        _ title: LocalizedStringKey, symbol: String, hint: LocalizedStringKey? = nil, @ViewBuilder actions: () -> Actions
    ) {
        (self.title, self.symbol, self.hint) = (title, symbol, hint)
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 0) {
            // With very large text or a phone on its side, the words need the space.
            if !typeSize.isAccessibilitySize, height != .compact { art.padding(.bottom, 28) }
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let hint { Text(hint).font(.subheadline).foregroundStyle(.secondary).padding(.top, 4) }
            VStack(spacing: 10) { actions }
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .buttonBorderShape(.capsule).controlSize(.large)
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 280).padding(.top, 24)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        // The middle looks too low.
        .padding(.bottom, 40)
    }

    /// Three tiles in the shape of app icons, fanned out like cards.
    private var art: some View {
        ZStack {
            tile(.fill.tertiary, 64).rotationEffect(.degrees(-12)).offset(x: -44, y: 6)
            tile(.fill.tertiary, 64).rotationEffect(.degrees(12)).offset(x: 44, y: 6)
            tile(Color.accentColor.gradient, 84).overlay {
                Image(systemName: symbol).font(.system(size: 38, weight: .medium)).foregroundStyle(.white)
            }
            .shadow(color: .black.opacity(0.15), radius: 10, y: 5)
        }
        .accessibilityHidden(true)
    }

    private func tile(_ style: some ShapeStyle, _ size: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).fill(style).frame(width: size, height: size)
    }
}

/// A button as wide as there is space, for an `EmptyPage`.
struct WideButton: View {
    private let title: LocalizedStringKey
    private let symbol: String
    private let action: () -> Void

    init(_ title: LocalizedStringKey, systemImage symbol: String, action: @escaping () -> Void) {
        (self.title, self.symbol, self.action) = (title, symbol, action)
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
        }
    }
}

extension View {
    /// Without anything to search through, the field for it is not there.
    @ViewBuilder
    func searchable(_ text: Binding<String>, prompt: LocalizedStringKey, if isUseful: Bool) -> some View {
        if isUseful { searchable(text: text, prompt: prompt) } else { self }
    }
}
