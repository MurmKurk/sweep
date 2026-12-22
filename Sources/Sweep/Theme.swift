import AppKit
import SwiftUI

/// Two colours with one meaning each: orange goes, blue stays. Everything else is quiet, light or dark with the system.
enum Theme {
    private static func adaptive(_ light: UInt32, _ dark: UInt32, _ lightAlpha: Double = 1, _ darkAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }

    static let bg = adaptive(0xF1F2F5, 0x1A1B1F)
    static let ink = adaptive(0x15171C, 0xF3F5F9)
    /// The second voice. A share of the ink, so it also reads on orange and blue.
    static let quiet = adaptive(0x15171C, 0xF3F5F9, 0.64, 0.68)
    static let line = adaptive(0x141828, 0xFFFFFF, 0.12, 0.14)
    static let panel = adaptive(0xFFFFFF, 0x282A31)
    static let warning = adaptive(0xAD160B, 0xFF8A80)

    static let away = adaptive(0xFF7A45, 0xFF7A45), keep = adaptive(0x7FB2FF, 0x7FB2FF)
    /// What floods the window while you pull. Deeper in the dark, so it never blinds.
    static let awayField = adaptive(0xFF7A45, 0xB5400F), keepField = adaptive(0x7FB2FF, 0x1F5CB8)
    /// Text on orange and blue, in both appearances.
    static let onColour = adaptive(0x15171C, 0x15171C)
    /// Behind the controls that lie on a photo.
    static let onPhoto = adaptive(0x101218, 0x101218, 0.66, 0.66)
    static let shadow = Color(.displayP3, red: 0.08, green: 0.09, blue: 0.16)
}

/// The two curves everything around the cards moves on. The cards themselves follow physics, see `World`.
enum Motion {
    #if STUDIO
    /// The film is made slower than real time.
    nonisolated(unsafe) static var slow = 1.0
    #else
    static let slow = 1.0
    #endif

    static func glide(_ seconds: Double) -> Animation { .timingCurve(0.32, 0.72, 0, 1, duration: seconds * slow) }
    static func fade(_ seconds: Double) -> Animation { .easeOut(duration: seconds * slow) }
}

extension Font {
    /// The one big thing on every screen: how much it is.
    static func number(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .rounded).monospacedDigit() }
}

extension Text {
    func number(_ size: CGFloat) -> Text { font(.number(size)).tracking(-size * 0.012) }
}
