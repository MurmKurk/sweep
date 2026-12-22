#if STUDIO
import AppKit
import SwiftUI
import SweepCore

/// `Sweep --check <photos>`: uses the app with a mouse and a keyboard, in a window that is never on the screen.
@MainActor
enum Check {
    private static var failed = 0, studio: Studio!, clock = ProcessInfo.processInfo.systemUptime
    private static var model: AppModel { studio.model }
    private static var world: World { studio.model.stage.world }

    static func run(photos: String) async {
        let source = Studio.folder(photos)
        func fresh(_ size: CGSize = CGSize(width: 1200, height: 780), first: Bool = false, again: Bool = false) async {
            studio = again ? Studio(size, live: true, folder: studio.folder, picture: source) : Studio(size, first: first, live: true, picture: source)
            await studio.open()
            studio.window.makeKey()
            studio.window.makeFirstResponder(studio.window.contentView)
            await studio.rest(0.2)
        }

        print("- the card in your hand")
        await fresh()
        let card = model.stage.plan.card, middle = CGPoint(x: card.midX, y: card.midY - 40)
        expect("the card is under the mouse", hit(middle) is StageView, "\(hit(middle).map { "\(type(of: $0))" } ?? "nothing")")
        await drag(middle, by: CGVector(dx: -60, dy: 10), seconds: 0.4, hold: 0.2)
        expect("a small pull springs back", model.deck.decidedCount == 0)
        await studio.run(1)
        await drag(middle, by: CGVector(dx: -220, dy: 10), seconds: 0.4, hold: 0.2)
        expect("a long pull to the left sweeps", model.sweptCount == 1 && model.deck.decidedCount == 1)
        await studio.run(1)
        await drag(middle, by: CGVector(dx: 90, dy: 0), seconds: 0.08, hold: 0)
        expect("a flick to the right keeps", model.keptCount == 1, "\(model.keptCount)")
        await studio.run(1)

        print("- two fingers on the trackpad")
        let stageView = hit(middle) as? StageView, kept = model.keptCount
        clock += 1
        _ = stageView?.swipe(Vec2(4, 1), .began, time: clock)
        for _ in 0..<12 { clock += 1.0 / 60; _ = stageView?.swipe(Vec2(14, 0), .changed, time: clock); model.stage.advance(1 / 60) }
        _ = stageView?.swipe(Vec2(), .ended, time: clock + 0.01)
        expect("a swipe to the right keeps", model.keptCount == kept + 1)
        await studio.run(1)
        model.play(.takeBack)
        await studio.run(1)
        clock += 1
        expect("scrolling up and down does not touch the card", stageView?.swipe(Vec2(1, 9), .began, time: clock) == false && world.top?.state != .held)

        await studio.run(8)
        expect("at rest the clock stops", !model.stage.advance(1 / 120))

        print("- buttons")
        let plan = model.stage.plan
        await click(CGPoint(x: sortX - 38, y: 26))
        expect("Undo", model.keptCount == 0 && model.deck.decidedCount == 1, "\(model.keptCount) \(model.deck.decidedCount)")
        await studio.run(1)
        await click(plan.disc(.away))
        expect("the bin", model.sweptCount == 2, "\(model.sweptCount)")
        await studio.run(1.5)
        await click(plan.disc(.keep))
        expect("the check", model.keptCount == 1)
        await studio.run(1.5)

        print("- keys")
        let before = (model.sweptCount, model.keptCount)
        await key(123, NSLeftArrowFunctionKey); await studio.run(1.2)
        expect("left sweeps", model.sweptCount == before.0 + 1, "\(model.sweptCount)")
        await key(124, NSRightArrowFunctionKey); await studio.run(1.2)
        expect("right keeps", model.keptCount == before.1 + 1, "\(model.keptCount)")
        await key(32, "u"); await studio.run(1.2)
        expect("U takes back", model.keptCount == before.1)
        await key(34, "i"); expect("I shows info", model.showsInfo); await key(34, "i")
        await key(46, "m"); expect("M turns sound on", model.sound); await key(46, "m")
        for _ in 0..<3 { sendKey(123, NSLeftArrowFunctionKey) }
        await studio.rest(0.6)
        expect("three quick presses all count", model.sweptCount == before.0 + 3 || model.isEmpty, "\(model.sweptCount)")
        await studio.run(2)

        print("- on the card")
        await fresh()
        await click(CGPoint(x: card.minX + 14 + 20, y: card.maxY - 14 - 20))
        expect("the play button gets the click", model.reel.isPlaying || model.reel.failed || model.reel.isWaiting, "\(model.reel.isPlaying) \(model.reel.failed)")
        await studio.rest(0.3)
        model.reel.stop()
        model.reel.pretend("ocean", place: 0.1, playing: true)
        await studio.rest(0.6)
        await click(CGPoint(x: card.maxX - 14 - 19, y: card.maxY - 14 - 20))
        expect("the speaker turns the sound on", model.sound)
        model.setSound(false)
        await click(CGPoint(x: card.midX, y: card.maxY - 14 - 20))
        expect("a click on the bar jumps there", (model.reel.place ?? 0) > 0.3, "\(model.reel.place ?? -1)")
        for _ in 0..<4 { model.play(.keep); await studio.run(0.8) }
        await click(middle)
        await studio.run(1)
        expect("a click opens a photo", world.isOpen)
        await click(middle)
        expect("and closes it", !world.isOpen)

        print("- review")
        model.play(.sweep); await studio.run(1)
        model.play(.sweep); await studio.run(3)
        await click(CGPoint(x: plan.size.width - 14 - binWidth / 2, y: 26))
        expect("the bin at the top opens the review", model.phase == .review)
        await studio.run(3, settle: 0.5)
        let shelf = plan.shelf, first = shelf.frame(0)
        await click(CGPoint(x: first.maxX - 15, y: first.maxY + 8 + 16))
        expect("Keep in the review", model.sweptCount == 1 && model.phase == .review, "\(model.sweptCount) \(model.phase)")
        await studio.rest(0.5)
        await click(CGPoint(x: 86 + 18, y: 26))
        expect("the arrow goes back", model.phase == .swiping, "\(model.phase)")
        await studio.run(2)
        model.openReview(); await studio.run(2, settle: 0.4)
        await key(53, 27)
        expect("Escape too", model.phase == .swiping, "\(model.phase)")
        await studio.run(2)

        print("- quit halfway and come back")
        func quit() { NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil) }
        await fresh()
        model.play(.sweep)
        expect("the counter waits for the paper from the start", model.sweptBytes == model.stage.afloat, "\(model.sweptBytes) \(model.stage.afloat)")
        await studio.run(1); model.play(.keep); await studio.run(1); model.play(.sweep); await studio.run(1); model.play(.sweep); model.play(.takeBack)
        let was = model.swept.map(\.id)
        quit()
        await fresh(again: true)
        expect("what you swept is still on the pile", model.swept.map(\.id) == was && was.count == 2 && world.shreds.count == 2, "\(model.swept.map(\.id)) \(world.shreds.count)")
        expect("and is not on the stack, nor what you kept", model.deck.items.count == Studio.design.count - 3, "\(model.deck.items.count)")
        await studio.run(4)
        expect("the counter ran up", model.stage.afloat == 0 && model.sweptBytes > 0)
        model.showKept()
        expect("showing what you kept leaves the pile alone", model.sweptCount == 2 && model.deck.items.count == Studio.design.count - 2, "\(model.sweptCount) \(model.deck.items.count)")
        model.openReview(); await studio.run(3, settle: 0.4)
        expect("the pile comes together in the review", model.phase == .review && was.allSatisfy { !model.stage.isWaiting(for: $0) })
        model.keepAfterAll(model.swept[0]); await studio.rest(0.3)
        quit()
        await fresh(again: true)
        expect("kept after all stays kept", model.swept.map(\.id) == Array(was.dropFirst()), "\(model.swept.map(\.id))")
        model.openReview(); await studio.run(1)
        model.moved(Set(model.swept.map(\.id)))
        quit()
        await fresh(again: true)
        expect("what has moved is off the pile", model.sweptCount == 0 && world.shreds.isEmpty)
        model.play(.sweep); await studio.run(1); model.startOver()
        quit()
        await fresh(again: true)
        expect("starting over forgets everything", model.sweptCount == 0 && model.remembered == 0 && model.deck.items.count == Studio.design.count)

        print("- 600 things in any order")
        await anything(source)

        print("- the very first time")
        await fresh(first: true)
        await studio.rest(1.8)
        await studio.run(0.57)
        expect("the card leans to the bin", model.stage.pull < -0.2, "\(model.stage.pull)")
        await studio.run(1.3)
        expect("then to the check", model.stage.pull > 0.2, "\(model.stage.pull)")
        await studio.run(3)
        expect("and lies still again, nothing chosen", world.topIsHome && model.deck.decidedCount == 0 && !model.stage.advance(1 / 120))
        model.stage.showHow()
        await studio.run(0.5)
        await key(123, NSLeftArrowFunctionKey); await studio.run(3)
        expect("a key in the middle of it counts", model.sweptCount == 1 && world.topIsHome)
        expect("and next time it knows", UserDefaults.standard.bool(forKey: Prefs.knowsHow))

        print("- small window")
        await fresh(CGSize(width: 480, height: 640))
        let small = model.stage.plan
        await drag(CGPoint(x: small.card.midX, y: small.card.midY), by: CGVector(dx: -200, dy: 0), seconds: 0.3, hold: 0.1)
        expect("swiping works", model.sweptCount == 1)
        print(failed == 0 ? "all good" : "\(failed) FAILED")
    }

    /// Whatever you do, every photo is in exactly one place: on the stack, swept, kept, or moved.
    private static func anything(_ source: @escaping (String, Int) -> CGImage?) async {
        let items = (0..<90).map { (n: Int) -> Item in
            let video = n % 3 == 0, megabytes = Int64(n * 7919 % 4000), day = Date(timeIntervalSince1970: Double(n) * 86_400)
            return Item(id: "m\(n)", kind: video ? .video : .photo, bytes: megabytes * 1_000_000, date: day, duration: video ? 30 : 0, pixelWidth: 3000, pixelHeight: 4000)
        }
        var seed: UInt64 = 22, trouble = "", moved: Set<String> = [], orders = Order.allCases.makeIterator()
        func roll(_ n: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int((seed >> 33) % UInt64(n)) }
        func open(_ folder: URL?) async {
            studio = folder.map { Studio(live: true, folder: $0, picture: source) } ?? Studio(live: true, picture: source)
            UserDefaults.standard.set(true, forKey: Prefs.knowsHow)
            model.begin(with: items.filter { !moved.contains($0.id) })
        }
        /// Kept in an earlier run, so not counted now but not on the stack either.
        var before: Set<String> = []
        func look(_ act: String) {
            let swept = Set(model.swept.map(\.id)), kept = Set(model.kept.map(\.id)), left = Set(model.deck.undecided.items.map(\.id))
            let places = [swept, kept, left, moved, before]
            if places.reduce(0, { $0 + $1.count }) != items.count || places.reduce(Set(), { $0.union($1) }).count != items.count { trouble += "\n    after \(act): \(places.map(\.count))" }
            if model.sweptCount != swept.count || model.keptCount != kept.count { trouble += "\n    after \(act): counted twice" }
            if model.phase == .swiping, let top = world.top, top.id != model.current?.id { trouble += "\n    after \(act): \(top.id) on top instead of \(model.current?.id ?? "nothing")" }
        }
        await open(nil)
        for _ in 0..<600 where trouble.isEmpty {
            let act = roll(24)
            switch act {
            case 0...7: model.play(.sweep)
            case 8...11: model.play(.keep)
            case 12...14: model.play(.takeBack)
            case 15: model.openReview()
            case 16: model.leaveReview()
            case 17: if model.phase == .review, let item = model.swept.randomElement() { model.keepAfterAll(item) }
            case 18: if model.phase == .review, roll(4) == 0 { moved.formUnion(model.swept.map(\.id)); model.moved(Set(model.swept.map(\.id))) }
            case 19: model.keepSweeping()
            case 20: if let order = orders.next() { model.setOrder(order) } else { orders = Order.allCases.makeIterator() }
            case 21: model.toggleInfo(); model.togglePlay()
            case 22: if roll(3) == 0 { model.showKept(); before = [] }
            default:
                guard roll(5) == 0 else { break }
                before.formUnion(model.kept.map(\.id))
                let swept = Set(model.swept.map(\.id))
                NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
                await open(studio.folder)
                if Set(model.swept.map(\.id)) != swept { trouble += "\n    the pile changed while the app was closed" }
            }
            for _ in 0..<roll(20) { model.stage.advance(1 / 60) }
            look("act \(act)")
        }
        expect("every photo is in exactly one place", trouble.isEmpty, trouble)
        model.leaveReview(); model.keepSweeping()
        if model.showsInfo { model.toggleInfo() }
        model.reel.stop()
        await studio.run(14, settle: 0.3)
        expect("and it all comes to rest", !model.stage.advance(1 / 120))
    }

    /// The bin at the top is as wide as what stands in it.
    private static var binWidth: CGFloat {
        NSAttributedString(string: Format.bytes(model.sweptBytes), attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)]).size().width + 17 + 7 + 30
    }
    /// The middle of the sort button.
    private static var sortX: CGFloat { model.stage.plan.size.width - 14 - 18 - (model.sweptCount > 0 ? binWidth + 10 : 0) }

    private static func expect(_ what: String, _ ok: Bool, _ found: String = "") {
        if !ok { failed += 1 }
        print("  \(ok ? "ok    " : "FAILED") \(what)\(ok ? "" : " (found: \(found), mouse on \(under.map { "\(type(of: $0))" } ?? "nothing"))")")
    }

    /// From the top left of the window, like everything on the stage.
    private static func flip(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: studio.window.frame.height - p.y) }

    private static func hit(_ p: CGPoint) -> NSView? {
        guard let frame = studio.window.contentView?.superview else { return nil }
        return frame.hitTest(frame.convert(flip(p), from: nil))
    }

    private static func send(_ type: NSEvent.EventType, _ p: CGPoint) {
        guard let event = NSEvent.mouseEvent(with: type, location: flip(p), modifierFlags: [], timestamp: clock, windowNumber: studio.window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { return }
        // A window that is not on the screen does not pass mouse events on, so they go straight to the view that AppKit finds there.
        if type == .leftMouseDown { under = hit(p) }
        switch type {
        case .leftMouseDown: under?.mouseDown(with: event)
        case .leftMouseDragged: under?.mouseDragged(with: event)
        default: under?.mouseUp(with: event)
        }
    }
    private static var under: NSView?

    private static func click(_ p: CGPoint) async {
        clock += 0.5
        send(.leftMouseDown, p)
        await studio.rest(0.05)
        clock += 0.05
        send(.leftMouseUp, p)
        await studio.rest(0.15)
    }

    private static func drag(_ from: CGPoint, by way: CGVector, seconds: Double, hold: Double) async {
        clock += 0.5
        send(.leftMouseDown, from)
        let steps = max(2, Int(seconds * 60))
        for i in 1...steps {
            clock += seconds / Double(steps)
            let u = Double(i) / Double(steps)
            send(.leftMouseDragged, CGPoint(x: from.x + way.dx * u, y: from.y + way.dy * u))
            model.stage.advance(1 / 60)
        }
        clock += hold
        send(.leftMouseUp, CGPoint(x: from.x + way.dx, y: from.y + way.dy))
        await studio.rest(0.05)
    }

    private static func key(_ code: UInt16, _ character: Any) async {
        sendKey(code, character)
        await studio.rest(0.2)
    }

    private static func sendKey(_ code: UInt16, _ character: Any) {
        let text = (character as? String) ?? (character as? Int).flatMap { UnicodeScalar($0) }.map { String(Character($0)) } ?? ""
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            clock += 0.03
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: code == 123 || code == 124 ? [.numericPad, .function] : [], timestamp: clock,
                                               windowNumber: studio.window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                                               isARepeat: false, keyCode: code) else { continue }
            studio.window.sendEvent(event)
        }
    }
}
#endif
