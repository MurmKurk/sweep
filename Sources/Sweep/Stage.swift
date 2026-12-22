import AppKit
import CoreVideo
import QuartzCore
import SwiftUI
import SweepCore
import simd

/// Where everything is, for a window of this size. SwiftUI and the stage both read it, so text and prints line up.
struct Plan: Equatable {
    let size: CGSize
    static let header: CGFloat = 52
    /// The round buttons, the space above them and the space below them.
    static let disc: CGFloat = 64, gap: CGFloat = 26, foot: CGFloat = 34

    init(_ size: CGSize) { self.size = size }

    /// As big as fits.
    var card: CGRect {
        let top = Self.header + 4, rest = top + Self.gap + Self.disc + Self.foot
        let h = min(size.height - rest, (size.width - 64) / 0.8)
        return CGRect(x: (size.width - h * 0.8) / 2, y: top + (size.height - rest - h) / 2, width: h * 0.8, height: h)
    }

    /// Under the card: the bin, how big it is, the check.
    var row: CGRect {
        let w = min(size.width - 48, max(360, card.width))
        return CGRect(x: (size.width - w) / 2, y: card.maxY + Self.gap, width: w, height: Self.disc)
    }

    /// The middle of a round button.
    func disc(_ side: Side) -> CGPoint {
        CGPoint(x: side == .away ? row.minX + Self.disc / 2 : row.maxX - Self.disc / 2, y: row.midY)
    }

    /// The wall of pictures in the review. Worked out here, because the flakes must know where to go before it is drawn.
    struct Shelf: Equatable {
        static let gap: CGFloat = 18, side: CGFloat = 32, foot: CGFloat = 40
        static let top = Plan.header + 8 + 48 + 22 + 22
        let columns: Int, width: CGFloat
        var height: CGFloat { width / 0.8 }

        func frame(_ i: Int) -> CGRect {
            CGRect(x: Self.side + CGFloat(i % columns) * (width + Self.gap), y: Self.top + CGFloat(i / columns) * (height + Self.foot + Self.gap),
                   width: width, height: height)
        }
    }

    var shelf: Shelf {
        let room = size.width - 2 * Shelf.side, least = min(180, room * 0.44)
        let columns = max(1, Int((room + Shelf.gap) / (least + Shelf.gap)))
        return Shelf(columns: columns, width: (room - CGFloat(columns - 1) * Shelf.gap) / CGFloat(columns))
    }
}

/// Connects the physics, the renderer and the window. One clock drives it all, and the clock stops when nothing moves,
/// so an open window that you do not touch costs nothing.
@MainActor @Observable
final class Stage {
    @ObservationIgnored let world = World()
    @ObservationIgnored let renderer = StageRenderer()
    @ObservationIgnored fileprivate weak var view: StageView?
    @ObservationIgnored private(set) var plan = Plan(MainWindow.size)

    /// -1 all orange, 1 all blue.
    private(set) var pull = 0.0
    private(set) var shake = CGSize.zero
    /// The top card lies still in its place, so its buttons may show.
    private(set) var isStill = false
    /// The pointer is over the top card, or has it.
    fileprivate(set) var isHovered = false
    private(set) var isHeld = false
    /// Bytes of which the flakes are still in the air. The counter waits for them.
    private(set) var afloat: Int64 = 0
    /// Photos of which the flakes are still on their way to their place in the review.
    private var flying: Set<String> = []
    func isWaiting(for id: String) -> Bool { flying.contains(id) }
    /// Set while the app draws itself without a window: the picture that takes the place of the live view.
    private(set) var picture: CGImage?
    @ObservationIgnored var isOffscreen = false

    // What the rest of the app wants to know.
    @ObservationIgnored var onGrab: (() -> Void)?
    @ObservationIgnored var onThrow: ((Side, Vec2) -> Void)?
    @ObservationIgnored var onTap: (() -> Void)?
    @ObservationIgnored var onEvent: ((World.Event) -> Void)?
    /// Asked on every beat of the clock: true while a video is playing on the top card.
    @ObservationIgnored var beat: (() -> Bool)?

    func lay(out plan: Plan) {
        self.plan = plan
        world.layout(size: Vec2(plan.size.width, plan.size.height), cardCenter: Vec2(plan.card.midX, plan.card.midY),
                     cardSize: Vec2(plan.card.width, plan.card.height))
        wake()
    }

    var isInFront: Bool { view?.window?.isKeyWindow ?? false }

    /// Starts the clock. It stops by itself.
    func wake() { view?.wake() }

    /// One beat: moves the world and tells everyone who has to know. False when all is at rest.
    @discardableResult
    func advance(_ dt: Double) -> Bool {
        show(dt)
        var live = world.step(dt)
        if renderer?.fade(dt) == true { live = true }
        // The colour follows a hand at once. After a key it bursts out of its button in a few pictures, not in one.
        let held = world.top?.state == .held
        if isHeld != held { isHeld = held }
        let goal = world.pull, near = held || world.calm || abs(goal - pull) < 0.004
        let next = near ? goal : pull + (goal - pull) * (1 - exp(-dt * 26))
        if pull != next { pull = next; live = true }
        let shaken = CGSize(width: world.shake.x, height: world.shake.y)
        if shake != shaken { shake = shaken }
        if isStill != world.topIsHome { isStill = world.topIsHome }
        count()
        if live { isStale = true }
        let events = world.drainEvents()
        for event in events {
            if case .parked(let id) = event { flying.remove(id) }
            onEvent?(event)
        }
        if !events.isEmpty { tidy() }
        // A video that plays keeps the clock going, but only a new frame has to be drawn.
        return beat?() == true || live
    }
    /// Something changed since the last picture.
    @ObservationIgnored fileprivate var isStale = true

    /// Weighs what is still in the air. Also asked for the moment a card is thrown: a beat later the full number would
    /// already have flashed by.
    func count() {
        let up = world.shreds.reduce(Int64(0)) { $0 + ($1.photo.bytes > 0 && $1.target == nil ? Int64(Double($1.photo.bytes) * $1.afloat) : 0) }
            + world.prints.reduce(Int64(0)) { $0 + ($1.state == .leaving(.away) ? max(0, $1.bytes) : 0) }
        if afloat != up { afloat = up }
    }

    // MARK: Review

    func park(_ frames: [String: (center: Vec2, width: Double)]) {
        flying = Set(world.shreds.map(\.id))
        world.park(frames)
        // Out of sight means there at once.
        for case .parked(let id) in world.events { flying.remove(id) }
        wake()
    }

    func unpark(_ frames: [String: (center: Vec2, width: Double)]) {
        world.unpark(frames)
        flying = []
        wake()
    }

    /// The window itself takes the blow when something heavy hits its edge.
    func knock(_ heavy: Double) { view?.knock(heavy) }

    // MARK: The hand

    @ObservationIgnored private var trail: [(time: TimeInterval, at: Vec2)] = []
    @ObservationIgnored private var passed = false

    /// Mouse and trackpad both come through here. `moved` is measured from where the card was picked up.
    func grab(at point: Vec2, time: TimeInterval) {
        showing = nil
        world.grab(at: point)
        onGrab?()
        trail = [(time, Vec2())]
        passed = false
        wake()
    }

    func drag(_ moved: Vec2, time: TimeInterval) {
        trail.append((time, moved))
        while trail.count > 2, time - trail[0].time > 0.1 { trail.removeFirst() }
        world.drag(moved)
        let far = abs(moved.x) > World.reach
        if far != passed {
            passed = far
            if far { Haptics.tick() }
        }
        wake()
    }

    func letGo(time: TimeInterval) {
        guard let a = trail.first, let z = trail.last else { return }
        trail = []
        // Held still before letting go: no throw.
        let velocity = time - z.time <= 0.07 ? (z.at - a.at) / max(0.008, z.time - a.time) : Vec2()
        if let side = world.release(moved: z.at.x, velocity: velocity) {
            onThrow?(side, velocity)
        } else if simd_length(z.at) < 4 {
            onTap?()
        }
        wake()
    }

    // MARK: The first card shows how

    /// So many seconds into it.
    @ObservationIgnored private var showing: Double?

    /// The top card leans left and right by itself: the bin opens, the colours come in. That says it without a word.
    func showHow() {
        guard world.topIsHome, !world.calm else { return }
        world.grab(at: world.cardCenter - Vec2(0, world.cardSize.y * 0.28))
        showing = 0
        wake()
    }

    func stopShowing() {
        guard showing != nil else { return }
        showing = nil
        _ = world.release(moved: 0, velocity: Vec2())
    }

    private func show(_ dt: Double) {
        guard let time = showing else { return }
        showing = time + dt
        let lean = 1.15, both = 2 * lean + 0.15
        guard time < both else { return stopShowing() }
        let x = time < lean ? -sin(.pi * time / lean) : max(0, sin(.pi * (time - both + lean) / lean))
        world.drag(Vec2(128 * x * abs(x), 0))
    }

    // MARK: Photos

    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored var wanted: Set<String> = []

    /// Loads photos for the next cards. `source` delivers the picture.
    func warm(_ ids: [String], source: @escaping (String) async -> CGImage?) {
        wanted = Set(ids)
        for id in ids where !(renderer?.photos[id]?.isLarge ?? false) { load(id, source) }
    }

    /// Lets what was swept last time fall onto the pile, with small pictures.
    func pour(_ photos: [World.Photo], source: @escaping (String) async -> CGImage?) {
        world.pour(photos)
        count()
        for shred in world.shreds { load(shred.id, longest: StageRenderer.small, source) }
        wake()
    }

    private func load(_ id: String, longest: Int = 1800, _ source: @escaping (String) async -> CGImage?) {
        guard let renderer, loading.insert(id).inserted else { return }
        Task {
            if let image = await source(id), let texture = await renderer.upload(image, longest: longest) {
                renderer.set(texture, for: id, fade: !renderer.has(id))
                isStale = true
                wake()
            }
            loading.remove(id)
        }
    }

    /// A frame of the video on the top card.
    func show(_ frame: CVPixelBuffer, turns: Int, for id: String) {
        renderer?.set(frame, turns: turns, for: id)
        isStale = true
    }

    #if STUDIO
    /// A picture that is there at once, for the film.
    func put(_ pictures: [String: CGImage]) {
        guard let renderer else { return }
        for (id, picture) in pictures {
            if let texture = renderer.uploadNow(picture) { renderer.set(texture, for: id, fade: false) }
        }
        isStale = true
        wake()
    }
    #endif

    /// Lets go of photos that are nowhere to be seen, and keeps only a small copy of the ones in a pile.
    private func tidy() {
        guard let renderer else { return }
        world.trimKept()
        let stack = Set(world.prints.filter { $0.state != .kept }.map(\.id)).union(wanted)
        let kept = Set(world.prints.filter { $0.state == .kept }.map(\.id))
        let pile = Set(world.shreds.map(\.id))
        renderer.forget(except: stack.union(kept).union(pile))
        for id in kept.union(world.shreds.filter { $0.afloat == 0 && $0.target == nil }.map(\.id)) where !stack.contains(id) { renderer.shrink(id) }
    }

    // MARK: Without a window

    /// Moves on and draws a picture of the stage, for snapshots and the film.
    func film(_ dt: Double, dark: Bool, scale: Double) {
        if dt > 0 { advance(dt) }
        picture = renderer?.picture(world, dark: dark, scale: scale)
    }
}

// MARK: In the window

/// The stage as a SwiftUI view. It lies over the text; only the top card takes the mouse.
struct StageLayer: View {
    let stage: Stage

    var body: some View {
        if stage.isOffscreen {
            if let picture = stage.picture { Image(decorative: picture, scale: 1).resizable().allowsHitTesting(false) }
        } else {
            StageHost(stage: stage).accessibilityHidden(true)
        }
    }
}

private struct StageHost: NSViewRepresentable {
    let stage: Stage
    func makeNSView(context: Context) -> StageView { StageView(stage) }
    func updateNSView(_ view: StageView, context: Context) {}
}

/// A window that was hit: it swings out and comes back to exactly where it was.
struct Blow {
    let home: CGPoint
    private var off = Vec2(), speed = Vec2()

    init(home: CGPoint) { self.home = home }

    mutating func hit(_ heavy: Double) { speed += Vec2(-1, 0.25) * 320 * heavy.squareRoot() }

    /// Where the window is now, or nil when it is home again.
    mutating func step(_ dt: Double) -> CGPoint? {
        for _ in 0..<4 {
            speed += (off * -1500 - speed * 26) * dt / 4
            off += speed * dt / 4
        }
        if simd_length(off) < 0.3, simd_length(speed) < 12 { return nil }
        return CGPoint(x: home.x + off.x.rounded(), y: home.y + off.y.rounded())
    }
}

/// Draws the stage at the speed of the display and turns the mouse into throws.
final class StageView: NSView {
    private let stage: Stage
    private let metal = CAMetalLayer()
    private var link: CADisplayLink?
    private var last: CFTimeInterval?

    init(_ stage: Stage) {
        self.stage = stage
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        metal.device = stage.renderer?.device
        metal.pixelFormat = StageRenderer.format
        metal.colorspace = StageRenderer.colours
        metal.isOpaque = false
        metal.framebufferOnly = true
        stage.view = self
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func makeBackingLayer() -> CALayer { metal }
    override var wantsUpdateLayer: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        watchScrolling()
        guard window != nil else { return }
        let new = displayLink(target: self, selector: #selector(beat))
        new.add(to: .main, forMode: .common)
        link = new
        fit()
        wake()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        fit()
        wake()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        stage.isStale = true
        wake()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
        if size.width > 1, size.height > 1 { stage.lay(out: Plan(size)) }
        // Drawn together with the window while it changes size, so nothing stretches or lags behind.
        if inLiveResize { stage.advance(1 / 120); draw(inStep: true) } else { wake() }
    }

    private func fit() {
        let scale = window?.backingScaleFactor ?? 2
        metal.contentsScale = scale
        metal.drawableSize = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        stage.isStale = true
    }

    func wake() {
        guard let link, link.isPaused || last == nil else { return }
        last = nil
        link.isPaused = false
    }

    #if STUDIO
    private(set) var beats = 0, drawn = 0
    #endif

    @objc private func beat(_ link: CADisplayLink) {
        #if STUDIO
        beats += 1
        #endif
        let dt = last.map { link.targetTimestamp - $0 } ?? 1 / 120
        last = link.targetTimestamp
        var live = stage.advance(dt)
        if stage.isStale { draw(inStep: false) }
        if swing(min(0.034, dt)) { live = true }
        if !live {
            link.isPaused = true
            last = nil
        }
    }

    private func draw(inStep: Bool) {
        guard let renderer = stage.renderer, bounds.width > 1, bounds.height > 1 else { return }
        #if STUDIO
        drawn += 1
        #endif
        stage.isStale = false
        metal.presentsWithTransaction = inStep
        renderer.draw(stage.world, dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, to: metal, inStep: inStep)
    }

    // MARK: The blow

    private var blow: Blow?

    /// The window shudders when something heavy crashes into its edge.
    func knock(_ heavy: Double) {
        guard let window, window.isVisible, !window.styleMask.contains(.fullScreen), !window.isZoomed, !stage.world.calm, heavy > 0.05,
              NSEvent.pressedMouseButtons == 0 else { return }
        blow = blow ?? Blow(home: window.frame.origin)
        blow?.hit(heavy)
        wake()
    }

    /// True while the window still swings.
    private func swing(_ dt: Double) -> Bool {
        guard let home = blow?.home, let window else { return false }
        // Someone is moving the window: it is theirs.
        if NSEvent.pressedMouseButtons != 0 { blow = nil; return false }
        if let at = blow?.step(dt) {
            window.setFrameOrigin(at)
            return true
        }
        window.setFrameOrigin(home)
        blow = nil
        return false
    }

    // MARK: The hand

    private var start: Vec2?
    private var lastMove: (time: TimeInterval, at: Vec2)?

    private func point(_ event: NSEvent) -> Vec2 {
        let p = convert(event.locationInWindow, from: nil)
        return Vec2(p.x, p.y)
    }

    /// Everything but the top card lets the mouse through to the buttons and the text.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        return start != nil || stage.world.canGrab(Vec2(p.x, p.y)) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        let p = point(event)
        guard stage.world.canGrab(p) else { return }
        start = p
        stage.grab(at: p, time: event.timestamp)
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        stage.drag(point(event) - start, time: event.timestamp)
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        stage.letGo(time: event.timestamp)
        (stage.world.canGrab(point(event)) ? NSCursor.openHand : NSCursor.arrow).set()
    }

    /// Two fingers on the trackpad move the card too, wherever the pointer is in the window.
    private var scrolls: Any?
    private var pulled: Double?

    private func watchScrolling() {
        if let scrolls { NSEvent.removeMonitor(scrolls) }
        scrolls = nil
        guard window != nil else { return }
        scrolls = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.scroll(event) == true } ? nil : event
        }
    }

    private func scroll(_ event: NSEvent) -> Bool {
        guard event.window === window, event.hasPreciseScrollingDeltas else { return false }
        // The card goes where the fingers go, whichever way scrolling is set.
        let x = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        return swipe(Vec2(x, event.scrollingDeltaY), event.phase, time: event.timestamp)
    }

    /// True when the fingers move the card, so nothing else should scroll.
    func swipe(_ delta: Vec2, _ phase: NSEvent.Phase, time: TimeInterval) -> Bool {
        if phase == .began {
            let middle = stage.world.cardCenter
            guard start == nil, abs(delta.x) > abs(delta.y), stage.world.canGrab(middle) else { return false }
            pulled = 0
            stage.grab(at: middle, time: time)
        }
        guard let so = pulled else { return false }
        if phase == .ended || phase == .cancelled {
            pulled = nil
            stage.letGo(time: time)
        } else if !phase.isEmpty {
            pulled = so + delta.x * 1.4
            stage.drag(Vec2(so + delta.x * 1.4, 0), time: time)
        }
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = point(event), world = stage.world, over = world.canGrab(p)
        if stage.isHovered != over { stage.isHovered = over }
        if over {
            NSCursor.openHand.set()
            world.hover((p - world.cardCenter) / (world.cardSize / 2))
        } else {
            if lastMove.map({ world.canGrab($0.at) }) == true { NSCursor.arrow.set() }
            world.hover(nil)
        }
        if let lastMove, event.timestamp - lastMove.time < 0.1 {
            world.poke(at: p, velocity: (p - lastMove.at) / max(0.004, event.timestamp - lastMove.time))
        }
        lastMove = (event.timestamp, p)
        if world.isLive { stage.wake() }
    }

    override func mouseExited(with event: NSEvent) {
        stage.isHovered = false
        stage.world.hover(nil)
        stage.wake()
    }
}
