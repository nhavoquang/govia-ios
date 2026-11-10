import SwiftUI

/// GoVia look: the teal of the logo and the watch app, rounded type, soft cards.
enum Theme {
    static let teal = Color(red: 0x16 / 255, green: 0xB3 / 255, blue: 0x9A / 255)
    static let deep = Color(red: 0x0B / 255, green: 0x6E / 255, blue: 0x8C / 255)
    static let gradient = LinearGradient(colors: [teal, deep], startPoint: .topLeading, endPoint: .bottomTrailing)

    /// Height of the floating tab bar plus its margin; scroll views leave this much room at the bottom.
    static let tabBarClearance: CGFloat = 96
}

/// Big filled call to action with the GoVia gradient.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.gradient).opacity(isEnabled ? 1 : 0.35))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Tinted secondary action, used next to the primary one.
struct SoftButtonStyle: ButtonStyle {
    var tint: Color = .primary
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.subheadline, design: .rounded).weight(.semibold))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(tint.opacity(configuration.isPressed ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// Rounded-square icon for list rows. Monochrome on purpose: colour is kept for the one accent and for status.
struct IconTile: View {
    var symbol: String
    /// Kept for call sites; tiles are neutral so the screen does not turn into a rainbow.
    var color: Color = .primary

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 30, height: 30)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Small coloured status label ("Đã cho phép", "Chưa bật"...).
struct StatusPill: View {
    var text: String
    var color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(0.15), in: Capsule())
    }
}

/// Card surface floating over the map.
struct FloatingCard: ViewModifier {
    var radius: CGFloat = 24

    func body(content: Content) -> some View {
        content
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.white.opacity(0.08)))
            .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
    }
}

extension View {
    func floatingCard(radius: CGFloat = 24) -> some View { modifier(FloatingCard(radius: radius)) }
}
