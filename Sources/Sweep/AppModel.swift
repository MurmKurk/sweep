import AppKit
import Observation
import SwiftUI
import SweepCore

/// Everything the window shows. The rules (order, filter, undo, counts) live in SweepCore's `Deck`, the physics in its
/// `World`; this class connects the two to Photos and to the screen.
///
/// The choice is made the moment you let go or press a key. The stage shows it in its own time, so quick keys never wait
/// for a card that is still flying.
///
/// Items you sweep away are only marked, and the marks are still there the next time you open the app. Nothing leaves
/// Photos until the review, where one macOS confirmation moves the whole batch to Recently Deleted.
@MainActor @Observable
final class AppModel {
    enum Phase: Equatable {
        case start
        case needsAccess(denied: Bool)
        case loading(done: Int, total: Int)
        case swiping
        case review
        case deleting
        case done(count: Int, bytes: Int64)
    }

    enum Act: Equatable { case sweep, keep, takeBack }

    private(set) var phase: Phase = .start
    private(set) var deck = Deck(items: [])
    /// Swept and kept in earlier stacks of this session, from before another order or filter was chosen.
    private(set) var sweptBefore: [Item] = []
    private(set) var keptBefore: [Item] = []
    private(set) var order: Order
    private(set) var filter: Filter = .all
    private(set) var limited = false
    /// What went wrong with the last move, for the review.
    private(set) var notice: String?
    /// The button that belongs to the key that was just used, so it can light up.
    private(set) var pressed: Side?
    /// Of the videos. The paper has its own switch in the settings.
    private(set) var sound = false
    /// File names, and whether the original is still in iCloud.
    private(set) var details: [String: MediaLoader.Details] = [:]
    private(set) var showsInfo = false

    @ObservationIgnored let stage = Stage()
    @ObservationIgnored let reel = Reel()
    @ObservationIgnored let loader = MediaLoader()
    @ObservationIgnored private let sounds = SoundBox()
    /// What you kept.
    @ObservationIgnored private let store: Store
    /// What you swept but did not move yet.
    @ObservationIgnored private let pile: Store
    @ObservationIgnored private let sizes: SizeCache
    @ObservationIgnored private var everything: [Item] = []
    @ObservationIgnored private var sinceFlush = 0
    @ObservationIgnored private var seed = UInt64.random(in: 1...UInt64.max)
    @ObservationIgnored private var queue: [Act] = []
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var presses = 0
    /// How far the review is scrolled, so the flakes know where its pictures are.
    @ObservationIgnored private var scrolled = 0.0

    init(storeURL: URL = Store.defaultURL, sizesURL: URL = SizeCache.defaultURL) {
        store = Store(url: storeURL)
        pile = Store(url: storeURL.deletingLastPathComponent().appendingPathComponent("swept.json"))
        sizes = SizeCache(url: sizesURL)
        order = Order(rawValue: UserDefaults.standard.string(forKey: Prefs.order) ?? "") ?? .biggest
        for name in [NSApplication.willTerminateNotification, NSApplication.willResignActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.save() }
            }
        }
        stage.onGrab = { [weak self] in if let self, self.isHeard { Task { [sounds = self.sounds] in await sounds.warm() } } }
        stage.onThrow = { [weak self] side, velocity in self?.play(side == .away ? .sweep : .keep, velocity) }
        stage.onTap = { [weak self] in self?.togglePlay() }
        stage.onEvent = { [weak self] in self?.heard($0) }
        stage.beat = { [weak self] in self?.showFrame() ?? false }
    }

    // MARK: Numbers for the screen

    var swept: [Item] { sweptBefore + deck.removed }
    var sweptCount: Int { sweptBefore.count + deck.removedCount }
    var sweptBytes: Int64 { sweptBefore.reduce(0) { $0 + $1.bytes } + deck.removedBytes }
    var kept: [Item] { keptBefore + deck.kept }
    var keptCount: Int { keptBefore.count + deck.keptCount }
    var canTakeBack: Bool { phase == .swiping && deck.canUndo }
    var current: Item? { deck.current }
    var isEmpty: Bool { deck.isFinished }
    var remembered: Int { store.ids.count }

    // MARK: Start

    func start() async {
        guard phase == .start else { return }
        switch Library.access() {
        case .notDetermined: ask(denied: false)
        case .denied: ask(denied: true)
        case .granted, .limited: await load()
        }
    }

    func requestAccess() async {
        if await Library.requestAccess() == .denied { ask(denied: true) } else { await load() }
    }

    func ask(denied: Bool) {
        phase = .needsAccess(denied: denied)
        dealBlanks()
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") { NSWorkspace.shared.open(url) }
    }

    private func load() async {
        phase = .loading(done: 0, total: 0)
        dealBlanks()
        let loaded = await Library.load(known: sizes.entries) { [weak self] done, total in
            Task { @MainActor in
                // A late update must not pull the screen back from the cards to the loading screen.
                guard let self, case .loading = self.phase else { return }
                self.phase = .loading(done: done, total: total)
                if total > 0 { DockProgress.set(Double(done) / Double(total)) }
            }
        }
        DockProgress.set(nil)
        sizes.replace(with: loaded.sizes)
        begin(with: loaded.items, limited: Library.access() == .limited)
    }

    /// Blank prints lie ready until the first photos are there.
    private func dealBlanks() {
        stage.world.show((0..<4).map { World.Photo(id: "blank-\($0)", bytes: 0, aspect: 0.8) }, dealing: true)
        stage.wake()
    }

    #if STUDIO
    func pretendLoading(done: Int, total: Int) {
        phase = .loading(done: done, total: total)
        dealBlanks()
    }

    func pretendDeleting() { phase = .deleting }
    #endif

    /// The library is known: put the first cards on the table.
    func begin(with items: [Item], limited: Bool = false) {
        everything = items
        self.limited = limited
        // Still there from last time, the heaviest first. When in doubt it was kept.
        sweptBefore = Deck.arrange(items.filter { pile.ids.contains($0.id) }, order: .biggest, filter: .all, hiding: store.ids)
        keptBefore = []
        deck = Deck(items: [])
        rebuildDeck()
        phase = .swiping
        deal()
        stage.pour(sweptBefore.map(photo), source: loader.thumb)
        guard !UserDefaults.standard.bool(forKey: Prefs.knowsHow) else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            if phase == .swiping, deck.decidedCount == 0 { stage.showHow() }
        }
    }

    /// Writes your choices down.
    private func save() {
        store.flush()
        pile.flush()
        sinceFlush = 0
    }

    // MARK: Order and filter

    func setOrder(_ new: Order) {
        guard new != order else { return }
        order = new
        seed = .random(in: 1...UInt64.max)
        reshuffle()
    }

    func setFilter(_ new: Filter) {
        guard new != filter else { return }
        filter = new
        reshuffle()
    }

    private func reshuffle() {
        reel.stop()
        rebuildDeck()
        guard phase == .swiping else { return }
        deal(fresh: true)
    }

    /// A new stack from everything you did not decide about yet. What was swept stays swept.
    private func rebuildDeck() {
        queue = []
        sweptBefore += deck.removed
        keptBefore += deck.kept
        let hidden = store.ids.union(sweptBefore.map(\.id))
        deck = Deck(items: Deck.arrange(everything, order: order, filter: filter, hiding: hidden, seed: seed))
    }

    // MARK: The cards

    private func photo(_ item: Item) -> World.Photo {
        World.Photo(id: item.id, bytes: max(0, item.bytes), aspect: item.pixelHeight > 0 ? Double(item.pixelWidth) / Double(item.pixelHeight) : 0.8)
    }

    /// Tells the stage which cards lie on the stack now, and gets their pictures.
    private func deal(fresh: Bool = false) {
        let items = [deck.current].compactMap { $0 } + deck.upcoming(3)
        if fresh { stage.world.liftStack() }
        stage.world.curtainGoal = 0
        stage.world.show(items.map(photo), dealing: fresh)
        stage.count()
        stage.warm(items.map(\.id), source: loader.image)
        for item in items where details[item.id] == nil {
            Task { details[item.id] = await loader.details(for: item.id) }
        }
        stage.wake()
        if let item = current, item.kind == .video, UserDefaults.standard.bool(forKey: Prefs.autoplay) { reel.start(item, loader, sound: sound) }
    }

    /// A key or a button. Presses are taken 120 ms apart, so a quick burst reads as separate throws.
    func press(_ act: Act) {
        guard phase == .swiping else { return }
        if act != .takeBack { flash(act == .sweep ? .away : .keep) }
        guard pump == nil else {
            if queue.count < 6 { queue.append(act) }
            return
        }
        play(act)
        pump = Task {
            repeat { try? await Task.sleep(for: .milliseconds(120 * Motion.slow)) } while next()
            pump = nil
        }
    }

    private func next() -> Bool {
        guard !queue.isEmpty else { return false }
        play(queue.removeFirst())
        return true
    }

    /// Does it now. The film calls this directly, on its own clock.
    func play(_ act: Act, _ velocity: Vec2? = nil) {
        guard phase == .swiping else { return }
        guard act != .takeBack else { return takeBack() }
        guard let item = deck.current else { return }
        let side: Side = act == .sweep ? .away : .keep
        reel.stop()
        stage.stopShowing()
        stage.world.throwTop(side, velocity: velocity)
        deck.decide(side == .away ? .remove : .keep)
        (side == .away ? pile : store).set(item.id, true)
        sinceFlush += 1
        if sinceFlush >= 25 { save() }
        if !UserDefaults.standard.bool(forKey: Prefs.knowsHow) { UserDefaults.standard.set(true, forKey: Prefs.knowsHow) }
        say("\(side == .away ? "Deleted" : "Kept") \(name(item))")
        deal()
    }

    /// Takes back the last choice. The card comes back from wherever it is, if need be out of pieces.
    private func takeBack() {
        guard let was = deck.lastDecision, let item = deck.undo() else { return }
        reel.stop()
        (was == .remove ? pile : store).set(item.id, false)
        stage.world.takeBack(photo(item), from: was == .remove ? .away : .keep)
        say("\(name(item)) is back")
        deal()
    }

    private func flash(_ side: Side) {
        pressed = side
        presses += 1
        let mine = presses
        Task {
            try? await Task.sleep(for: .milliseconds(140 * Motion.slow))
            if presses == mine { pressed = nil }
        }
    }

    func name(_ item: Item) -> String { details[item.id]?.name ?? kindText(item) }

    private func say(_ text: String) { AccessibilityNotification.Announcement(text).post() }

    // MARK: Keys

    /// True when the key means something here.
    func key(_ press: KeyPress) -> Bool {
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return false }
        if phase == .review {
            if press.key == .escape { leaveReview() }
            return press.key == .escape
        }
        guard phase == .swiping else { return false }
        switch press.key {
        case .leftArrow: self.press(.sweep)
        case .rightArrow: self.press(.keep)
        case .space: togglePlay()
        case "u", "U": self.press(.takeBack)
        case "i", "I": toggleInfo()
        case "m", "M": toggleSound()
        default: return false
        }
        return true
    }

    // MARK: Looking closer

    /// Space or a click: plays or pauses a video, and opens a photo to its full shape.
    func togglePlay() {
        guard phase == .swiping, let item = current else { return }
        if item.kind == .video {
            reel.toggle(item, loader, sound: sound)
        } else {
            stage.world.setOpen(!stage.world.isOpen)
        }
        stage.wake()
    }

    /// To a place in the video, 0 to 1.
    func seek(to place: Double) {
        guard phase == .swiping, let item = current, item.kind == .video else { return }
        reel.seek(item, to: place, loader, sound: sound)
        stage.wake()
    }

    func toggleInfo() {
        guard phase == .swiping else { return }
        showsInfo.toggle()
    }

    func toggleSound() { setSound(!sound) }

    func setSound(_ on: Bool) {
        guard on != sound else { return }
        sound = on
        reel.setSound(on)
    }

    /// While a video runs, its newest frame is the photo on the print.
    private func showFrame() -> Bool {
        guard let id = reel.id else { return false }
        if let frame = reel.frame() { stage.show(frame.picture, turns: frame.turns, for: id) }
        return reel.isBusy
    }

    private func heard(_ event: World.Event) {
        if case .smash(let heavy) = event { Haptics.thump(); stage.knock(heavy) }
        if case .kept = event { Haptics.tick() }
        hear(event)
    }

    private var isHeard: Bool { UserDefaults.standard.bool(forKey: Prefs.sounds) }

    private func hear(_ event: World.Event) {
        guard isHeard else { return }
        Task { [sounds] in await sounds.play(event) }
    }

    // MARK: Review

    /// The pile puts itself together again as a wall of pictures.
    func openReview() {
        guard phase == .swiping, sweptCount > 0 else { return }
        reel.stop()
        queue = []
        save()
        notice = nil
        scrolled = 0
        phase = .review
        stage.world.setOpen(false)
        stage.world.curtainGoal = 1
        stage.park(frames(swept))
    }

    /// Back to the cards: the pictures fall apart onto the pile.
    func leaveReview() {
        guard phase == .review else { return }
        phase = .swiping
        stage.unpark(frames(swept))
        deal()
    }

    /// "Keep" in the review: this one stays after all.
    func keepAfterAll(_ item: Item) {
        guard phase == .review else { return }
        if let i = sweptBefore.firstIndex(where: { $0.id == item.id }) {
            keptBefore.append(sweptBefore.remove(at: i))
        } else {
            deck.change(item.id, to: .keep)
        }
        store.set(item.id, true)
        pile.set(item.id, false)
        save()
        stage.world.keep(photo(item))
        say("Kept \(name(item))")
        if sweptCount == 0 { leaveReview() } else { retarget() }
    }

    func scrolled(to y: Double) {
        guard scrolled != y else { return }
        scrolled = y
        retarget()
    }

    /// The pictures moved while flakes were still on their way to them.
    private func retarget() {
        guard phase == .review else { return }
        for (id, frame) in frames(swept) { stage.world.retarget(id, center: frame.center, width: frame.width) }
        stage.wake()
    }

    /// Where the pictures of the review are, for the ones in sight.
    private func frames(_ items: [Item]) -> [String: (center: Vec2, width: Double)] {
        let shelf = stage.plan.shelf
        var out: [String: (center: Vec2, width: Double)] = [:]
        for (i, item) in items.enumerated() {
            let frame = shelf.frame(i).offsetBy(dx: 0, dy: -scrolled)
            if frame.minY > stage.plan.size.height { break }
            if frame.maxY > 0 { out[item.id] = (Vec2(frame.midX, frame.midY), frame.width) }
        }
        return out
    }

    // MARK: Moving to Recently Deleted

    func moveToRecentlyDeleted() async {
        guard phase == .review, sweptCount > 0 else { return }
        phase = .deleting
        notice = nil
        do {
            moved(try await Deleter.moveToRecentlyDeleted(ids: swept.map(\.id)))
        } catch Deleter.Failure.cancelled {
            phase = .review
        } catch Deleter.Failure.nothingFound {
            notice = "These are no longer in your library."
            phase = .review
        } catch Deleter.Failure.failed(let reason) {
            notice = "That didn\u{2019}t work. \(reason)"
            phase = .review
        } catch {
            notice = "That didn\u{2019}t work. \(error.localizedDescription)"
            phase = .review
        }
    }

    /// Photos took them. Everything that was swept goes up in one burst.
    func moved(_ ids: Set<String>) {
        let batch = swept, gone = batch.filter { ids.contains($0.id) }
        stage.world.burst(batch.map(photo), from: frames(batch))
        stage.wake()
        let all = Set(batch.map(\.id))
        for id in all { pile.set(id, false) }
        save()
        everything.removeAll { all.contains($0.id) }
        keptBefore = kept
        sweptBefore = []
        deck = deck.undecided
        phase = .done(count: gone.count, bytes: gone.reduce(0) { $0 + $1.bytes })
    }

    /// From the last screen back to what is left.
    func keepSweeping() {
        guard case .done = phase else { return }
        phase = .swiping
        deal(fresh: true)
    }

    /// What you kept comes back to the stack. What you swept stays on the pile.
    func showKept() {
        store.forgetAll()
        rebuildDeck()
        keptBefore = []
        stage.world.clearKept()
        guard phase == .swiping else { return }
        reel.stop()
        deal(fresh: true)
    }

    var canStartOver: Bool {
        switch phase {
        case .swiping, .review, .done: true
        default: false
        }
    }

    /// Forgets every choice, now and before.
    func startOver() {
        guard canStartOver else { return }
        reel.stop()
        store.forgetAll()
        pile.forgetAll()
        sweptBefore = []
        keptBefore = []
        notice = nil
        deck = Deck(items: [])
        rebuildDeck()
        stage.world.clear()
        phase = .swiping
        deal(fresh: true)
    }
}
