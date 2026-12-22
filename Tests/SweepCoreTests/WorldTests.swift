import XCTest
import simd
@testable import SweepCore

/// The physics runs without a window, so everything that has to feel right can be checked here.
final class WorldTests: XCTestCase {
    private let heavy = World.Photo(id: "heavy", bytes: 4_820_000_000, aspect: 0.8)
    private let light = World.Photo(id: "light", bytes: 50_000, aspect: 1.5)

    private func world(_ photos: [World.Photo]) -> World {
        let world = World()
        world.show(photos)
        run(world, 1)
        return world
    }

    /// Runs on and returns everything that happened.
    @discardableResult
    private func run(_ world: World, _ seconds: Double, dt: Double = 1 / 120) -> [World.Event] {
        var events: [World.Event] = []
        for _ in 0..<Int((seconds / dt).rounded()) { world.step(dt); events += world.drainEvents() }
        return events
    }

    private func many(_ n: Int, bytes: Int64 = 900_000_000) -> [World.Photo] {
        (0..<n).map { World.Photo(id: "\($0)", bytes: bytes, aspect: 0.75) }
    }

    func testNumberOfFlakesFollowsTheSize() {
        let (a, b) = World.grid(heavy.bytes), (c, d) = World.grid(light.bytes)
        XCTAssertEqual(a * b, 252)
        XCTAssertEqual(c * d, 63)
    }

    func testTheSameStepsGiveTheSameResult() {
        func pile() -> [Vec2] {
            let w = world([heavy, light])
            w.throwTop(.away)
            run(w, 3)
            return w.shreds.flatMap { $0.flakes.map(\.pos) }
        }
        XCTAssertEqual(pile(), pile())
    }

    func testASweptPrintBreaksAtTheWallAndComesToRest() {
        let w = world([heavy, light])
        w.throwTop(.away)
        w.show([light])
        XCTAssertTrue(w.shreds.isEmpty, "it is still whole on its way to the wall")
        let events = run(w, 1)
        XCTAssertTrue(events.contains(.smash(1)))
        XCTAssertEqual(w.flakeCount, 252)
        run(w, 12)
        XCTAssertTrue(w.shreds[0].flakes.allSatisfy { $0.state == .rest })
        XCTAssertEqual(w.shreds[0].afloat, 0)
        XCTAssertFalse(w.step(1 / 120), "nothing moves, so the clock may stop")
        XCTAssertTrue(w.shreds[0].flakes.allSatisfy { $0.pos.x >= 0 && $0.pos.x < w.size.x * 0.45 && $0.pos.y > w.size.y * 0.5 })
    }

    func testFlakesCoverThePrintWhenItBreaks() {
        let w = world([heavy])
        w.throwTop(.away)
        while w.shreds.isEmpty { w.step(1 / 240) }
        let shred = w.shreds[0]
        XCTAssertEqual(shred.seeds.count, shred.cols * shred.rows)
        for (n, f) in shred.flakes.enumerated() {
            XCTAssertEqual(Int(f.cell.y) * shred.cols + Int(f.cell.x), n)
            XCTAssertLessThan(abs(f.home.x), shred.size.x / 2)
            XCTAssertLessThan(abs(f.home.y), shred.size.y / 2)
        }
    }

    func testTakingBackPutsThePrintTogether() {
        let w = world([heavy, light])
        w.throwTop(.away); w.show([light]); run(w, 3)
        w.takeBack(heavy, from: .away); w.show([heavy, light])
        XCTAssertNil(w.top.flatMap { $0.id == "heavy" ? $0 : nil }, "first the flakes have to fly")
        let events = run(w, 1.5)
        XCTAssertTrue(events.contains(.reformed("heavy")))
        XCTAssertEqual(w.top?.id, "heavy")
        XCTAssertTrue(w.topIsHome)
        XCTAssertEqual(w.flakeCount, 0)
    }

    func testTakingBackTwoAtOnceKeepsTheOrder() {
        let photos = many(4)
        let w = world(photos)
        w.throwTop(.away); w.show(Array(photos[1...])); run(w, 0.2)
        w.throwTop(.away); w.show(Array(photos[2...])); run(w, 3)
        w.takeBack(photos[1], from: .away); w.show(Array(photos[1...]))
        run(w, 0.05)
        w.takeBack(photos[0], from: .away); w.show(photos)
        run(w, 2)
        XCTAssertEqual(w.top?.id, "0")
        XCTAssertEqual(w.prints.filter { $0.state == .stack(0) }.count, 1)
        XCTAssertEqual(w.prints.first { $0.id == "1" }?.state, .stack(1))
    }

    func testThrowingAgainWhileItIsStillInPieces() {
        let w = world([heavy, light])
        w.throwTop(.away); w.show([light]); run(w, 2)
        w.takeBack(heavy, from: .away); w.show([heavy, light]); run(w, 0.1)
        w.throwTop(.keep); w.show([light])
        run(w, 3)
        XCTAssertEqual(w.prints.first { $0.id == "heavy" }?.state, .kept)
        XCTAssertEqual(w.top?.id, "light")
        XCTAssertEqual(w.flakeCount, 0)
    }

    func testAKeptPrintLandsInItsPlace() {
        let w = world([heavy, light])
        w.throwTop(.keep); w.show([light])
        let events = run(w, 2)
        XCTAssertTrue(events.contains(.kept("heavy")))
        let print = w.prints.first { $0.id == "heavy" }!
        XCTAssertEqual(print.state, .kept)
        XCTAssertGreaterThan(w.cardCenter.x + print.pos.x, w.size.x * 0.85)
        XCTAssertEqual(w.size(of: print).x * print.scale, 88, accuracy: 0.5)
    }

    func testTheKeptPileFansOutAlsoAfterTrimming() {
        let photos = many(14)
        let w = world(Array(photos.prefix(4)))
        for n in 0..<14 {
            w.throwTop(.keep)
            w.show(Array(photos.dropFirst(n + 1).prefix(4)))
            run(w, 1.3)
            w.trimKept()
        }
        let last = w.prints.filter { $0.state == .kept }.suffix(4).map(\.pos.x)
        XCTAssertEqual(Set(last.map { Int($0) }).count, 4, "four different places, not a tower")
    }

    func testHeavyFilesFollowTheHandLater() {
        func lag(_ photo: World.Photo) -> Double {
            let w = world([photo])
            w.grab(at: w.cardCenter)
            w.drag(Vec2(-200, 0))
            w.step(1 / 60)
            return 200 + w.top!.pos.x
        }
        XCTAssertGreaterThan(lag(heavy), lag(light) * 1.3)
        XCTAssertLessThan(lag(heavy), 200, "but it does move at once")
    }

    func testLettingGo() {
        let w = world([heavy])
        func release(_ moved: Double, _ speed: Double) -> Side? {
            w.grab(at: w.cardCenter)
            w.drag(Vec2(moved, 0))
            run(w, 0.2)
            return w.release(moved: moved, velocity: Vec2(speed, 0))
        }
        XCTAssertNil(release(60, 100), "a small slow pull springs back")
        XCTAssertEqual(release(-200, 0), .away)
        XCTAssertEqual(release(200, 0), .keep)
        XCTAssertEqual(release(40, 900), .keep, "a flick is enough")
        XCTAssertEqual(release(160, -900), .away, "the direction of the flick wins")
        run(w, 2)
        XCTAssertTrue(w.topIsHome)
    }

    func testThePileNeverFillsTheWindow() {
        let photos = many(60)
        let w = world(Array(photos.prefix(4)))
        for n in 0..<60 {
            w.throwTop(.away)
            w.show(Array(photos.dropFirst(n + 1).prefix(4)))
            run(w, 0.4)
        }
        run(w, 12)
        let top = w.shreds.flatMap(\.flakes).filter { $0.state == .rest }.map(\.pos.y).min()!
        XCTAssertGreaterThan(top, w.size.y * 0.55)
        XCTAssertLessThan(w.flakeCount, 6000, "what sank through the floor is forgotten")
    }

    func testReduceMotionPutsEverythingInPlaceAtOnce() {
        let w = World()
        w.calm = true
        w.show([heavy, light])
        w.throwTop(.away); w.show([light])
        XCTAssertTrue(w.shreds[0].flakes.allSatisfy { $0.state == .rest })
        w.step(1 / 120)
        XCTAssertEqual(w.shake, Vec2())
        w.takeBack(heavy, from: .away); w.show([heavy, light])
        w.step(1 / 120)
        XCTAssertEqual(w.top?.id, "heavy")
        XCTAssertTrue(w.topIsHome)
        w.throwTop(.keep); w.show([light])
        XCTAssertEqual(w.prints.first { $0.id == "heavy" }?.state, .kept)
    }

    func testTheReviewPutsEveryPhotoTogetherInItsThumbnail() {
        let photos = many(3)
        let w = world(photos)
        w.throwTop(.away); w.show(Array(photos[1...])); run(w, 2)
        w.throwTop(.away); w.show([photos[2]]); run(w, 2)
        w.park(["0": (Vec2(200, 300), 196)])
        var events = w.drainEvents()
        XCTAssertTrue(events.contains(.parked("1")), "no thumbnail in sight, so nothing to wait for")
        events += run(w, 1.5)
        XCTAssertTrue(events.contains(.parked("0")))
        XCTAssertTrue(w.shreds.allSatisfy { $0.flakes.allSatisfy { $0.state == .parked } })
        w.unpark(["0": (Vec2(200, 300), 196)])
        run(w, 14)
        XCTAssertTrue(w.shreds.allSatisfy { $0.flakes.allSatisfy { $0.state == .rest } })
    }

    func testTheBurstLeavesTheWindow() {
        let photos = many(3)
        let w = world(photos)
        w.throwTop(.away); w.show([]); run(w, 2)
        w.clear()
        w.burst(photos, from: [:])
        XCTAssertGreaterThan(w.flakeCount, 200)
        run(w, 8)
        XCTAssertEqual(w.flakeCount, 0)
        XCTAssertFalse(w.step(1 / 120))
    }

    func testWhatWasSweptLastTimeFallsOnThePileAgain() {
        let w = world([light])
        w.pour(many(3) + [heavy])
        XCTAssertEqual(w.shreds.count, 4)
        XCTAssertTrue(w.shreds.allSatisfy { $0.afloat == 1 }, "the counter starts at nothing and runs up")
        XCTAssertFalse(run(w, 0.5).contains { if case .smash = $0 { true } else { false } }, "nothing breaks, it is broken already")
        run(w, 14)
        XCTAssertTrue(w.shreds.allSatisfy { $0.flakes.allSatisfy { $0.state == .rest && $0.pos.x < w.size.x * 0.45 } })
        XCTAssertTrue(w.shreds.allSatisfy { $0.afloat == 0 })
        XCTAssertFalse(w.step(1 / 120))
        XCTAssertEqual(w.top?.id, "light", "the stack is not touched")
    }

    func testALotFromLastTimeStaysSmooth() {
        let w = world([light])
        w.pour(many(400))
        XCTAssertLessThanOrEqual(w.flakeCount, World.poured)
        XCTAssertGreaterThan(w.flakeCount, World.poured * 3 / 4)
    }

    func testReduceMotionLaysThePileDownAtOnce() {
        let w = World()
        w.calm = true
        w.pour([heavy])
        XCTAssertTrue(w.shreds[0].flakes.allSatisfy { $0.state == .rest })
        XCTAssertEqual(w.shreds[0].afloat, 0)
    }

    func testKeptAfterAll() {
        let w = world([heavy, light])
        w.throwTop(.away); w.show([light]); run(w, 3)
        w.keep(heavy)
        XCTAssertEqual(w.flakeCount, 0)
        XCTAssertEqual(w.prints.first { $0.id == "heavy" }?.state, .kept)
    }

    func testPokingThePileMakesFlakesJump() {
        let w = world([heavy, light])
        w.throwTop(.away); w.show([light]); run(w, 12)
        let at = w.shreds[0].flakes[40].pos
        w.poke(at: at, velocity: Vec2(1500, 0))
        XCTAssertTrue(w.shreds[0].flakes.contains { $0.state == .fly })
        run(w, 12)
        XCTAssertTrue(w.shreds[0].flakes.allSatisfy { $0.state == .rest })
    }

    /// The graphics card skips everything outside these boxes, so no paper may stick out, and they must be small to be of use.
    /// Anything, in any order, at any moment: no number ever goes wild and in the end it all comes to rest.
    func testAnythingInAnyOrderComesToRest() {
        DispatchQueue.concurrentPerform(iterations: 6) { seed in
            var dice = SplitMix64(seed: UInt64(seed + 1))
            func roll(_ n: Int) -> Int { Int.random(in: 0..<n, using: &dice) }
            func place() -> Vec2 { Vec2(Double(roll(1300)) - 50, Double(roll(900)) - 50) }
            let photos = (0..<400).map { World.Photo(id: "\($0)", bytes: Int64(roll(5_000)) * 1_000_000, aspect: [0.56, 0.75, 1, 1.78][roll(4)]) }
            var next = 0, away: [World.Photo] = [], kept: [World.Photo] = []
            let w = World()
            func deal() { w.show(Array(photos[next..<min(photos.count, next + 4)])) }
            func frames() -> [String: (center: Vec2, width: Double)] {
                Dictionary(uniqueKeysWithValues: away.enumerated().filter { _ in roll(3) > 0 }.map { ($1.id, (Vec2(Double($0 % 5) * 210 + 140, Double($0 / 5) * 280 + 400), 190)) })
            }
            deal()
            for _ in 0..<250 {
                switch roll(14) {
                case 0...3 where next < 390: w.throwTop(.away, velocity: roll(2) == 0 ? nil : Vec2(-Double(roll(4000)), Double(roll(2000)) - 1000)); away.append(photos[next]); next += 1; deal()
                case 4, 5: w.throwTop(.keep); kept.append(photos[next]); next += 1; deal()
                case 6 where next > 0:
                    next -= 1
                    if away.last?.id == photos[next].id { w.takeBack(away.removeLast(), from: .away) } else if kept.last?.id == photos[next].id { w.takeBack(kept.removeLast(), from: .keep) } else { next += 1; continue }
                    deal()
                case 7: w.grab(at: w.cardCenter + Vec2(Double(roll(200)) - 100, Double(roll(200)) - 100))
                case 8: w.drag(place() - w.cardCenter)
                case 9: if let side = w.release(moved: Double(roll(400)) - 200, velocity: Vec2(Double(roll(3000)) - 1500, 0)) { w.throwTop(side); (side == .away ? away.append(photos[next]) : kept.append(photos[next])); next += 1; deal() }
                case 10: w.poke(at: place(), velocity: place() * 4)
                case 11: w.curtainGoal = 1; w.park(frames()); w.step(0.02); if roll(2) == 0 { w.unpark(frames()); w.curtainGoal = 0 }
                case 12: w.layout(size: Vec2(Double(480 + roll(1300)), Double(560 + roll(700))), cardCenter: Vec2(400, 290), cardSize: Vec2(300, 375))
                default: w.setOpen(roll(2) == 0); w.trimKept(); if roll(6) == 0 { w.burst(away, from: frames()); away = [] }
                }
                for _ in 0..<roll(24) { w.step([0.0005, 1 / 240, 1 / 120, 1 / 60, 0.2][roll(5)]) }
                _ = w.drainEvents()
                XCTAssertTrue(w.prints.allSatisfy { $0.pos.x.isFinite && $0.pos.y.isFinite && $0.angle.isFinite && $0.scale.isFinite }, "seed \(seed)")
                XCTAssertTrue(w.shreds.allSatisfy { $0.flakes.allSatisfy { $0.pos.x.isFinite && $0.pos.y.isFinite && $0.tumble.isFinite && $0.scale.isFinite } }, "seed \(seed)")
                XCTAssertEqual(Set(w.prints.map(\.id)).count, w.prints.count, "nothing lies on the table twice")
            }
            _ = w.release(moved: 0, velocity: Vec2())
            w.curtainGoal = 0
            w.unpark(frames())
            run(w, 25)
            XCTAssertFalse(w.step(1 / 120), "seed \(seed) still moves")
        }
    }

    func testEveryFlakeFitsItsBox() {
        let w = world([heavy, light])
        w.throwTop(.away); run(w, 1)
        let s = w.shreds[0]
        for x in stride(from: -0.5, through: 0.5, by: 0.01) {
            for y in stride(from: -0.5, through: 0.5, by: 0.01) {
                let p = Vec2(x, y) * s.size, near = s.seeds.indices.min { simd_distance(s.seeds[$0], p) < simd_distance(s.seeds[$1], p) }!
                let from = p - s.seeds[near], box = s.boxes[near]
                XCTAssert(from.x >= box.low.x - 1e-6 && from.y >= box.low.y - 1e-6 && from.x <= box.high.x + 1e-6 && from.y <= box.high.y + 1e-6)
            }
        }
        let area = s.boxes.reduce(0) { $0 + ($1.high - $1.low).x * ($1.high - $1.low).y }
        XCTAssertLessThan(area, s.size.x * s.size.y * 1.7)
    }

    /// Take back what lies at the bottom: what lay on it falls down instead of hanging in the air.
    func testNothingHangsInTheAirWhenAPhotoLeavesThePile() {
        let photos = many(3, bytes: 3_000_000_000), w = world(photos)
        for left in 0..<3 {
            w.throwTop(.away)
            w.show(Array(photos.dropFirst(left + 1)))
            run(w, 6)
        }
        func upper() -> [World.Flake] { w.shreds.first { $0.id == "2" }?.flakes ?? [] }
        func top() -> Double { upper().map { w.size.y - $0.pos.y }.max() ?? 0 }
        let before = top()
        w.takeBack(photos[0], from: .away)
        XCTAssertTrue(upper().contains { $0.state == .fly }, "something has to fall")
        XCTAssertTrue(w.shreds.allSatisfy { $0.afloat == 0 }, "the counter already has them")
        run(w, 6)
        XCTAssertTrue(upper().allSatisfy { $0.state == .rest })
        XCTAssertLessThan(top(), before)
    }

    /// Looking at the review and going back must not make the counter start at zero again.
    func testTheCounterStaysAfterTheReview() {
        let w = world([heavy])
        w.throwTop(.away)
        run(w, 0.3)
        XCTAssertGreaterThan(w.shreds[0].afloat, 0.5)
        run(w, 5)
        w.park(["heavy": (Vec2(200, 300), 196)])
        run(w, 2)
        w.unpark(["heavy": (Vec2(200, 300), 196)])
        run(w, 0.1)
        XCTAssertEqual(w.shreds[0].afloat, 0)
    }
}
