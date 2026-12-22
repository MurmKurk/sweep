import Foundation
import simd

public typealias Vec2 = SIMD2<Double>
public typealias Vec3 = SIMD3<Double>

public enum Side: Double, Sendable { case away = -1, keep = 1 }

/// How heavy a file feels, 0 to 1. One number drives everything that should feel like gigabytes: how far a print lags
/// behind the hand, how hard the window shakes, how many flakes it breaks into and how low it sounds.
public func heft(_ bytes: Int64) -> Double { min(1, Double(max(0, bytes)) / 4_820_000_000) }

/// The physics of the window: prints on springs, and the flakes a swept print breaks into.
///
/// No UI and no clock of its own. `step(_:)` moves everything a little further, and the same steps always give the same
/// result. That makes it testable, and it lets the app film itself one exact frame at a time.
///
/// Units are points and seconds, y points down, angles are in degrees for prints and radians for flakes.
public final class World {

    // MARK: Prints

    /// One photo as a sheet of paper.
    public struct Print {
        public enum State: Equatable, Sendable {
            case stack(Int)     // waiting, 0 is on top
            case held
            case leaving(Side)
            case kept
        }

        public let id: String
        public let bytes: Int64
        public let heft: Double
        /// Width divided by height of the whole photo. The card shows a 4:5 crop of it.
        public let aspect: Double
        public internal(set) var state: State
        /// Middle of the print, measured from the middle of an untouched top card.
        public internal(set) var pos = Vec2()
        public internal(set) var vel = Vec2()
        public internal(set) var angle = 0.0
        var spin = 0.0
        /// Turned around the vertical and the horizontal axis.
        public internal(set) var yaw = 0.0
        public internal(set) var pitch = 0.0
        public internal(set) var scale = 1.0
        /// How the paper bows: the height at `q` is `xx·qx² + 2·xy·qx·qy + yy·qy²`, q from the grip in half heights.
        public internal(set) var curl = Vec3()
        var curlVel = Vec3()
        /// Where it is held, -0.5 to 0.5 across the print.
        public internal(set) var grip = Vec2()
        /// 0 lies on the table, 1 is in your hand.
        public internal(set) var lift = 0.0
        /// 0 is the 4:5 crop, 1 the whole photo.
        public internal(set) var open = 0.0
        var openVel = 0.0
        public internal(set) var alpha = 1.0
        var age = 0.0
        var wait = 0.0
        var spot: Pose?
        var slot = 0

        init(_ photo: Photo, state: State) {
            id = photo.id
            bytes = photo.bytes
            heft = SweepCore.heft(photo.bytes)
            aspect = photo.aspect
            self.state = state
        }

        var photo: Photo { Photo(id: id, bytes: bytes, aspect: aspect) }
        var depth: Int? { if case .stack(let k) = state { k } else { nil } }
    }

    struct Pose { var pos = Vec2(), angle = 0.0, scale = 1.0 }

    /// What the stage needs to know about an item to print it.
    public struct Photo: Sendable {
        public let id: String
        public let bytes: Int64
        public let aspect: Double
        public init(id: String, bytes: Int64, aspect: Double) {
            self.id = id
            self.bytes = bytes
            self.aspect = aspect > 0 ? aspect : 0.8
        }
    }

    // MARK: Flakes

    public struct Flake {
        public enum State: UInt8, Sendable {
            case ride    // still part of a sheet that is running into the wall
            case fly, rest
            case back    // on its way to its own place in a print or a thumbnail
            case parked  // in the thumbnail; the picture itself is shown instead
            case out     // blown out of the window
        }

        public let cell: SIMD2<Int32>
        /// Its place on the print, from the middle.
        public let home: Vec2
        public internal(set) var state: State
        public internal(set) var pos: Vec2
        public internal(set) var z = 0.0
        public internal(set) var angle = 0.0
        /// It tumbles by `tumble` around a line in the direction `axis`.
        public internal(set) var axis = 0.0
        public internal(set) var tumble = 0.0
        public internal(set) var scale = 1.0
        /// 0 while the edges still touch, 1 when the torn paper shows.
        public internal(set) var tear = 0.0
        public internal(set) var shade = 0.0
        var vel = Vec2(), vz = 0.0, spin = 0.0, roll = 0.0
        var light = false            // floats down instead of dropping
        var bounces = 0
        var column = 0, height = 0.0, load = 0.0
        var clock = 0.0, bow = 0.0
        var from = Pose(), fromTumble = 0.0, fromZ = 0.0
        var goal = 13.5
    }

    /// All flakes of one print.
    public struct Shred {
        public let photo: Photo
        public var id: String { photo.id }
        public let cols: Int, rows: Int
        /// Size of the print when it broke, so the flakes fit together exactly.
        public let size: Vec2
        /// Middle of every flake, column by column within each row, from the middle of the print.
        public let seeds: [Vec2]
        /// The box around every flake, from its own middle, so the graphics card only looks where there is paper.
        public let boxes: [Box]
        public internal(set) var flakes: [Flake]
        /// The sheet that carries the flakes that did not hit the wall yet.
        public internal(set) var carrier: Print?
        /// Where the flakes come together: a thumbnail, or nil for the top of the stack.
        public internal(set) var target: (center: Vec2, scale: Double)?
        /// They landed once, so the counter has them. Falling again changes nothing.
        var counted = false
        /// The share of the flakes that still has to land. The few scraps that float down do not count.
        public var afloat: Double {
            counted ? 0 : Double(flakes.lazy.filter { $0.state == .ride || ($0.state == .fly && !$0.light) }.count) / Double(cols * rows)
        }
        /// On its way back to the top of the stack.
        var isReturning: Bool { target == nil && flakes.contains { $0.state == .back } }
    }

    public enum Event: Equatable, Sendable {
        case whoosh
        case smash(Double)       // how heavy
        case thud(Double)
        case kept(String)
        case reformed(String)
        case parked(String)
    }

    // MARK: State

    public private(set) var size = Vec2(1200, 780)
    /// Middle and size of an untouched top card.
    public private(set) var cardCenter = Vec2(600, 290)
    public private(set) var cardSize = Vec2(374, 468)

    public private(set) var prints: [Print] = []
    public private(set) var shreds: [Shred] = []
    public private(set) var events: [Event] = []
    /// How far the colours run in: -1 all orange, 1 all blue.
    public private(set) var pull = 0.0
    public private(set) var shake = Vec2()
    /// 1 hides the prints, for the review and the last screen.
    public private(set) var curtain = 0.0
    public var curtainGoal = 0.0
    /// Reduce Motion: everything is in its place at once.
    public var calm = false
    public private(set) var isLive = false

    /// The cards on the stack, the top one first.
    private var order: [String] = []
    private var hand: (target: Vec2, low: Double)?
    private var hover: Vec2?
    private var tremor = 0.0, tremorClock = 0.0
    private var sinceThrow = 10.0
    private var heap = [Double](repeating: 0, count: 700)
    /// The pile sinks through the floor once it is high enough, so it never fills the window.
    public private(set) var sunk = 0.0
    private var rng = SplitMix64(seed: 7)

    public static let column = 6.0
    /// Pull a card this far, or let go this fast, and it leaves.
    public static let reach = 150.0, flick = 650.0
    /// At this share of the width the colour is all the way in.
    public static let span = 0.36

    public init() {}

    private func rnd() -> Double { Double(rng.next() >> 11) / 9007199254740992 }

    public func drainEvents() -> [Event] {
        defer { events.removeAll(keepingCapacity: true) }
        return events
    }

    public func layout(size: Vec2, cardCenter: Vec2, cardSize: Vec2) {
        guard size != self.size || cardCenter != self.cardCenter || cardSize != self.cardSize else { return }
        self.size = size
        self.cardCenter = cardCenter
        self.cardSize = cardSize
        for i in prints.indices where prints[i].state == .kept { settleKept(i) }
        for s in shreds.indices {
            for f in shreds[s].flakes.indices where shreds[s].flakes[f].state == .rest {
                shreds[s].flakes[f].pos.y = size.y - shreds[s].flakes[f].height + sunk
            }
        }
        isLive = true
    }

    var narrow: Bool { size.x < 760 }

    /// The messy stack: every card a little off.
    static func home(_ depth: Int) -> Pose {
        let k = min(depth, 3)
        return Pose(pos: Vec2([0, 5, -7, 0][k], Double(k) * 5), angle: [0, 2.6, -3.4, 1.5][k], scale: 1 - Double(k) * 0.018)
    }

    /// Size of a print on the stage before scaling: the 4:5 crop, or on its way to the whole photo.
    public func size(of print: Print) -> Vec2 {
        let open = max(0, print.open)
        guard open > 0 else { return cardSize }
        let box = Vec2(max(cardSize.x, size.x - 80), cardSize.y)
        let whole = box.x / box.y > print.aspect ? Vec2(box.y * print.aspect, box.y) : Vec2(box.x, box.x / print.aspect)
        return cardSize + (whole - cardSize) * open
    }

    // MARK: The stack

    /// Tells the stage which cards lie on the stack, the top one first.
    public func show(_ photos: [Photo], dealing: Bool = false) {
        let ids = photos.map(\.id)
        order = ids
        let taken = Set(prints.compactMap { ids.contains($0.id) ? nil : $0.depth })
        prints.removeAll { $0.depth != nil && !ids.contains($0.id) }
        for (k, photo) in photos.enumerated() {
            if let i = prints.firstIndex(where: { $0.id == photo.id }) {
                if prints[i].depth != nil { prints[i].state = .stack(k) }
                continue
            }
            if shreds.contains(where: { $0.id == photo.id && $0.isReturning }) { continue }
            var new = Print(photo, state: .stack(k))
            let home = Self.home(k)
            new.pos = home.pos; new.angle = home.angle; new.scale = home.scale
            if dealing, !calm {
                new.pos.y -= size.y * 0.5 + cardSize.y
                new.angle += (rnd() - 0.5) * 50
                new.wait = Double(photos.count - 1 - k) * 0.09
            } else {
                // It fades in under the stack, unless it takes the place of another card.
                new.alpha = calm || taken.contains(k) ? 1 : 0
            }
            prints.append(new)
        }
        isLive = true
    }

    public var top: Print? { prints.first { $0.state == .stack(0) || $0.state == .held } }

    /// The top card lies still in its place, so its buttons can show.
    public var topIsHome: Bool {
        guard let top, top.state == .stack(0) else { return false }
        return abs(top.pos.x) < 3 && abs(top.pos.y) < 3 && abs(top.angle) < 1 && abs(top.scale - 1) < 0.02 && top.open < 0.01
    }

    private func topIndex() -> Int? { prints.firstIndex { $0.state == .stack(0) || $0.state == .held } }

    // MARK: The hand

    /// True if there is a card at this point that can be picked up.
    public func canGrab(_ point: Vec2) -> Bool {
        guard curtain < 0.5, let i = topIndex() else { return false }
        let q = local(point, on: prints[i])
        let half = size(of: prints[i]) / 2
        return abs(q.x) <= half.x && abs(q.y) <= half.y
    }

    /// A point on the stage in the coordinates of a print, ignoring the slight turn in space.
    private func local(_ point: Vec2, on print: Print) -> Vec2 {
        let d = point - cardCenter - print.pos, a = -print.angle * .pi / 180
        return Vec2(d.x * cos(a) - d.y * sin(a), d.x * sin(a) + d.y * cos(a)) / max(0.1, print.scale)
    }

    public func grab(at point: Vec2) {
        guard let i = topIndex() else { return }
        let q = local(point, on: prints[i]) / size(of: prints[i])
        prints[i].grip = Vec2(min(0.5, max(-0.5, q.x)), min(0.5, max(-0.5, q.y)))
        prints[i].state = .held
        hand = (prints[i].pos, q.y > 0 ? -1 : 1)
        grabbedAt = prints[i].pos
        hover = nil
        isLive = true
    }

    private var grabbedAt = Vec2()

    /// The hand moved this far since it picked the card up. Up and down it resists more and more.
    public func drag(_ moved: Vec2) {
        guard hand != nil else { return }
        let ay = abs(moved.y)
        let y = (moved.y < 0 ? -1.0 : 1.0) * (ay < 90 ? ay * 0.8 : 72 + 46 * log(1 + (ay - 90) / 58))
        hand?.target = grabbedAt + Vec2(moved.x, y)
        isLive = true
    }

    /// Lets go. Returns the side the card goes to, or nil when it springs back.
    public func release(moved: Double, velocity: Vec2) -> Side? {
        guard hand != nil else { return nil }
        hand = nil
        guard let i = topIndex() else { return nil }
        prints[i].state = .stack(0)
        isLive = true
        let fast = abs(velocity.x) > Self.flick && abs(moved) > 24
        if abs(moved) > Self.reach || fast { return (fast ? velocity.x : moved) < 0 ? .away : .keep }
        prints[i].vel = velocity
        return nil
    }

    /// The pointer is over the top card, -1 to 1 from its middle. It tips a little towards you there.
    public func hover(_ at: Vec2?) {
        guard !calm, hover != at else { return }
        hover = at
        isLive = true
    }

    /// Shows the whole photo instead of the crop.
    public private(set) var isOpen = false
    public func setOpen(_ open: Bool) {
        isOpen = open
        if calm, let i = topIndex() { prints[i].open = open ? 1 : 0 }
        isLive = true
    }

    // MARK: Leaving and coming back

    /// Throws the top card to a side. Without a velocity it is a key press: a firm throw with a little lift.
    public func throwTop(_ side: Side, velocity: Vec2? = nil) {
        // Thrown again before it had put itself together: then it is together now.
        if topIndex() == nil, let s = shreds.firstIndex(where: \.isReturning) { reform(s) }
        guard let i = topIndex() else { return }
        hand = nil
        hover = nil
        isOpen = false
        var p = prints[i]
        p.state = .leaving(side)
        p.age = 0
        p.spot = nil
        p.alpha = 1
        p.wait = 0
        p.vel = velocity.map { Vec2(abs($0.x) > 300 ? $0.x : side.rawValue * 900, $0.y * 0.6) } ?? Vec2(side.rawValue * 1500, -160)
        p.spin = side.rawValue * 40 + p.angle * 4
        prints[i] = p
        // Quick key presses do not flash the whole window.
        pull = side.rawValue * max(sinceThrow < 0.3 ? 0.5 : 0.9, abs(pull))
        sinceThrow = 0
        events.append(.whoosh)
        isLive = true
        if calm { land(p, side) }
    }

    /// Reduce Motion: the card is gone at once and its flakes lie in the pile.
    private func land(_ print: Print, _ side: Side) {
        prints.removeAll { $0.id == print.id }
        pull = 0
        if side == .away {
            shatter(print)
            settleNow()
        } else if !narrow {
            var p = print
            p.state = .kept
            p.slot = nextSlot()
            prints.append(p)
            settleKept(prints.count - 1)
        }
    }

    /// Lets everything that flies come to rest without showing it.
    public func settleNow() {
        for _ in 0..<900 where shreds.contains(where: { $0.flakes.contains { $0.state != .rest && $0.state != .parked } }) {
            stepFlakes(1 / 60)
        }
        tremor = 0
        shake = Vec2()
    }

    /// As many flakes as can fall at once without a hitch.
    static let poured = 2600

    /// What was swept last time falls onto the pile again, the first ones first. Past `poured` flakes the rest would only
    /// lie under the floor.
    public func pour(_ photos: [Photo]) {
        var room = Self.poured
        for photo in photos {
            let grid = Self.grid(photo.bytes)
            room -= grid.cols * grid.rows
            guard room >= 0 else { break }
            shatter(Print(photo, state: .leaving(.away)), quietly: true)
            let s = shreds.count - 1
            shreds[s].carrier = nil
            for f in shreds[s].flakes.indices {
                var b = shreds[s].flakes[f]
                b.state = .fly
                b.tear = 1
                b.scale = b.goal * Double(shreds[s].cols) / shreds[s].size.x
                b.pos = Vec2(size.x * 0.2 * rnd() * rnd(), -30 - size.y * 1.4 * rnd())
                b.vel = Vec2(0, 300 * rnd())
                toss(&b, 0.6)
                shreds[s].flakes[f] = b
            }
        }
        if calm { settleNow() }
        isLive = true
    }

    /// Takes the kept pile off the table.
    public func clearKept() {
        prints.removeAll { $0.state == .kept }
        isLive = true
    }

    /// Brings a card back to the top of the stack from wherever it is: in flight, on the kept pile, or in pieces.
    public func takeBack(_ photo: Photo, from side: Side) {
        isLive = true
        if let s = shreds.firstIndex(where: { $0.id == photo.id }) {
            if calm { dropShred(photo.id); return show([photo] + stackPhotos(without: photo.id)) }
            shreds[s].target = nil
            shreds[s].carrier = nil
            for f in shreds[s].flakes.indices { sendHome(&shreds[s].flakes[f], delay: rnd() * 0.2, bow: 260) }
            slump()
            pull = -0.35
            events.append(.whoosh)
            return
        }
        if let i = prints.firstIndex(where: { $0.id == photo.id }) {
            var p = prints.remove(at: i)
            p.state = .stack(0)
            p.spot = nil
            prints.append(p)
        } else {
            var p = Print(photo, state: .stack(0))
            if !calm {
                p.pos = Vec2(side.rawValue * (size.x / 2 + 300), -40)
                p.angle = side.rawValue * 16
            }
            prints.append(p)
        }
        if !calm { pull = side.rawValue * 0.3 }
    }

    private func stackPhotos(without id: String) -> [Photo] {
        prints.compactMap { p in p.depth.map { ($0, p.photo) } }.sorted { $0.0 < $1.0 }.map(\.1).filter { $0.id != id }
    }

    /// Straight onto the kept pile, for something that is kept after all.
    public func keep(_ photo: Photo) {
        dropShred(photo.id)
        prints.removeAll { $0.id == photo.id }
        guard !narrow else { return }
        var p = Print(photo, state: .kept)
        p.slot = nextSlot()
        prints.append(p)
        settleKept(prints.count - 1)
    }

    /// Forgets the flakes of one item.
    public func dropShred(_ id: String) {
        guard let s = shreds.firstIndex(where: { $0.id == id }) else { return }
        shreds.remove(at: s)
        slump()
        if calm { settleNow() }
        isLive = true
    }

    public func hasShred(_ id: String) -> Bool { shreds.contains { $0.id == id } }

    /// Takes the cards off the table, so another stack can be dealt. The piles stay.
    public func liftStack() {
        prints.removeAll { $0.state != .kept && $0.depth != nil || $0.state == .held }
        hand = nil
        isOpen = false
        isLive = true
    }

    /// Empties the stage.
    public func clear() {
        prints = []
        shreds = []
        hand = nil
        isOpen = false
        heap = heap.map { _ in 0 }
        sunk = 0
        pull = 0
        isLive = true
    }

    // MARK: Review and done

    /// The pile flies up and every photo puts itself together in its thumbnail. Items without a frame wait out of sight.
    public func park(_ frames: [String: (center: Vec2, width: Double)]) {
        var n = 0.0
        let stagger = min(0.07, 0.7 / Double(max(1, frames.count)))
        for s in shreds.indices {
            let id = shreds[s].id
            shreds[s].carrier = nil
            shreds[s].counted = true
            guard !calm, let frame = frames[id] else {
                for f in shreds[s].flakes.indices { raise(&shreds[s].flakes[f]); shreds[s].flakes[f].state = .parked }
                events.append(.parked(id))
                continue
            }
            shreds[s].target = (frame.center, frame.width / shreds[s].size.x)
            for f in shreds[s].flakes.indices { sendHome(&shreds[s].flakes[f], delay: 0.02 + n * stagger + rnd() * 0.16, bow: 200) }
            n += 1
        }
        heap = heap.map { _ in 0 }
        sunk = 0
        if n > 0 { events.append(.whoosh) }
        isLive = true
    }

    /// The thumbnails moved while the flakes were still on their way.
    public func retarget(_ id: String, center: Vec2, width: Double) {
        guard let s = shreds.firstIndex(where: { $0.id == id }), shreds[s].target != nil else { return }
        shreds[s].target = (center, width / shreds[s].size.x)
    }

    /// Back to the cards: every thumbnail bursts and falls back onto the pile.
    public func unpark(_ frames: [String: (center: Vec2, width: Double)]) {
        lay(frames)
        for s in shreds.indices {
            for f in shreds[s].flakes.indices {
                shreds[s].flakes[f].state = .fly
                shreds[s].flakes[f].bounces = 0
                shreds[s].flakes[f].tear = 1
                shreds[s].flakes[f].vel = Vec2(-200 - 900 * rnd(), -260 - 620 * rnd())
                toss(&shreds[s].flakes[f], 0.8)
            }
        }
        if calm {
            for s in shreds.indices {
                for f in shreds[s].flakes.indices {
                    shreds[s].flakes[f].pos = Vec2(size.x * 0.1 * (1 + rnd()), size.y * 0.5)
                    shreds[s].flakes[f].vel = Vec2()
                }
            }
            settleNow()
        } else if !shreds.isEmpty {
            events.append(.smash(0.12))
        }
        isLive = true
    }

    /// Puts parked flakes exactly where their thumbnails are.
    private func lay(_ frames: [String: (center: Vec2, width: Double)]) {
        for s in shreds.indices {
            let frame = frames[shreds[s].id]
            for f in shreds[s].flakes.indices {
                raise(&shreds[s].flakes[f])
                if let frame {
                    let k = frame.width / shreds[s].size.x
                    shreds[s].flakes[f].pos = frame.center + shreds[s].flakes[f].home * k
                    shreds[s].flakes[f].scale = k
                    shreds[s].flakes[f].angle = 0
                    shreds[s].flakes[f].tumble = 0
                    shreds[s].flakes[f].z = 0
                }
            }
            shreds[s].target = nil
        }
        heap = heap.map { _ in 0 }
        sunk = 0
    }

    /// Everything that was swept goes up in one burst and out of the window.
    public func burst(_ photos: [Photo], from frames: [String: (center: Vec2, width: Double)]) {
        lay(frames)
        guard !calm else { shreds = []; return }
        let big = max(20, size.x * 0.03)
        // Very many items: the burst stays a burst, not a wall.
        let shown = photos.prefix(24)
        shreds.removeAll { shred in !shown.contains { $0.id == shred.id } }
        for photo in shown {
            if !shreds.contains(where: { $0.id == photo.id }) {
                var p = Print(photo, state: .leaving(.away))
                p.pos = Vec2(size.x * rnd() * 0.5, size.y) - cardCenter
                p.scale = 0.3
                shatter(p, quietly: true)
            }
        }
        for s in shreds.indices {
            shreds[s].carrier = nil
            shreds[s].target = nil
            for f in shreds[s].flakes.indices {
                var b = shreds[s].flakes[f]
                b.state = .out
                b.tear = 1
                b.goal = big * (0.5 + 1.3 * rnd() * rnd())
                b.vel = Vec2(180 + (rnd() - 0.25) * size.x * 1.25,
                             -size.y * (1.15 + 2.1 * rnd()) * max(0.12, min(1, b.pos.y / size.y)).squareRoot())
                toss(&b, 1)
                shreds[s].flakes[f] = b
            }
        }
        quake(24)
        events.append(.smash(1))
        isLive = true
    }

    // MARK: Breaking

    /// How many flakes a print breaks into: from 63 for a small photo to 252 for the heaviest video.
    public static func grid(_ bytes: Int64) -> (cols: Int, rows: Int) {
        let n = 60 + 200 * pow(heft(bytes), 0.6)
        let cols = Int((n * 0.8).squareRoot().rounded())
        return (cols, Int((Double(cols) * 1.25).rounded()))
    }

    /// From here on the print is flakes. They still move as one sheet; each one breaks loose when it hits the wall.
    private func shatter(_ print: Print, quietly: Bool = false, grid: (cols: Int, rows: Int)? = nil) {
        let (cols, rows) = grid ?? Self.grid(print.bytes)
        let sheet = size(of: print), cell = sheet / Vec2(Double(cols), Double(rows))
        var seeds: [Vec2] = [], flakes: [Flake] = []
        for y in 0..<rows {
            for x in 0..<cols {
                let at = Vec2(Double(x) + 0.5 + (rnd() - 0.5) * 0.62, Double(y) + 0.5 + (rnd() - 0.5) * 0.62) * cell - sheet / 2
                seeds.append(at)
                flakes.append(Flake(cell: SIMD2(Int32(x), Int32(y)), home: at, state: .ride, pos: Vec2()))
            }
        }
        var shred = Shred(photo: print.photo, cols: cols, rows: rows, size: sheet, seeds: seeds, boxes: Self.boxes(seeds, cols, rows, sheet), flakes: flakes)
        shred.carrier = print
        shred.carrier?.age = 0
        for f in shred.flakes.indices { follow(&shred.flakes[f], print) }
        shreds.removeAll { $0.id == print.id }
        shreds.append(shred)
        guard !quietly else { return }
        quake(4 + 15 * print.heft.squareRoot())
        events.append(.smash(print.heft))
    }

    public struct Box: Sendable { public var low: Vec2, high: Vec2 }

    /// A flake is every place that is closer to its own middle than to that of a neighbour.
    static func boxes(_ seeds: [Vec2], _ cols: Int, _ rows: Int, _ sheet: Vec2) -> [Box] {
        let half = sheet / 2
        var shape: [Vec2] = [], cut: [Vec2] = []
        return seeds.indices.map { i in
            let own = seeds[i], column = i % cols, row = i / cols
            shape = [-half, Vec2(half.x, -half.y), half, Vec2(-half.x, half.y)]
            for y in max(0, row - 1)...min(rows - 1, row + 1) {
                for x in max(0, column - 1)...min(cols - 1, column + 1) where x != column || y != row {
                    // Keep what is on our side of the line halfway.
                    let other = seeds[y * cols + x], way = other - own, middle = (own + other) / 2
                    cut.removeAll(keepingCapacity: true)
                    for k in shape.indices {
                        let a = shape[k], b = shape[k + 1 == shape.count ? 0 : k + 1], da = simd_dot(a - middle, way), db = simd_dot(b - middle, way)
                        if da <= 0 { cut.append(a) }
                        if (da <= 0) != (db <= 0) { cut.append(a + (b - a) * (da / (da - db))) }
                    }
                    swap(&shape, &cut)
                }
            }
            return Box(low: shape.reduce(own, simd_min) - own, high: shape.reduce(own, simd_max) - own)
        }
    }

    /// Where a point of a print is in space, with the direction the paper faces there. `p` is measured from its middle.
    public func surface(_ p: Vec2, on print: Print) -> (at: Vec3, normal: Vec3) {
        let sheet = size(of: print), half = sheet.y / 2
        let q = (p - print.grip * sheet) / half
        let bent = Vec2(print.curl.x * q.x + print.curl.y * q.y, print.curl.y * q.x + print.curl.z * q.y)
        let rise = simd_dot(q, bent)
        let flat = (p - bent * rise * (2.0 / 3) * half) * print.scale
        let a = print.angle * .pi / 180, t = print.yaw * .pi / 180, b = print.pitch * .pi / 180
        func turn(_ v: Vec3) -> Vec3 {
            let r = Vec3(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a), v.z)
            let y = Vec3(r.x * cos(t) + r.z * sin(t), r.y, -r.x * sin(t) + r.z * cos(t))
            return Vec3(y.x, y.y * cos(b) - y.z * sin(b), y.y * sin(b) + y.z * cos(b))
        }
        let at = turn(Vec3(flat.x, flat.y, rise * half * print.scale))
        let normal = turn(simd_normalize(Vec3(-2 * bent.x, -2 * bent.y, 1)))
        return (at + Vec3(cardCenter.x + print.pos.x, cardCenter.y + print.pos.y, print.lift * 26), normal)
    }

    /// Keeps a flake in its place on a moving sheet, tilted like the paper under it.
    private func follow(_ f: inout Flake, _ sheet: Print) {
        let (at, n) = surface(f.home, on: sheet)
        f.pos = Vec2(at.x, at.y)
        f.z = at.z
        f.angle = sheet.angle * .pi / 180
        f.scale = sheet.scale
        let slope = (n.x * n.x + n.y * n.y).squareRoot()
        // Turning around the axis (-n.y, n.x) takes a flat flake to this normal.
        f.axis = slope > 1e-6 ? atan2(n.x, -n.y) : 0
        f.tumble = atan2(slope, n.z)
    }

    /// Hits the wall and flies off with part of the speed of the throw.
    private func breakLoose(_ f: inout Flake, speed: Double, sheet: Vec2) {
        let q = min(3600, max(1300, abs(speed))), u = rnd()
        f.state = .fly
        f.vel = Vec2(q * (0.04 + 0.42 * u * u) * (rnd() < 0.22 ? -0.4 : 1), f.home.y / sheet.y * 1500 - 420 + (rnd() - 0.5) * 1100)
        toss(&f, 1)
        f.light = rnd() < 0.06
    }

    private func toss(_ f: inout Flake, _ force: Double) {
        f.spin = (rnd() - 0.5) * 18 * force
        f.roll = (rnd() - 0.5) * 30 * force
        f.vz = (rnd() - 0.35) * 900 * force
        if abs(f.tumble) < 0.05 { f.axis = rnd() * .pi }
    }

    /// Lifts a flake off the pile, so it can fly again.
    private func raise(_ f: inout Flake) {
        guard f.state == .rest else { return }
        unload(f)
        f.pos.y = size.y - f.height + sunk
        f.state = .fly
    }

    private func unload(_ f: Flake) {
        guard f.state == .rest else { return }
        spread(f, -f.load)
    }

    private func sendHome(_ f: inout Flake, delay: Double, bow: Double) {
        raise(&f)
        f.from = Pose(pos: f.pos, angle: remainder(f.angle, 2 * .pi), scale: f.scale)
        f.fromTumble = remainder(f.tumble, 2 * .pi)
        f.fromZ = f.z
        f.clock = -delay
        f.bow = (rnd() - 0.5) * bow
        f.state = .back
    }

    private func quake(_ force: Double) { if !calm { tremor = max(tremor, force) } }

    // MARK: Time

    /// Moves everything `dt` seconds further. False when nothing moves any more, so the caller can stop its clock.
    @discardableResult
    public func step(_ dt: Double) -> Bool {
        let dt = min(0.034, max(0.0005, dt))
        var live = false
        sinceThrow += dt
        if stepPrints(dt) { live = true }
        if stepFlakes(dt) { live = true }

        if hand != nil, let i = topIndex() {
            pull = max(-1, min(1, prints[i].pos.x / (size.x * Self.span)))
            live = true
        } else if pull != 0 {
            pull *= exp(-dt * 4.6)
            if abs(pull) < 0.004 || calm { pull = 0 }
            live = true
        }
        if curtain != curtainGoal {
            let step = calm ? 1 : dt / 0.2
            curtain = curtain < curtainGoal ? min(curtainGoal, curtain + step) : max(curtainGoal, curtain - step)
            live = true
        }
        if tremor > 0.3 {
            tremorClock += dt
            if tremorClock >= 1.0 / 61 {
                tremorClock = 0
                shake = Vec2(rnd() - 0.5, rnd() - 0.5) * 2 * tremor
            }
            tremor *= exp(-dt * 8)
            live = true
        } else if tremor > 0 {
            tremor = 0
            shake = Vec2()
            live = true
        }
        isLive = live
        return live
    }

    private static func spring(_ x: inout Double, _ v: inout Double, to goal: Double, _ k: Double, _ c: Double, _ dt: Double) {
        let n = max(1, (dt * 240).rounded(.up)), h = dt / n
        for _ in 0..<Int(n) {
            v += ((goal - x) * k - v * c) * h
            x += v * h
        }
    }

    private static func ease(_ x: inout Double, to goal: Double, _ rate: Double, _ dt: Double) { x += (goal - x) * (1 - exp(-dt * rate)) }

    private func stepPrints(_ dt: Double) -> Bool {
        var live = false
        var smashed: [Print] = [], gone: Set<String> = []
        for i in prints.indices {
            var p = prints[i]
            p.age += dt
            let before = p.vel
            switch p.state {
            case .kept:
                if p.alpha < 1 { p.alpha = min(1, p.alpha + dt * 5); live = true }

            case .held:
                live = true
                guard let hand else { break }
                // The heavier the file, the later it follows.
                let f = calm ? 1 : 1 - exp(-dt * (48 - 27 * pow(max(0.06, p.heft), 0.7)))
                let was = p.pos
                p.pos += (hand.target - p.pos) * f
                p.vel = (p.pos - was) / dt
                p.angle = max(-20, min(20, p.pos.x / 17 * hand.low))
                if calm { p.angle = 0 }
                Self.ease(&p.scale, to: calm ? 1 : 1.03, 13, dt)
                Self.ease(&p.yaw, to: calm ? 0 : max(-26, min(26, p.vel.x / 60)), 12, dt)
                Self.ease(&p.pitch, to: calm ? 0 : max(-14, min(14, -p.vel.y / 90)), 12, dt)
                Self.ease(&p.lift, to: calm ? 0 : 1, 12, dt)
                p.alpha = 1

            case .leaving(let side):
                live = true
                Self.ease(&p.lift, to: 1, 10, dt)
                Self.ease(&p.pitch, to: 0, 8, dt)
                Self.ease(&p.open, to: 0, 18, dt)
                if side == .keep, !narrow {
                    if p.spot == nil { p.slot = nextSlot() }
                    let spot = keptSpot(p.slot)
                    p.spot = spot
                    // Past its place it is slowed down, or it would shoot out of the window.
                    for a in 0..<2 {
                        let past = p.pos[a] > spot.pos[a]
                        Self.spring(&p.pos[a], &p.vel[a], to: spot.pos[a], past ? 260 : 95, past ? 30 : 13, dt)
                    }
                    Self.ease(&p.scale, to: spot.scale, 8.5, dt)
                    Self.ease(&p.angle, to: spot.angle, 9.5, dt)
                    Self.ease(&p.yaw, to: p.age < 0.3 ? 34 : 0, 9.5, dt)
                    let there = abs(spot.pos.x - p.pos.x) < 9 && abs(p.vel.x) < 260 && p.scale < spot.scale * 1.25
                    if there || p.age > 1.1 {
                        p.state = .kept
                        p.pos = spot.pos; p.angle = spot.angle; p.scale = spot.scale; p.vel = Vec2()
                        p.yaw = 0; p.lift = 0; p.curl = Vec3(); p.curlVel = Vec3(); p.open = 0
                        quake(3 + 8 * p.heft.squareRoot())
                        events.append(.thud(p.heft))
                        events.append(.kept(p.id))
                    }
                } else {
                    let d = side.rawValue
                    p.vel.x += (d * max(abs(p.vel.x), 2400) - p.vel.x) * (1 - exp(-dt * 7))
                    p.vel.y += 500 * dt
                    p.pos += p.vel * dt
                    p.angle += p.spin * dt
                    Self.ease(&p.yaw, to: d * 30, 8, dt)
                    if side == .away {
                        if cardCenter.x + p.pos.x < size(of: p).x * 0.5 * p.scale { smashed.append(p); gone.insert(p.id) }
                    } else if cardCenter.x + p.pos.x > size.x + cardSize.x {
                        gone.insert(p.id)
                    }
                }

            case .stack(let k):
                if p.wait > 0 { p.wait -= dt; live = true; break }
                let home = Self.home(k)
                let tip = k == 0 ? (hover ?? Vec2()) : Vec2()
                let goalYaw = tip.x * 3.2, goalPitch = tip.y * -2.4
                Self.spring(&p.pos.x, &p.vel.x, to: home.pos.x, 190, 21, dt)
                Self.spring(&p.pos.y, &p.vel.y, to: home.pos.y, 190, 21, dt)
                Self.spring(&p.angle, &p.spin, to: home.angle, 190, 21, dt)
                Self.ease(&p.scale, to: home.scale, 14, dt)
                Self.ease(&p.yaw, to: goalYaw, 9, dt)
                Self.ease(&p.pitch, to: goalPitch, 9, dt)
                Self.ease(&p.lift, to: 0, 10, dt)
                let goalOpen = k == 0 && isOpen ? 1.0 : 0
                Self.spring(&p.open, &p.openVel, to: goalOpen, 210, 25, dt)
                if p.alpha < 1 { p.alpha = min(1, p.alpha + dt * 6) }
                let rest = abs(p.vel.x) + abs(p.vel.y) + abs(p.spin) + abs(home.pos.x - p.pos.x) + abs(home.pos.y - p.pos.y)
                    + abs(home.angle - p.angle) + abs(home.scale - p.scale) * 100 + abs(goalYaw - p.yaw) + abs(goalPitch - p.pitch)
                    + (abs(goalOpen - p.open) + abs(p.openVel)) * 100 + simd_length(p.curl) * 100 + simd_length(p.curlVel) * 10
                if calm || (rest < 0.08 && p.alpha >= 1 && p.lift < 0.01) {
                    p.pos = home.pos; p.angle = home.angle; p.scale = home.scale
                    p.vel = Vec2(); p.spin = 0; p.yaw = calm ? 0 : goalYaw; p.pitch = calm ? 0 : goalPitch; p.lift = 0
                    p.open = goalOpen; p.openVel = 0; p.curl = Vec3(); p.curlVel = Vec3(); p.alpha = 1
                } else {
                    live = true
                }
            }
            if !calm, p.state != .kept { bow(&p, before, dt) }
            prints[i] = p
        }
        if !gone.isEmpty { prints.removeAll { gone.contains($0.id) } }
        for p in smashed { shatter(p); live = true }
        return live
    }

    /// Air and its own mass bend the paper. Light prints flap, heavy ones hardly.
    private func bow(_ p: inout Print, _ before: Vec2, _ dt: Double) {
        let force = (p.vel - before) / dt * 0.000045 + p.vel * 0.00021
        let strength = simd_length(force)
        let floppy = 0.36 - 0.16 * p.heft.squareRoot()
        var goal = Vec3()
        if strength > 1e-6, p.lift > 0.02 {
            let d = force / strength, m = floppy * strength / (1 + strength) * 1.6
            goal = Vec3(d.x * d.x, d.x * d.y, d.y * d.y) * m
        }
        let k = 420 + 500 * p.heft, c = 13 + 9 * p.heft
        for a in 0..<3 {
            var x = p.curl[a], v = p.curlVel[a]
            Self.spring(&x, &v, to: goal[a], k, c, dt)
            p.curl[a] = max(-0.4, min(0.4, x))
            p.curlVel[a] = v
        }
    }

    // MARK: The kept pile

    /// The next free place on the kept pile. A print that is taken back gives its place away again.
    private func nextSlot() -> Int { (prints.filter { $0.state == .kept || $0.spot != nil }.map(\.slot).max() ?? -1) + 1 }

    /// Small prints on one pile in the corner at the right, dropped at slightly different angles.
    private func keptSpot(_ slot: Int) -> Pose {
        let n = slot % 4
        return Pose(pos: size - Vec2(80 + [0, 5, -3, 3][n], 88 + [0, -3, 2, 4][n]) - cardCenter, angle: [-7, 4, -3, 8][n], scale: 88 / cardSize.x)
    }

    private func settleKept(_ i: Int) {
        let spot = keptSpot(prints[i].slot)
        prints[i].pos = spot.pos
        prints[i].angle = spot.angle
        prints[i].scale = spot.scale
        prints[i].yaw = 0; prints[i].pitch = 0; prints[i].lift = 0; prints[i].open = 0
        prints[i].alpha = narrow ? 0 : 1
    }

    /// Only the last few prints on the kept pile can be seen; the ones under them are let go.
    public func trimKept(to count: Int = 8) {
        let kept = prints.filter { $0.state == .kept }.map(\.id)
        guard kept.count > count else { return }
        let old = Set(kept.dropLast(count))
        prints.removeAll { old.contains($0.id) }
    }

    // MARK: Flakes in motion

    @discardableResult
    private func stepFlakes(_ dt: Double) -> Bool {
        guard !shreds.isEmpty else { return false }
        var live = false
        let w = size.x, h = size.y
        var finished: [Int] = [], empty = false

        for s in shreds.indices {
            var riding = false, homing = false, arrived = true, alive = false
            let sheet = shreds[s].size, cell = sheet.x / Double(shreds[s].cols)
            let target = shreds[s].target
            let center = target?.center ?? cardCenter, goalScale = target?.scale ?? 1
            let span = target == nil ? 0.46 : 0.58

            if var c = shreds[s].carrier {
                c.vel.x = min(c.vel.x, -1500)
                c.pos += c.vel * dt
                c.angle += c.spin * dt
                c.age += dt
                shreds[s].carrier = c
            }
            let carrier = shreds[s].carrier

            shreds[s].flakes.withUnsafeMutableBufferPointer { flakes in
                for i in flakes.indices {
                    switch flakes[i].state {
                    case .rest:
                        alive = true
                        if flakes[i].clock < 1 {  // the last bit of falling over
                            live = true
                            flakes[i].clock = min(1, flakes[i].clock + dt * 4)
                            let e = 1 - pow(1 - flakes[i].clock, 3)
                            flakes[i].tumble = flakes[i].fromTumble + (flakes[i].roll - flakes[i].fromTumble) * e
                            flakes[i].z = flakes[i].fromZ * (1 - e)
                            flakes[i].scale = flakes[i].from.scale + (flakes[i].goal / cell - flakes[i].from.scale) * e
                        }
                        continue
                    case .parked:
                        alive = true
                        continue
                    case .ride:
                        alive = true
                        live = true
                        guard let carrier else { flakes[i].state = .fly; continue }
                        follow(&flakes[i], carrier)
                        // The cracks run ahead of the crash: hairlines at first, open tears near the wall.
                        let reached = min(1, max(0, (carrier.age * 5200 - flakes[i].pos.x) / 90))
                        flakes[i].tear = max(flakes[i].tear, reached * (0.18 + 0.82 * exp(-max(0, flakes[i].pos.x) / 130)))
                        if flakes[i].pos.x < cell * 0.35 || carrier.age > 2.5 {
                            breakLoose(&flakes[i], speed: carrier.vel.x, sheet: sheet)
                        } else {
                            riding = true
                        }
                        continue
                    case .back:
                        alive = true
                        live = true
                        homing = true
                        flakes[i].clock += dt
                        let u = max(0, min(1, flakes[i].clock / span)), e = u * u * (3 - 2 * u), arc = sin(e * .pi)
                        let from = flakes[i].from, goal = center + flakes[i].home * goalScale
                        flakes[i].pos = from.pos + (goal - from.pos) * e + Vec2(arc * flakes[i].bow, -arc * 90)
                        flakes[i].angle = from.angle * (1 - e)
                        flakes[i].tumble = flakes[i].fromTumble * (1 - e)
                        flakes[i].z = flakes[i].fromZ * (1 - e) + arc * 140
                        flakes[i].scale = from.scale + (goalScale - from.scale) * e
                        flakes[i].tear = min(1, (1 - e) * 5)
                        flakes[i].shade *= exp(-dt * 9)
                        if u < 1 { arrived = false }
                        continue
                    case .fly, .out:
                        break
                    }

                    alive = true
                    live = true
                    var b = flakes[i]
                    b.tear = min(1, b.tear + dt * 14)
                    if b.light, b.state != .out {  // a scrap that swings down on the air
                        b.vel.y += 2300 * dt
                        b.vel.y = min(b.vel.y, 210 + 60 * sin(b.tumble))
                        b.vel.x += (cos(b.tumble * 0.5) * 190 - b.vel.x) * (1 - exp(-dt * 3))
                        b.roll += (4.2 - b.roll) * (1 - exp(-dt * 2))
                    } else {
                        b.vel.y += 2300 * dt
                        b.vel.x *= exp(-dt * 0.8)
                    }
                    b.pos += b.vel * dt
                    b.angle += b.spin * dt
                    b.tumble += b.roll * dt
                    b.z += b.vz * dt
                    b.vz += (-b.z * 34 - b.vz * 4) * dt
                    if b.state == .out {
                        b.scale += (b.goal / cell - b.scale) * (1 - exp(-dt * 5))
                        if b.pos.y > h + 80 { b.goal = -1; empty = true }
                        flakes[i] = b
                        continue
                    }
                    b.scale += (b.goal / cell - b.scale) * (1 - exp(-dt * 4.5))
                    if b.pos.x < 4 { b.pos.x = 4; b.vel.x = abs(b.vel.x) * 0.5 }
                    if b.pos.x > w * 0.20 { b.vel.x -= (b.pos.x - w * 0.20) * 26 * dt }
                    let column = max(0, min(heap.count - 1, Int(b.pos.x / Self.column)))
                    if b.vel.y > 0, b.pos.y >= h - heap[column] + sunk {
                        if b.pos.x > w * 0.27, b.bounces < 6 {
                            b.bounces += 1
                            b.pos.y = h - 2
                            b.vel = Vec2(-240 - 300 * rnd(), b.vel.y * -0.42)
                        } else {
                            settle(&b)
                        }
                    }
                    flakes[i] = b
                }
            }
            if !riding { shreds[s].carrier = nil }
            if !shreds[s].counted, shreds[s].afloat == 0 { shreds[s].counted = true }
            if homing && arrived { finished.append(s) }
            if !alive { empty = true }
        }

        for s in finished.reversed() {
            let shred = shreds[s]
            if shred.target != nil {
                for f in shreds[s].flakes.indices { shreds[s].flakes[f].state = .parked }
                events.append(.parked(shred.id))
                events.append(.thud(0.02))
                continue
            }
            reform(s)
            quake(7)
            events.append(.thud(max(0.1, heft(shred.photo.bytes))))
        }
        if empty {
            for s in shreds.indices { shreds[s].flakes.removeAll { $0.state == .out && $0.goal < 0 } }
            shreds.removeAll { $0.flakes.isEmpty }
        }
        if sink(dt) { live = true }
        return live
    }

    /// The flakes are one sheet again.
    private func reform(_ s: Int) {
        let photo = shreds.remove(at: s).photo
        var p = Print(photo, state: .stack(order.firstIndex(of: photo.id) ?? 0))
        p.scale = 1.09
        p.lift = 0.6
        prints.append(p)
        events.append(.reformed(photo.id))
    }

    /// Finds a place on the pile: roll down to the lower side until the slope is gentle enough to stay.
    private func settle(_ b: inout Flake) {
        let last = Int(size.x * 0.42 / Self.column)
        var k = max(0, min(last, Int(b.pos.x / Self.column)))
        func height(_ q: Int) -> Double {
            q < 0 || q > last ? 1e9 : (heap[max(0, q - 1)] + heap[q] + heap[q + 1]) / 3
        }
        for _ in 0..<120 {
            let here = height(k), left = height(k - 2), right = height(k + 2)
            let lower = min(left, right)
            guard here - lower > 6 else { break }
            k += left < right || (left == right && rnd() < 0.5) ? -1 : 1
        }
        let s = b.goal
        b.load = s * s * 0.40 / (4 * Self.column)
        b.pos.x = (Double(k) + rnd()) * Self.column
        b.height = height(k) + s * 0.32
        b.pos.y = size.y - b.height + sunk
        b.column = k
        b.state = .rest
        b.light = false
        b.shade = rnd()
        // It falls flat, mostly with the photo up, a little tilted by what lies under it.
        let turns = (b.tumble / .pi).rounded(), up = Int(turns) % 2 == 0
        b.fromTumble = b.tumble
        b.fromZ = b.z
        b.from.scale = b.scale
        b.roll = (up || rnd() < 0.3 ? turns : turns + 1) * .pi + (rnd() - 0.5) * 1.5
        b.clock = 0
        spread(b, b.load)
    }

    /// Resting flakes without anything under them, now that others left the pile. The rest make the new pile.
    private func slump() {
        var lying: [(s: Int, f: Int)] = []
        for s in shreds.indices { for f in shreds[s].flakes.indices where shreds[s].flakes[f].state == .rest { lying.append((s, f)) } }
        lying.sort { shreds[$0.s].flakes[$0.f].height < shreds[$1.s].flakes[$1.f].height }
        // What sank through the floor still carries the pile.
        let floor = max(0, sunk - 40)
        heap = heap.map { _ in floor }
        for (s, f) in lying {
            var b = shreds[s].flakes[f]
            let k = b.column, under = (heap[max(0, k - 1)] + heap[k] + heap[k + 1]) / 3
            if b.height - b.goal * 0.32 - under > b.goal {
                b.state = .fly
                b.vel = Vec2((rnd() - 0.5) * 60, 0)
                b.bounces = 6
                toss(&b, 0.25)
                shreds[s].flakes[f] = b
            } else {
                spread(b, b.load)
            }
        }
    }

    private func spread(_ f: Flake, _ load: Double) {
        for (j, part) in zip(f.column - 2...f.column + 2, [0.5, 1, 1, 1, 0.5]) where heap.indices.contains(j) { heap[j] = max(0, heap[j] + load * part) }
    }

    /// Lets the pile sink when it gets too high, and forgets what is under the floor.
    private func sink(_ dt: Double) -> Bool {
        // In a narrow window it has to stay clear of the text.
        let limit = min(size.y * 0.36, size.x * 0.26), high = (heap.max() ?? 0) - sunk
        guard high > limit else { return false }
        sunk += (high - limit) * (1 - exp(-dt * 6)) + 0.02
        for s in shreds.indices {
            for f in shreds[s].flakes.indices where shreds[s].flakes[f].state == .rest {
                shreds[s].flakes[f].pos.y = size.y - shreds[s].flakes[f].height + sunk
            }
            shreds[s].flakes.removeAll { $0.state == .rest && $0.height < sunk - 40 }
        }
        shreds.removeAll { $0.flakes.isEmpty }
        return true
    }

    /// The pointer moves through the pile: loose flakes jump out of its way.
    public func poke(at point: Vec2, velocity: Vec2) {
        guard !calm, curtain == 0, simd_length(velocity) > 500, point.x < size.x * 0.45 else { return }
        let push = velocity * min(0.4, 700 / simd_length(velocity))
        var left = 18
        for s in shreds.indices.reversed() where left > 0 {
            for f in shreds[s].flakes.indices.reversed() where left > 0 && shreds[s].flakes[f].state == .rest {
                let d = shreds[s].flakes[f].pos - point
                guard d.x * d.x + d.y * d.y < 30 * 30 else { continue }
                left -= 1
                raise(&shreds[s].flakes[f])
                shreds[s].flakes[f].vel = push * (0.5 + rnd()) + Vec2(0, -180 - 260 * rnd())
                shreds[s].flakes[f].bounces = 0
                toss(&shreds[s].flakes[f], 0.5)
                isLive = true
            }
        }
    }

    public var flakeCount: Int { shreds.reduce(0) { $0 + $1.flakes.count } }
}

#if STUDIO
extension World {
    /// Where a flake goes when it is put there by hand.
    public struct Spot {
        public var pos: Vec2, z: Double, angle: Double, axis: Double, tumble: Double, scale = 1.0, tear = 1.0
        public init(_ flake: Flake) { (pos, z, angle, axis, tumble) = (flake.pos, flake.z, flake.angle, flake.axis, flake.tumble) }
    }

    /// For the icon: one print in this pose. With `place` it is broken, and every flake lies where that wants it; nil leaves a flake out.
    public func pose(_ photo: Photo, cols: Int, rows: Int, angle: Double, curl: Vec3, _ place: ((Flake) -> Spot?)?) {
        var print = Print(photo, state: .held)
        (print.angle, print.curl) = (angle, curl)
        (prints, shreds) = ([print], [])
        guard let place else { return }
        prints = []
        shatter(print, quietly: true, grid: (cols, rows))
        guard let s = shreds.indices.last else { return }
        shreds[s].carrier = nil
        shreds[s].flakes = shreds[s].flakes.compactMap { flake in
            guard let spot = place(flake) else { return nil }
            var f = flake
            (f.pos, f.z, f.angle, f.axis, f.tumble, f.scale, f.tear) = (spot.pos, spot.z, spot.angle, spot.axis, spot.tumble, spot.scale, spot.tear)
            return f
        }.sorted { $0.z < $1.z }
    }
}
#endif
