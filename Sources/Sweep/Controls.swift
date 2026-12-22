import SwiftUI

/// A flat pill that gives way the moment you press it.
struct PillStyle: ButtonStyle {
    let fill: Color, ink: Color, height: CGFloat, side: CGFloat

    init(_ fill: Color, ink: Color = Theme.onColour, height: CGFloat = 44, side: CGFloat = 22) {
        self.fill = fill
        self.ink = ink
        self.height = height
        self.side = side
    }

    func makeBody(configuration: Configuration) -> some View { Pill(configuration: configuration, style: self) }

    private struct Pill: View {
        let configuration: Configuration
        let style: PillStyle
        @Environment(\.isEnabled) private var enabled
        @State private var over = false

        var body: some View {
            configuration.label
                .font(.system(size: style.height < 40 ? 13 : 15, weight: .semibold))
                .lineLimit(1).fixedSize()
                .foregroundStyle(style.ink)
                .padding(.horizontal, style.side)
                .frame(height: style.height)
                .background(style.fill, in: Capsule(style: .circular))
                .opacity(enabled ? 1 : 0.4)
                .brightness(over && enabled ? -0.04 : 0)
                .contentShape(Capsule(style: .circular))
                .modifier(Press(down: configuration.isPressed, by: 0.95))
                .onHover { over = $0 }
        }
    }
}

/// The two big round buttons: bin it or keep it.
struct DiscStyle: ButtonStyle {
    let fill: Color
    /// Pressed by its key.
    var lit = false

    func makeBody(configuration: Configuration) -> some View { Disc(configuration: configuration, style: self) }

    private struct Disc: View {
        let configuration: Configuration
        let style: DiscStyle
        @State private var over = false

        var body: some View {
            configuration.label
                .foregroundStyle(Theme.onColour)
                .frame(width: Plan.disc, height: Plan.disc)
                .background(style.fill, in: Circle())
                .contentShape(Circle())
                .scaleEffect(over ? 1.05 : 1)
                .animation(Motion.glide(0.25), value: over)
                .modifier(Press(down: configuration.isPressed || style.lit, by: 0.86))
                .onHover { over = $0 }
        }
    }
}

/// An icon that shows its ground only under the pointer.
struct IconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.modifier(IconFace(down: configuration.isPressed)) }
}

struct IconFace: ViewModifier {
    var down = false
    @Environment(\.isEnabled) private var enabled
    @State private var over = false

    func body(content: Content) -> some View {
        content
            .foregroundStyle(Theme.ink)
            .frame(width: 36, height: 36)
            .background(Theme.ink.opacity(over && enabled ? 0.09 : 0), in: Circle())
            .contentShape(Circle())
            .modifier(Press(down: down, by: 0.9))
            .opacity(enabled ? 1 : 0.35)
            .onHover { over = $0 }
    }
}

/// Gives way at once and springs back.
private struct Press: ViewModifier {
    let down: Bool, by: Double
    @Environment(\.accessibilityReduceMotion) private var calm

    func body(content: Content) -> some View {
        content
            .scaleEffect(down && !calm ? by : 1)
            .animation(down ? Motion.fade(0.07) : .spring(response: 0.34 * Motion.slow, dampingFraction: 0.52), value: down)
    }
}
