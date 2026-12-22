import Foundation
import SweepCore

/// The app speaks English, so its numbers do too: "11,082" next to "4.82 GB".
func countText(_ count: Int) -> String { count.formatted(.number.locale(Locale(identifier: "en_US"))) }
func itemsText(_ count: Int) -> String { count == 1 ? "1 item" : "\(countText(count)) items" }

/// Photos does not know the size of everything.
func sizeText(_ item: Item) -> String { item.bytes > 0 ? Format.bytes(item.bytes) : "? MB" }

/// "14 Aug 2026", in the order of the reader's own country.
func dateText(_ date: Date) -> String { date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted)) }
func momentText(_ date: Date) -> String { date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened)) }

func label(_ order: Order) -> String {
    switch order {
    case .biggest: "Biggest First"
    case .newest: "Newest First"
    case .oldest: "Oldest First"
    case .shuffled: "Shuffled"
    }
}

func label(_ filter: Filter) -> String {
    switch filter {
    case .all: "Everything"
    case .photos: "Photos"
    case .videos: "Videos"
    case .screenshots: "Screenshots"
    }
}

func kindText(_ item: Item) -> String {
    switch item.kind {
    case .video: "Video"
    case .photo: item.isScreenshot ? "Screenshot" : "Photo"
    }
}
