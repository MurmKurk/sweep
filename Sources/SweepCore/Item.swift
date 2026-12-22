import Foundation

/// One photo or video, reduced to what the deck needs. `id` is the PhotoKit local identifier.
public struct Item: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case photo, video }

    public let id: String
    public let kind: Kind
    /// Everything deleting it would free: original, edit, paired video. 0 when PhotoKit would not say.
    public let bytes: Int64
    public let date: Date?
    public let duration: TimeInterval
    public let isScreenshot: Bool
    public let isFavorite: Bool
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(id: String, kind: Kind, bytes: Int64, date: Date? = nil, duration: TimeInterval = 0,
                isScreenshot: Bool = false, isFavorite: Bool = false, pixelWidth: Int = 0, pixelHeight: Int = 0) {
        self.id = id
        self.kind = kind
        self.bytes = bytes
        self.date = date
        self.duration = duration
        self.isScreenshot = isScreenshot
        self.isFavorite = isFavorite
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public enum Format {
    /// "4.82 GB", "92 MB", "3.1 MB": the decimal units Photos and Finder use.
    /// `like` gives the unit of another value, for a number that counts up to it.
    public static func bytes(_ value: Int64, like other: Int64? = nil) -> String {
        let posix = Locale(identifier: "en_US_POSIX"), v = Double(max(0, value))
        return switch other ?? value {
        case ..<1: "0 GB"
        case ..<1_000_000: "\(value > 0 ? max(1, value / 1000) : 0) KB"
        case ..<9_950_000: String(format: "%.1f MB", locale: posix, v / 1e6)
        case ..<999_500_000: String(format: "%.0f MB", locale: posix, v / 1e6)
        case ..<99_995_000_000: String(format: "%.2f GB", locale: posix, v / 1e9)
        default: String(format: "%.1f GB", locale: posix, v / 1e9)
        }
    }

    /// "3:04" or "1:02:09".
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}
