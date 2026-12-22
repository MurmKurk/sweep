import Foundation

public enum Decision: Sendable { case keep, remove }

public enum Order: String, CaseIterable, Sendable { case biggest, newest, oldest, shuffled }
public enum Filter: String, CaseIterable, Sendable { case all, photos, videos, screenshots }

/// The stack of cards. Every decision moves to the next card, so decision `i` belongs to `items[i]`.
public struct Deck: Sendable {
    public let items: [Item]
    private var decisions: [Decision] = []

    public init(items: [Item]) { self.items = items }

    /// Filters, drops what was kept in an earlier round, then sorts. A seed makes "shuffled" repeatable.
    public static func arrange(_ items: [Item], order: Order, filter: Filter,
                               hiding kept: Set<String> = [], seed: UInt64 = 1) -> [Item] {
        let shown = items.filter { item in
            guard !kept.contains(item.id) else { return false }
            switch filter {
            case .all: return true
            case .photos: return item.kind == .photo
            case .videos: return item.kind == .video
            case .screenshots: return item.isScreenshot
            }
        }
        switch order {
        case .biggest: return shown.sorted { ($0.bytes, $1.id) > ($1.bytes, $0.id) }
        case .newest: return shown.sorted { ($0.date ?? .distantPast, $0.id) > ($1.date ?? .distantPast, $1.id) }
        case .oldest: return shown.sorted { ($0.date ?? .distantFuture, $0.id) < ($1.date ?? .distantFuture, $1.id) }
        case .shuffled:
            var rng = SplitMix64(seed: seed)
            return shown.shuffled(using: &rng)
        }
    }

    public var total: Int { items.count }
    public var decidedCount: Int { decisions.count }
    public var current: Item? { decisions.count < items.count ? items[decisions.count] : nil }
    public var isFinished: Bool { decisions.count >= items.count }
    public var canUndo: Bool { !decisions.isEmpty }
    public var lastDecision: Decision? { decisions.last }

    /// The cards after the current one, for preloading.
    public func upcoming(_ count: Int) -> ArraySlice<Item> {
        let start = min(decisions.count + 1, items.count)
        return items[start..<min(start + count, items.count)]
    }

    public mutating func decide(_ decision: Decision) {
        guard !isFinished else { return }
        decisions.append(decision)
    }

    @discardableResult
    public mutating func undo() -> Item? {
        guard !decisions.isEmpty else { return nil }
        decisions.removeLast()
        return items[decisions.count]
    }

    /// Another choice for something you already decided about.
    public mutating func change(_ id: String, to decision: Decision) {
        guard let i = items.firstIndex(where: { $0.id == id }), i < decisions.count else { return }
        decisions[i] = decision
    }

    /// Only what still waits for a decision, for when the rest has left the library.
    public var undecided: Deck { Deck(items: Array(items[decisions.count...])) }

    public var removed: [Item] { zip(items, decisions).filter { $0.1 == .remove }.map(\.0) }
    public var kept: [Item] { zip(items, decisions).filter { $0.1 == .keep }.map(\.0) }
    public var removedBytes: Int64 { removed.reduce(0) { $0 + $1.bytes } }
    public var removedCount: Int { decisions.filter { $0 == .remove }.count }
    public var keptCount: Int { decisions.count - removedCount }
}

/// Small deterministic generator so a shuffle can be tested.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
