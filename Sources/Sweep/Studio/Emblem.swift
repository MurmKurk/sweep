#if STUDIO
import AppKit
import simd
import SwiftUI
import SweepCore

/// `Sweep --icon <folder>`: draws the app icon, see `scripts/make-icon.sh`.
///
/// It is the app in one picture: a print on the seam between orange and blue, torn exactly along that seam. The print and
/// its flakes come from the same stage, with the same paper, as in the app itself.
@MainActor
struct Emblem {
    static func run(_ folder: String) {
        guard let icon = Emblem().draw(1024) else { return }
        let folder = URL(fileURLWithPath: folder), set = folder.appendingPathComponent("Sweep.iconset")
        try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        Studio.write(icon, to: folder.appendingPathComponent("icon.png").path)
        // As few as possible, because they are a tenth of the app. macOS makes the other sizes itself, and gives a separate
        // picture of 16 or 32 pixels a black frame, because it cannot see the shape of an icon in it.
        for (name, pixels) in [("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256@2x", 512)] {
            guard let context = canvas(pixels) else { continue }
            context.draw(icon, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
            if let picture = context.makeImage() { Studio.write(picture, to: set.appendingPathComponent("icon_\(name).png").path) }
        }
    }

    /// The body of a Mac icon is 824 of 1024 wide.
    private let body = CGRect(x: 100, y: 100, width: 824, height: 824)

    func draw(_ pixels: Int) -> CGImage? {
        guard let context = Self.canvas(pixels) else { return nil }
        let k = Double(pixels) / 1024
        context.scaleBy(x: k, y: k)
        let shape = RoundedRectangle(cornerRadius: 185, style: .continuous).path(in: body).cgPath
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 24 * k, color: CGColor(gray: 0, alpha: 0.3))
        context.addPath(shape); context.setFillColor(colour(0x7FB2FF)); context.fillPath()
        context.restoreGState()
        context.addPath(shape)
        context.clip()
        sheets(context, k)

        // Every layer casts its own shadow: deep blue on the blue, burnt orange on the orange.
        let fine = Int(824 * k * 2), flakes = flakes()
        func lay(_ picture: CGImage?, _ tint: Int, _ shadows: [(down: Double, blur: Double, dark: Double)]) {
            guard let picture else { return }
            for one in shadows {
                context.saveGState()
                context.setBlendMode(.multiply)
                context.setShadow(offset: CGSize(width: (2048 + one.down * 0.25) * k, height: -one.down * k), blur: one.blur * k, color: colour(tint, one.dark))
                context.draw(picture, in: body.offsetBy(dx: -2048, dy: 0))
                context.restoreGState()
            }
            context.draw(picture, in: body)
        }
        lay(print(fine), 0x2C5FC4, [(5, 8, 0.45), (24, 52, 0.75)])
        lay(render(fine, 14, 17) { scrap($0, beside: flakes) }, 0xB33A12, [(8, 10, 0.6)])
        for level in 0..<3 {
            let high = Double(level)
            lay(render(fine, cols, rows) { flake in flakes[flake.cell].flatMap { $0.level == level ? $0.spot : nil } }, 0xB33A12,
                [(3 + 3 * high, 5 + 3 * high, 0.45), (12 + 12 * high, 18 + 12 * high, 0.62)])
        }
        light(context, shape)
        return context.makeImage()
    }

    private static func canvas(_ side: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.interpolationQuality = .high
        return context
    }

    private func colour(_ hex: Int, _ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: alpha)
    }

    private func gradient(_ context: CGContext, _ stops: [(CGColor, Double)], from top: Double, to bottom: Double) {
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.0) as CFArray, locations: stops.map { CGFloat($0.1) }) else { return }
        context.drawLinearGradient(g, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private func noise(_ x: Double, _ seed: Double) -> Double {
        func hash(_ i: Double) -> Double { let v = sin(i * 127.1 + seed * 311.7) * 43758.5453; return v - v.rounded(.down) }
        let i = x.rounded(.down), f = x - i
        return hash(i) + (hash(i + 1) - hash(i)) * f * f * (3 - 2 * f)
    }

    // MARK: The two colours

    /// A blue sheet, and on top of it an orange one that was torn off.
    private func sheets(_ context: CGContext, _ k: Double) {
        func torn(_ core: Double) -> CGPath {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: body.minX - 40, y: body.minY - 40))
            for y in stride(from: body.minY - 40, through: body.maxY + 40, by: 2) {
                let wave = (noise(y * 0.012, 3) - 0.5) * 46 + (noise(y * 0.045, 9) - 0.5) * 20 + (noise(y * 0.16, 5) - 0.5) * 8
                let wide = 7 + 20 * noise(y * 0.028, 17) + 5 * (noise(y * 0.21, 23) - 0.5)
                // Under the print it runs on to the right, so no blue shows on the side of the flakes.
                let under = 60 * min(1, max(0, (body.height * 0.3 - abs(y - body.midY)) / 60))
                path.addLine(to: CGPoint(x: body.midX + wave + wide * core + under, y: y))
            }
            path.addLine(to: CGPoint(x: body.minX - 40, y: body.maxY + 40))
            path.closeSubpath()
            return path
        }
        context.saveGState()
        context.setShadow(offset: CGSize(width: 8 * k, height: -8 * k), blur: 26 * k, color: colour(0x1D4FB8, 0.6))
        context.addPath(torn(1)); context.setFillColor(colour(0xF8F6F1)); context.fillPath()
        context.restoreGState()
        context.addPath(torn(0)); context.setFillColor(colour(0xFF7A45)); context.fillPath()
        gradient(context, [(colour(0xFFFFFF, 0.15), 0), (colour(0xFFFFFF, 0), 0.5), (colour(0x141828, 0.09), 1)], from: body.maxY, to: body.minY)
    }

    /// A thin edge that catches the light from above, like the other icons in the Dock.
    private func light(_ context: CGContext, _ shape: CGPath) {
        context.saveGState()
        context.addPath(shape.copy(strokingWithWidth: 5, lineCap: .round, lineJoin: .round, miterLimit: 1)); context.clip()
        gradient(context, [(colour(0xFFFFFF, 0.5), 0), (colour(0xFFFFFF, 0), 0.35), (colour(0x141828, 0.16), 1)], from: body.maxY, to: body.minY)
        context.restoreGState()
    }

    // MARK: The print

    private let side = 256.0, size = Vec2(138, 172.5), middle = Vec2(144.6, 128), angle = -11.0
    private let cols = 6, rows = 7

    /// The stage draws the print. With `place` it is broken into flakes, each where that wants it; nil leaves one out.
    private func render(_ pixels: Int, _ cols: Int, _ rows: Int, _ place: ((World.Flake) -> World.Spot?)?) -> CGImage? {
        guard let renderer = StageRenderer(), let photo = photo(), let texture = renderer.uploadNow(photo) else { return nil }
        renderer.set(texture, for: "icon", fade: false)
        return renderer.picture(pose(cols, rows, place), dark: false, scale: Double(pixels) / side)
    }

    @discardableResult
    private func pose(_ cols: Int, _ rows: Int, _ place: ((World.Flake) -> World.Spot?)?) -> World {
        let world = World()
        world.layout(size: Vec2(side, side), cardCenter: middle, cardSize: size)
        world.pose(World.Photo(id: "icon", bytes: 1, aspect: 0.8), cols: cols, rows: rows, angle: angle, curl: Vec3(0.05, 0, 0), place)
        return world
    }

    /// What stays: the print, torn along the seam, with the white core of the paper along the tear.
    private func print(_ pixels: Int) -> CGImage? {
        let part = render(pixels, cols, rows) { flake in
            guard gone(flake) == 0 else { return nil }
            var spot = World.Spot(flake)
            spot.tear = 0
            return spot
        }
        guard let part, let whole = render(pixels, 1, 1, nil), let photo = Self.canvas(pixels), let paper = Self.canvas(pixels) else { return nil }
        let all = CGRect(x: 0, y: 0, width: pixels, height: pixels), turn = angle * .pi / 180, wide = Double(pixels) * 0.017
        photo.draw(whole, in: all)
        photo.setBlendMode(.destinationIn)
        for (along, down) in [(0.0, 0.0), (0.45, 0.35), (0.7, -0.5), (1.0, 0.15)] {
            photo.draw(part, in: all.offsetBy(dx: wide * (along * cos(turn) + down * sin(turn)), dy: -wide * (along * sin(turn) - down * cos(turn))))
        }
        paper.draw(part, in: all)
        paper.setBlendMode(.sourceIn)
        paper.setFillColor(colour(0xF9F7F2)); paper.fill(all)
        paper.setBlendMode(.normal)
        if let photo = photo.makeImage() { paper.draw(photo, in: all) }
        return paper.makeImage()
    }

    // MARK: The flakes

    private struct Flying { var spot: World.Spot, level: Int, free: Double }

    /// The same dice every time, so the icon never changes by itself.
    private struct Dice {
        var state: UInt64
        mutating func roll() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992
        }
    }

    private func dice(_ flake: World.Flake, _ more: UInt64) -> Dice {
        var dice = Dice(state: 55433 &+ UInt64(flake.cell.y) &* 131 &+ UInt64(flake.cell.x) &+ more)
        _ = dice.roll()
        return dice
    }

    /// How far along a flake is. Everything left of the seam goes, everything right of it stays, and that is 0.
    private func gone(_ flake: World.Flake) -> Double {
        var dice = dice(flake, 900)
        let place = (flake.pos.x - side / 2) / size.x, wave = sin(flake.home.y / size.x * 9 + 7) * 0.02
        return max(0, (wave + (dice.roll() - 0.5) * 0.05 - place) / 0.42)
    }

    private func fly(_ flake: World.Flake, _ gone: Double, _ dice: inout Dice) -> World.Spot {
        let f = pow(gone, 1.35), a = dice.roll(), b = dice.roll(), c = dice.roll(), d = dice.roll(), e = dice.roll()
        var spot = World.Spot(flake)
        spot.pos += Vec2(-f * size.x * (0.33 + 0.53 * a), f * (flake.home.y * 0.45 + ((b - 0.5) * 0.22 - 0.03) * size.y))
        spot.z += f * 60 * (0.2 + c)
        spot.angle += min(1, f) * (d - 0.5) * 2.2
        spot.axis = e * 40
        spot.tumble = min(1, f) * (a - 0.5) * 0.55
        // Paper that leans away from the light turns grey. Only a little of that.
        if sin(spot.tumble) * (0.56 * cos(spot.axis) - 0.29 * sin(spot.axis)) < 0 { spot.tumble *= 0.3 }
        spot.scale = 1 - 0.12 * min(1, f)
        spot.tear = min(1, 0.45 + f) * 1.2
        return spot
    }

    /// Where the flakes hang. They push each other aside until every one of them can be seen.
    private func flakes() -> [SIMD2<Int32>: Flying] {
        let cell = size.x / Double(cols)
        var all: [SIMD2<Int32>: Flying] = [:]
        pose(cols, rows) { flake in
            let far = gone(flake)
            guard far > 0 else { return nil }
            var dice = dice(flake, 0)
            let spot = fly(flake, far, &dice)
            all[flake.cell] = Flying(spot: spot, level: min(2, Int(dice.roll() * 3)), free: min(1, far + 0.15))
            return nil
        }
        let keys = all.keys.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        for _ in 0..<400 {
            for (i, a) in keys.enumerated() {
                for b in keys[(i + 1)...] {
                    guard let one = all[a], let two = all[b] else { continue }
                    let way = two.spot.pos - one.spot.pos, far = max(0.01, simd_length(way)), short = cell * 1.12 - far
                    guard short > 0 else { continue }
                    let push = way * (short / far * 0.3), both = one.free + two.free
                    all[a]?.spot.pos -= push * (one.free / both)
                    all[b]?.spot.pos += push * (two.free / both)
                }
            }
            for key in keys {
                guard let one = all[key] else { continue }
                var at = inside(one.spot.pos, cell / 2)
                at.x = min(at.x, side / 2 - cell * 0.35)
                all[key]?.spot.pos = at
            }
        }
        return all
    }

    /// A few small ones, where there is room.
    private func scrap(_ flake: World.Flake, beside flakes: [SIMD2<Int32>: Flying]) -> World.Spot? {
        var dice = dice(flake, 5000)
        let far = gone(flake)
        guard far > 0.3, dice.roll() < 0.16 else { return nil }
        let spot = fly(flake, far * 1.15, &dice), cell = size.x / Double(cols)
        return inside(spot.pos, 6) == spot.pos && flakes.values.allSatisfy { simd_distance($0.spot.pos, spot.pos) > cell * 0.75 } ? spot : nil
    }

    /// Keeps a flake away from the edge and the round corners.
    private func inside(_ p: Vec2, _ r: Double) -> Vec2 {
        let corner = side * 0.225, low = r + side * 0.03
        let at = Vec2(max(low, p.x), min(side - low, max(low, p.y)))
        let heart = Vec2(max(corner, at.x), min(side - corner, max(corner, at.y))), way = at - heart, far = simd_length(way), room = corner - low
        return far > room ? heart + way * (room / far) : at
    }

    // MARK: The photo

    /// The sign for "picture" that everybody knows, a sun over the hills, as a real evening on real paper.
    private func photo() -> CGImage? {
        let w = 1200.0, h = 1500.0, border = 72.0
        guard let context = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0, space: StageRenderer.colours, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(colour(0xFDFCF9)); context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let room = CGRect(x: border, y: border, width: w - 2 * border, height: h - 2 * border)
        context.addPath(CGPath(roundedRect: room, cornerWidth: 90, cornerHeight: 90, transform: nil)); context.clip()
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: room.minX + room.width * x, y: room.minY + room.height * y) }

        gradient(context, [(colour(0xFFB51F), 0), (colour(0xFFD34F), 0.5), (colour(0xFFF0B8), 1)], from: room.maxY, to: at(0, 0.3).y)
        let r = room.width * 0.16, heart = at(0.66, 0.74)
        if let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [colour(0xFFFFFF, 0.5), colour(0xFFFFFF, 0)] as CFArray, locations: [0, 1]) {
            context.drawRadialGradient(glow, startCenter: heart, startRadius: r, endCenter: heart, endRadius: r * 2.6, options: [])
        }
        context.setFillColor(colour(0xFFFFFF)); context.fillEllipse(in: CGRect(x: heart.x - r, y: heart.y - r, width: 2 * r, height: 2 * r))

        func ridge(_ points: [(x: Double, y: Double)], _ top: Int, _ bottom: Int, _ from: Double, _ to: Double, _ seed: Double) {
            let path = CGMutablePath()
            path.move(to: at(-0.05, -0.05))
            for i in 0...240 {
                let x = -0.05 + 1.1 * Double(i) / 240
                var y = points[0].y
                for (p, q) in zip(points, points.dropFirst()) where x >= p.x && x <= q.x { y = p.y + (q.y - p.y) * (x - p.x) / (q.x - p.x) }
                path.addLine(to: at(x, y + (noise(x * 14, seed) - 0.5) * 0.028 + (noise(x * 46, seed + 3) - 0.5) * 0.012))
            }
            path.addLine(to: at(1.05, -0.05)); path.closeSubpath()
            context.saveGState()
            context.addPath(path); context.clip()
            gradient(context, [(colour(top), 0), (colour(bottom), 1)], from: at(0, from).y, to: at(0, to).y)
            context.restoreGState()
        }
        ridge([(-0.05, 0.42), (0.2, 0.50), (0.45, 0.40), (0.74, 0.56), (1.05, 0.38)], 0xD96C2B, 0xE98B3A, 0.56, 0.2, 5)
        ridge([(-0.05, 0.30), (0.33, 0.55), (0.62, 0.26), (1.05, 0.20)], 0x8F4A2E, 0x7A3A2A, 0.55, 0, 11)
        ridge([(-0.05, 0.12), (0.35, 0.17), (0.78, 0.37), (1.05, 0.26)], 0x2A1D1E, 0x15171C, 0.37, 0, 21)
        return context.makeImage()
    }
}
#endif
