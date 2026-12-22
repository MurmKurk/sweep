import AppKit

enum Prefs {
    static let order = "defaultOrder"
    static let autoplay = "autoplayVideos"
    static let sounds = "soundEffects"
    /// You threw a card once, so you know how.
    static let knowsHow = "knowsHow"

    static func register() {
        UserDefaults.standard.register(defaults: [order: "biggest", autoplay: false, sounds: true, knowsHow: false])
        #if STUDIO
        // Checks and films are silent.
        UserDefaults.standard.setVolatileDomain([sounds: false], forName: UserDefaults.argumentDomain)
        #endif
    }
}

/// The trackpad answers too, on the same frame as the picture.
enum Haptics {
    /// Past the point where letting go means a choice, or a print that lands.
    static func tick() { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    /// A crash.
    static func thump() { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
}

/// A bar under the app icon in the Dock while the library is read. Nil removes it.
@MainActor
enum DockProgress {
    private static let tile = TileView()

    static func set(_ fraction: Double?) {
        if let fraction {
            tile.fraction = min(1, max(0, fraction))
            tile.frame = NSRect(origin: .zero, size: NSApp.dockTile.size)
            NSApp.dockTile.contentView = tile
        } else {
            NSApp.dockTile.contentView = nil
        }
        NSApp.dockTile.display()
    }

    private final class TileView: NSView {
        var fraction = 0.0

        override func draw(_ dirtyRect: NSRect) {
            NSApp.applicationIconImage.draw(in: bounds)
            let bar = NSRect(x: bounds.width * 0.14, y: bounds.height * 0.07, width: bounds.width * 0.72, height: 13)
            NSColor.black.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 6.5, yRadius: 6.5).fill()
            NSColor(srgbRed: 0.498, green: 0.698, blue: 1, alpha: 1).setFill()
            let done = NSRect(x: bar.minX, y: bar.minY, width: max(13, bar.width * fraction), height: bar.height)
            NSBezierPath(roundedRect: done, xRadius: 6.5, yRadius: 6.5).fill()
        }
    }
}
