import SwiftUI

/// What an `OfferButton` shows, and what a tap on it does. One value for both, because a button that only changes what it
/// shows can turn from one shape into the other.
struct Offer {
    let look: OfferButton.Look
    let action: () -> Void

    init(_ title: LocalizedStringKey, action: @escaping () -> Void) {
        self.init(.title(title), action: action)
    }

    init(_ look: OfferButton.Look, action: @escaping () -> Void) {
        self.look = look
        self.action = action
    }
}

/// The button of the App Store: a pill with a short word in it, which shrinks to a ring while something is going on.
///
/// Apple's own one only works for apps from the store. The sizes, colors and times here were measured on it.
struct OfferButton: View {
    enum Look: Equatable {
        case title(LocalizedStringKey)
        /// How long something lasts, in the place of the word for what a tap does. VoiceOver still gets that one.
        case validity(Validity, name: LocalizedStringKey)
        /// How far it is, from 0 to 1. Nil when nobody knows. A ring does not say what a tap on it does either.
        case progress(Double?, name: LocalizedStringKey, stops: Bool = false)
    }

    private let look: Look
    /// Filled with color, for the one button of a page. In lists they are grey, except for those that are about time.
    private let isProminent: Bool
    private let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @ScaledMetric(relativeTo: .subheadline) private var width = 74
    @ScaledMetric(relativeTo: .subheadline) private var height = 30
    @ScaledMetric(relativeTo: .subheadline) private var padding = 12

    init(_ offer: Offer, isProminent: Bool = false) {
        look = offer.look
        action = offer.action
        self.isProminent = isProminent
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                // The space of the pill stays taken, so that nothing around it moves.
                Capsule(style: .circular).fill(fill)
                    .padding(.horizontal, isRing && !reducesMotion ? (width - ProgressRing.size) / 2 : 0)
                    .opacity(isRing ? 0 : 1)
                switch look {
                case let .title(title):
                    word(Text(title)).foregroundStyle(isProminent ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                case let .validity(validity, _):
                    word(Text(validity.text)).foregroundStyle(validity.color.forText(in: colorScheme))
                case let .progress(progress, _, stops):
                    ProgressRing(progress: progress, canStop: stops).transition(Self.inTurn)
                }
            }
            .frame(minWidth: width, minHeight: height)
            .fixedSize()
            // The pill is less high than a finger is wide. Around it, a tap counts as well.
            .contentShape(Rectangle().inset(by: min(0, (height - 44) / 2)))
            .opacity(isEnabled ? 1 : 0.35)
        }
        // A row is a button itself, and this one must not disappear into it.
        .buttonStyle(Dimming())
        .animation(.easeInOut(duration: 0.3), value: isRing)
        .accessibilityLabel(words.name).accessibilityValue(words.value)
    }

    private func word(_ text: Text) -> some View {
        text.font(.subheadline.weight(.bold)).lineLimit(1).padding(.horizontal, padding).transition(Self.inTurn)
    }

    private var fill: AnyShapeStyle {
        if case let .validity(validity, _) = look { return AnyShapeStyle(validity.color.opacity(0.2)) }
        return isProminent ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.tertiary)
    }

    private var words: (name: Text, value: Text) {
        switch look {
        case let .title(title): (Text(title), Text(verbatim: ""))
        case let .validity(validity, name): (Text(name), Text(validity.details))
        case let .progress(progress, name, _): (Text(name), ProgressRing.words(for: progress))
        }
    }

    private var isRing: Bool { if case .progress = look { true } else { false } }

    /// The word is gone before the ring comes, and the other way round. Both at once would be a mess.
    private static let inTurn = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.15).delay(0.15)),
        removal: .opacity.animation(.easeIn(duration: 0.15))
    )

    private struct Dimming: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.4 : 1)
                .animation(configuration.isPressed ? nil : .easeOut(duration: 0.2), value: configuration.isPressed)
        }
    }
}

/// How long iOS goes on opening something that was signed, or why it does not any more.
enum Validity: Equatable {
    /// None on the last one.
    case days(Int)
    case expired, revoked

    /// Short enough for a button.
    var text: String {
        switch self {
        case let .days(days): days == 0 ? "Ends today" : days.of("day", "days")
        case .expired: "Expired"
        case .revoked: "Revoked"
        }
    }

    /// The same for those who don't see the button.
    var details: String { if case let .days(days) = self { "Expires \(days.fromToday)" } else { text } }

    /// All is well, time to do something about it, or almost over.
    var color: Color {
        guard case let .days(days) = self, days >= 4 else { return .red }
        return days < 14 ? .orange : .green
    }
}

extension Color {
    /// On white, the colors of the system are too light for letters.
    func forText(in scheme: ColorScheme) -> Color { scheme == .dark ? self : mix(with: .black, by: 0.3) }
}

/// How far something is, small enough for the end of a row.
struct ProgressRing: View {
    static let size: CGFloat = 28
    private static let line: CGFloat = 2

    /// Nil when nobody knows.
    let progress: Double?
    var canStop = false

    var body: some View {
        ZStack {
            if let progress {
                circle(to: 1).stroke(.fill, lineWidth: Self.line)
                circle(to: progress).stroke(.tint, lineWidth: Self.line)
                    .animation(.linear(duration: 0.2), value: progress)
                if canStop {
                    RoundedRectangle(cornerRadius: 1).fill(.tint)
                        .frame(width: Self.size * 0.3, height: Self.size * 0.3)
                }
            } else {
                Spinner { circle(to: 0.89).stroke(.fill, lineWidth: Self.line) }
            }
        }
        .frame(width: Self.size, height: Self.size)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(Self.words(for: progress))
    }

    static func words(for progress: Double?) -> Text {
        progress.map { Text($0, format: .percent.precision(.fractionLength(0))) } ?? Text("In progress")
    }

    /// Clockwise from the top. The line lies inside of the frame.
    private func circle(to end: Double) -> some Shape {
        Circle().inset(by: Self.line / 2).trim(from: 0, to: end).rotation(.degrees(-90))
    }

    /// Goes round once a second, for as long as it is there.
    private struct Spinner<Content: View>: View {
        @ViewBuilder let content: Content
        @State private var isTurned = false

        var body: some View {
            content.rotationEffect(.degrees(isTurned ? 360 : 0))
                .onAppear { withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { isTurned = true } }
        }
    }
}
