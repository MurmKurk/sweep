import XCTest
@testable import SweepCore

final class DeckTests: XCTestCase {
    private func item(_ id: String, _ kind: Item.Kind = .photo, bytes: Int64, day: Int = 1, screenshot: Bool = false) -> Item {
        Item(id: id, kind: kind, bytes: bytes, date: Date(timeIntervalSince1970: Double(day) * 86_400), isScreenshot: screenshot)
    }

    private var sample: [Item] {
        [
            item("a", .photo, bytes: 10, day: 3),
            item("b", .video, bytes: 5_000, day: 1),
            item("c", .photo, bytes: 300, day: 2, screenshot: true),
            item("d", .video, bytes: 40_000, day: 4),
        ]
    }

    func testBiggestFirst() {
        XCTAssertEqual(Deck.arrange(sample, order: .biggest, filter: .all).map(\.id), ["d", "b", "c", "a"])
    }

    func testNewestAndOldest() {
        XCTAssertEqual(Deck.arrange(sample, order: .newest, filter: .all).map(\.id), ["d", "a", "c", "b"])
        XCTAssertEqual(Deck.arrange(sample, order: .oldest, filter: .all).map(\.id), ["b", "c", "a", "d"])
    }

    func testFilters() {
        XCTAssertEqual(Deck.arrange(sample, order: .biggest, filter: .videos).map(\.id), ["d", "b"])
        XCTAssertEqual(Deck.arrange(sample, order: .biggest, filter: .photos).map(\.id), ["c", "a"])
        XCTAssertEqual(Deck.arrange(sample, order: .biggest, filter: .screenshots).map(\.id), ["c"])
    }

    func testKeptItemsStayHidden() {
        XCTAssertEqual(Deck.arrange(sample, order: .biggest, filter: .all, hiding: ["d", "a"]).map(\.id), ["b", "c"])
    }

    func testShuffleIsRepeatableAndKeepsEverything() {
        let one = Deck.arrange(sample, order: .shuffled, filter: .all, seed: 7).map(\.id)
        let two = Deck.arrange(sample, order: .shuffled, filter: .all, seed: 7).map(\.id)
        XCTAssertEqual(one, two)
        XCTAssertEqual(Set(one), ["a", "b", "c", "d"])
    }

    func testDecidingWalksTheStackAndCounts() {
        var deck = Deck(items: Deck.arrange(sample, order: .biggest, filter: .all))
        XCTAssertEqual(deck.current?.id, "d")
        deck.decide(.remove)
        deck.decide(.keep)
        deck.decide(.remove)
        XCTAssertEqual(deck.current?.id, "a")
        XCTAssertEqual(deck.removed.map(\.id), ["d", "c"])
        XCTAssertEqual(deck.removedBytes, 40_300)
        XCTAssertEqual(deck.removedCount, 2)
        XCTAssertEqual(deck.keptCount, 1)
        deck.decide(.keep)
        XCTAssertTrue(deck.isFinished)
        XCTAssertNil(deck.current)
    }

    func testUndoGivesTheCardBackAndTakesTheCountBack() {
        var deck = Deck(items: sample)
        deck.decide(.remove)
        XCTAssertEqual(deck.removedCount, 1)
        XCTAssertEqual(deck.undo()?.id, "a")
        XCTAssertEqual(deck.removedCount, 0)
        XCTAssertEqual(deck.current?.id, "a")
        XCTAssertNil(deck.undo(), "nothing left to undo")
        XCTAssertFalse(deck.canUndo)
    }

    func testDecidingPastTheEndChangesNothing() {
        var deck = Deck(items: [item("a", bytes: 1)])
        deck.decide(.remove)
        deck.decide(.remove)
        XCTAssertEqual(deck.decidedCount, 1)
    }

    func testEmptyDeckIsFinished() {
        let deck = Deck(items: [])
        XCTAssertTrue(deck.isFinished)
    }

    func testUpcomingStopsAtTheEnd() {
        var deck = Deck(items: sample)
        XCTAssertEqual(deck.upcoming(2).map(\.id), ["b", "c"])
        deck.decide(.keep); deck.decide(.keep); deck.decide(.keep)
        XCTAssertEqual(deck.upcoming(5).count, 0)
    }

    /// "Keep" in the review changes a choice that was made long ago.
    func testAChoiceCanBeChangedLater() {
        var deck = Deck(items: Deck.arrange(sample, order: .biggest, filter: .all))
        deck.decide(.remove); deck.decide(.remove)
        deck.change("d", to: .keep)
        XCTAssertEqual(deck.removed.map(\.id), ["b"])
        XCTAssertEqual(deck.kept.map(\.id), ["d"])
        XCTAssertEqual(deck.current?.id, "c")
        deck.change("a", to: .remove) // not decided yet, so there is nothing to change
        XCTAssertEqual(deck.removedCount, 1)
        XCTAssertEqual(deck.lastDecision, .remove)
    }

    func testAfterMovingOnlyTheRestIsLeft() {
        var deck = Deck(items: Deck.arrange(sample, order: .biggest, filter: .all))
        deck.decide(.remove); deck.decide(.keep)
        XCTAssertEqual(deck.undecided.items.map(\.id), ["c", "a"])
        XCTAssertFalse(deck.undecided.canUndo)
        deck.decide(.keep); deck.decide(.keep)
        XCTAssertTrue(deck.undecided.isFinished)
    }

    func testFormatting() {
        XCTAssertEqual(Format.bytes(0), "0 GB")
        XCTAssertEqual(Format.bytes(400), "1 KB")
        XCTAssertEqual(Format.bytes(734_000), "734 KB")
        XCTAssertEqual(Format.bytes(3_140_000), "3.1 MB")
        XCTAssertEqual(Format.bytes(9_949_999), "9.9 MB")
        XCTAssertEqual(Format.bytes(9_950_000), "10 MB")
        XCTAssertEqual(Format.bytes(999_499_999), "999 MB")
        XCTAssertEqual(Format.bytes(999_500_000), "1.00 GB")
        XCTAssertEqual(Format.bytes(4_820_000_000), "4.82 GB")
        XCTAssertEqual(Format.bytes(99_994_999_999), "99.99 GB")
        XCTAssertEqual(Format.bytes(123_456_000_000), "123.5 GB")
        // A number that counts up keeps the unit of where it is going.
        XCTAssertEqual(Format.bytes(0, like: 4_820_000_000), "0.00 GB")
        XCTAssertEqual(Format.bytes(120_000, like: 3_140_000), "0.1 MB")
        XCTAssertEqual(Format.duration(184), "3:04")
        XCTAssertEqual(Format.duration(3729), "1:02:09")
    }
}

final class StoreTests: XCTestCase {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("sweep-test-\(UUID().uuidString)/kept.json")
    }

    func testChoicesSurviveARestart() {
        let url = tempURL()
        let store = Store(url: url)
        store.set("a", true)
        store.set("b", true)
        store.set("b", false)
        store.flush()
        XCTAssertEqual(Store(url: url).ids, ["a"])
    }

    func testNothingIsWrittenWhenNothingChanged() {
        let url = tempURL()
        let store = Store(url: url)
        store.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testForgetAllClearsTheFile() {
        let url = tempURL()
        let store = Store(url: url)
        store.set("a", true)
        store.flush()
        store.forgetAll()
        XCTAssertEqual(Store(url: url).ids, [])
    }

    func testBrokenFileStartsEmpty() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(Store(url: url).ids, [])
    }
}

final class SizeCacheTests: XCTestCase {
    func testSizesSurviveARestartAndOldItemsDropOut() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-test-\(UUID().uuidString)/sizes.json")
        let cache = SizeCache(url: url)
        cache.replace(with: ["a": .init(modified: 1, bytes: 10), "b": .init(modified: 2, bytes: 20)])
        XCTAssertEqual(SizeCache(url: url).entries["b"]?.bytes, 20)
        cache.replace(with: ["a": .init(modified: 1, bytes: 10)])
        XCTAssertEqual(Set(SizeCache(url: url).entries.keys), ["a"])
    }

    func testBrokenFileStartsEmpty() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-test-\(UUID().uuidString)/sizes.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: url)
        XCTAssertTrue(SizeCache(url: url).entries.isEmpty)
    }
}
