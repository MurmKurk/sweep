#if STUDIO
import AppKit
import SwiftUI
import SweepCore

/// The app drawn without a window on the screen: for checks, the pictures in the README and the film.
@MainActor
final class Studio {
    let model: AppModel
    let window: NSWindow
    private let host: NSView
    let dark: Bool
    /// As if the app opens for the very first time.
    private let first: Bool
    /// Where this one keeps its choices.
    let folder: URL

    /// A made-up item: what it is called, how heavy, what is on it.
    struct Prop {
        let scene: String, name: String, gb: Double, length: Double, date: String, pixels: (Int, Int)
        var item: Item {
            let day = try? Date("\(date)T11:42:00Z", strategy: .iso8601)
            return Item(id: scene, kind: length > 0 ? .video : .photo, bytes: Int64(gb * 1e9), date: day, duration: length,
                        pixelWidth: pixels.0, pixelHeight: pixels.1)
        }
    }

    /// The library of the design.
    nonisolated static let design = [
        Prop(scene: "ocean", name: "IMG_4127.MOV", gb: 4.82, length: 723, date: "2026-08-14", pixels: (2160, 2700)),
        Prop(scene: "concert", name: "IMG_3984.MOV", gb: 3.16, length: 474, date: "2026-06-27", pixels: (2160, 2700)),
        Prop(scene: "rain", name: "IMG_5210.MOV", gb: 1.47, length: 220, date: "2026-11-03", pixels: (2160, 2700)),
        Prop(scene: "mist", name: "IMG_4466.MOV", gb: 0.81, length: 121, date: "2026-09-09", pixels: (2160, 2700)),
        Prop(scene: "dunes", name: "IMG_2871.DNG", gb: 0.09, length: 0, date: "2026-02-22", pixels: (6048, 7560)),
        Prop(scene: "tulips", name: "IMG_3305.DNG", gb: 0.07, length: 0, date: "2026-04-19", pixels: (6048, 7560)),
        Prop(scene: "beach", name: "IMG_4051.DNG", gb: 0.05, length: 0, date: "2026-08-02", pixels: (4032, 5040)),
    ]

    /// Our own library for the README and the film. The photos are drawn in code, see DemoPhotos.
    nonisolated static let demo = [
        Prop(scene: "sea", name: "IMG_4127.MOV", gb: 4.82, length: 723, date: "2026-08-14", pixels: (2160, 3840)),
        Prop(scene: "stage", name: "IMG_3984.MOV", gb: 3.16, length: 474, date: "2026-06-27", pixels: (2160, 3840)),
        Prop(scene: "jelly", name: "IMG_5210.MOV", gb: 1.47, length: 220, date: "2026-10-03", pixels: (2160, 3840)),
        Prop(scene: "rain", name: "IMG_4466.MOV", gb: 0.81, length: 121, date: "2026-11-09", pixels: (2160, 3840)),
        Prop(scene: "surf", name: "IMG_4051.MOV", gb: 0.46, length: 69, date: "2026-08-02", pixels: (3840, 2880)),
        Prop(scene: "aurora", name: "IMG_2204.DNG", gb: 0.09, length: 0, date: "2026-01-18", pixels: (6048, 8064)),
        Prop(scene: "tulips", name: "IMG_3305.DNG", gb: 0.07, length: 0, date: "2026-04-19", pixels: (6048, 8064)),
        Prop(scene: "dunes", name: "IMG_2871.DNG", gb: 0.05, length: 0, date: "2026-02-22", pixels: (8064, 6048)),
        Prop(scene: "mist", name: "IMG_4720.HEIC", gb: 0.01, length: 0, date: "2026-09-09", pixels: (3024, 4032)),
    ]

    init(_ size: CGSize = MainWindow.size, dark: Bool = false, first: Bool = false, live: Bool = false, props: [Prop] = design,
         folder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-studio-\(UUID().uuidString)"),
         picture: @escaping (String, Int) -> CGImage?) {
        self.dark = dark
        self.first = first
        self.folder = folder
        model = AppModel(storeURL: folder.appendingPathComponent("kept.json"), sizesURL: folder.appendingPathComponent("sizes.json"))
        model.stage.isOffscreen = !live
        model.loader.demo = picture
        model.loader.demoDetails = Dictionary(uniqueKeysWithValues: props.enumerated().map { ($1.scene, .init(name: $1.name, inCloud: $0 % 2 == 0)) })
        window = MainWindow.make(model, size: size)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host = window.contentView!
        host.frame = CGRect(origin: .zero, size: size)
        model.stage.lay(out: Plan(size))
    }

    /// Lets time pass on the table. SwiftUI's own animations follow the real clock, so it waits for those at the end.
    func run(_ seconds: Double, settle: Double = 0.05) async {
        for _ in 0..<Int(seconds * 120) { model.stage.advance(1 / 120) }
        if model.stage.isOffscreen { model.stage.film(0, dark: dark, scale: 2) }
        await rest(settle)
    }

    func rest(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// The whole library on the table, everything loaded.
    func open(_ props: [Prop] = design) async {
        // Right before it is read: other checks may run at the same time.
        UserDefaults.standard.set(!first, forKey: Prefs.knowsHow)
        model.begin(with: props.map(\.item))
        await rest(0.5)
        await run(1.5)
    }

    func picture(scale: Double = 2) -> CGImage? {
        host.layoutSubtreeIfNeeded()
        guard let rep = Self.sheet(host.bounds.size, scale) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.cgImage
    }

    static func sheet(_ size: CGSize, _ scale: Double) -> NSBitmapImageRep? {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
            .retagging(with: .displayP3)
        rep?.size = size
        return rep
    }

    func save(_ name: String, in folder: String) {
        guard let picture = picture() else { print("no picture for", name); return }
        Self.write(picture, to: "\(folder)/\(name).png")
    }

    static func write(_ picture: CGImage, to path: String) {
        guard let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(file, picture, nil)
        CGImageDestinationFinalize(file)
    }

    /// The three buttons of the window, which a window that is not on the screen draws grey. Drawn where the real ones are.
    func drawButtons(in context: CGContext, scale: Double) {
        for (kind, colour) in [(NSWindow.ButtonType.closeButton, 0xFF5F57), (.miniaturizeButton, 0xFEBC2E), (.zoomButton, 0x28C840)] {
            guard let button = window.standardWindowButton(kind) else { continue }
            let frame = button.convert(button.bounds, to: nil), side = min(frame.width, frame.height)
            context.setFillColor(CGColor(srgbRed: Double(colour >> 16) / 255, green: Double(colour >> 8 & 255) / 255, blue: Double(colour & 255) / 255, alpha: 1))
            context.fillEllipse(in: CGRect(x: (frame.midX - side / 2) * scale, y: (frame.midY - side / 2) * scale, width: side * scale, height: side * scale))
        }
    }

    /// The whole window: with its buttons, its round corners, and nothing behind it.
    func framed(scale: Double = 2) -> CGImage? {
        guard let picture = picture(scale: scale), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
        context.addPath(RoundedRectangle(cornerRadius: 24 * scale, style: .continuous).path(in: all).cgPath)
        context.clip()
        context.draw(picture, in: all)
        drawButtons(in: context, scale: scale)
        return context.makeImage()
    }

    /// Photos drawn in code, as they are two seconds in.
    static func scenes() -> (String, Int) -> CGImage? {
        var known: [String: CGImage] = [:]
        return { id, longest in
            if let hit = known["\(id)-\(longest)"] { return hit }
            let image = DemoPhotos.image(id, longest: longest, time: 2)
            known["\(id)-\(longest)"] = image
            return image
        }
    }

    /// Photos from a folder: `ocean.jpg` for the item `ocean`.
    static func folder(_ path: String) -> (String, Int) -> CGImage? {
        var known: [String: CGImage] = [:]
        return { id, longest in
            if let hit = known["\(id)-\(longest)"] { return hit }
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: "\(path)/\(id).jpg") as CFURL, nil) else { return nil }
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: longest] as CFDictionary)
            known["\(id)-\(longest)"] = image
            return image
        }
    }
}

/// `Sweep --shots <photos> <out> [name...]`: every screen, light and dark, wide and narrow.
@MainActor
enum Shots {
    /// `Sweep --docs <out>`: the pictures of the README, as whole windows with our own photos in them.
    static func docs(_ out: String) async {
        let source = Studio.scenes()
        func shoot(_ name: String, dark: Bool = false, _ act: (Studio) async -> Void) async {
            let studio = Studio(dark: dark, props: Studio.demo, picture: source)
            await studio.open(Studio.demo)
            await act(studio)
            if let picture = studio.framed() { Studio.write(picture, to: "\(out)/\(name).png") }
            print(name)
        }
        await shoot("pull") { await $0.play([.sweep]); await $0.run(2); await $0.pull(-205) }
        await shoot("dark", dark: true) { await $0.play([.sweep, .sweep, .keep, .sweep, .sweep]); await $0.run(2); await $0.pull(190) }
        await shoot("review") { await $0.seeded(Studio.demo); $0.model.openReview(); await $0.run(3, settle: 0.8) }
        await shoot("done") {
            await $0.seeded(Studio.demo); $0.model.openReview(); await $0.run(2.5, settle: 0.4)
            await $0.empty(); await $0.run(0.5, settle: 1.4)
        }
    }

    static func run(photos: String, out: String, only: [String]) async {
        let source = Studio.folder(photos)
        func shoot(_ name: String, _ size: CGSize = MainWindow.size, dark: Bool = false, first: Bool = false, _ act: (Studio) async -> Void) async {
            guard only.isEmpty || only.contains(where: { name.hasPrefix($0) }) else { return }
            let studio = Studio(size, dark: dark, first: first, picture: source)
            await act(studio)
            studio.save(name, in: out)
            print(name)
        }
        let small = CGSize(width: 480, height: 640)

        for dark in [false, true] {
            let tail = dark ? "-dark" : ""
            await shoot("1-cards" + tail, dark: dark) { await $0.open() }
            await shoot("2-pull-left" + tail, dark: dark) { await $0.open(); await $0.pull(-200) }
            await shoot("2-pull-right" + tail, dark: dark) { await $0.open(); await $0.pull(200) }
            await shoot("3-crash" + tail, dark: dark) { await $0.open(); $0.model.play(.sweep); await $0.run(0.36) }
            await shoot("4-pile" + tail, dark: dark) { await $0.open(); await $0.play([.sweep, .keep, .sweep, .sweep]); await $0.run(2.5, settle: 0.6) }
            await shoot("5-info" + tail, dark: dark) { await $0.open(); await $0.play([.sweep]); await $0.run(2); $0.model.toggleInfo(); await $0.run(0.2, settle: 0.8) }
            await shoot("6-review-flight" + tail, dark: dark) { await $0.seeded(); $0.model.openReview(); await $0.run(0.28, settle: 0.5) }
            await shoot("6-review" + tail, dark: dark) { await $0.seeded(); $0.model.openReview(); await $0.run(3, settle: 0.8) }
            await shoot("7-done" + tail, dark: dark) {
                await $0.seeded(); $0.model.openReview(); await $0.run(2.5, settle: 0.4)
                await $0.empty(); await $0.run(0.5, settle: 1.4)
            }
        }
        await shoot("8-video") { await $0.open(); $0.model.reel.pretend("ocean", place: 0.38, playing: true); await $0.run(0.1, settle: 0.6) }
        await shoot("9-access") { $0.model.ask(denied: false); await $0.run(1.5, settle: 1.5) }
        await shoot("9-denied") { $0.model.ask(denied: true); await $0.run(1.5, settle: 1.5) }
        await shoot("9-loading") { $0.model.pretendLoading(done: 6214, total: 11_082); await $0.run(1.5, settle: 1.5) }
        await shoot("9-empty") { await $0.open(); await $0.play([.sweep, .keep, .sweep, .sweep, .sweep, .keep, .sweep]); await $0.run(3, settle: 0.6) }
        await shoot("10-small", small) { await $0.open(); await $0.play([.sweep, .sweep, .keep]); await $0.run(2.5, settle: 0.6) }
        await shoot("10-small-review", small) { await $0.seeded(); $0.model.openReview(); await $0.run(3, settle: 0.8) }
        await shoot("10-small-done", small) {
            await $0.seeded(); $0.model.openReview(); await $0.run(2.5, settle: 0.4)
            await $0.empty(); await $0.run(0.5, settle: 1.4)
        }
        await shoot("10-small-info", small) { await $0.open(); $0.model.toggleInfo(); await $0.run(0.2, settle: 0.8) }
        // Movement, a frame every so many hundredths of a second.
        func strip(_ name: String, every: Double, frames: Int, dark: Bool = false, _ act: (Studio) async -> Void) async {
            guard only.contains(where: { name.hasPrefix($0) }) else { return }
            let studio = Studio(dark: dark, picture: source)
            await act(studio)
            for i in 0..<frames {
                studio.save("\(name)-\(String(format: "%02d", i))", in: out)
                await studio.run(every, settle: 0.04)
            }
            print(name)
        }
        await strip("s-throw", every: 0.05, frames: 16) { await $0.open(); await $0.play([.sweep]); await $0.run(2); $0.model.play(.sweep, Vec2(-2400, -300)); await $0.run(0.03) }
        await strip("s-back", every: 0.08, frames: 16) { await $0.open(); await $0.play([.sweep, .sweep]); await $0.run(2); $0.model.play(.takeBack); await $0.run(0.03) }
        await strip("s-keep", every: 0.05, frames: 12) { await $0.open(); $0.model.play(.keep, Vec2(1500, -200)); await $0.run(0.03) }
        await strip("s-review", every: 0.10, frames: 16) { await $0.seeded(); $0.model.openReview(); await $0.run(0.03) }
        await strip("s-leave", every: 0.10, frames: 12) { await $0.seeded(); $0.model.openReview(); await $0.run(3, settle: 0.5); $0.model.leaveReview(); await $0.run(0.03) }
        await strip("s-done", every: 0.08, frames: 12) { await $0.seeded(); $0.model.openReview(); await $0.run(3, settle: 0.5); await $0.empty(); await $0.run(0.03) }
        await strip("s-again", every: 0.06, frames: 16) {
            await $0.open(); await $0.play([.sweep, .keep, .sweep]); await $0.run(2); $0.model.openReview(); await $0.run(3, settle: 0.5)
            await $0.empty(); await $0.run(3, settle: 1); $0.model.keepSweeping(); await $0.run(0.03)
        }
        await strip("s-first", every: 0.18, frames: 16) { await $0.open(); $0.model.stage.showHow() }
        await strip("s-return", every: 0.15, frames: 16) { await $0.reopened() }
        await shoot("11-return") { await $0.reopened(); await $0.run(6, settle: 0.6) }
        await shoot("10-large", CGSize(width: 1720, height: 1100)) { await $0.open(); await $0.play([.sweep, .keep, .sweep]); await $0.run(2.5, settle: 0.6) }
    }
}

extension Studio {
    func play(_ acts: [AppModel.Act]) async {
        for act in acts {
            model.play(act)
            await run(0.9, settle: 0.02)
        }
    }

    /// Holds the card with the mouse, this far from its place.
    func pull(_ x: Double) async {
        let world = model.stage.world, from = world.cardCenter + Vec2(40, 90)
        model.stage.grab(at: from, time: 0)
        for i in 1...20 {
            model.stage.drag(Vec2(x, -abs(x) * 0.06) * Double(i) / 20, time: Double(i) / 60)
            await run(1.0 / 60, settle: 0)
        }
        await run(0.4, settle: 0.3)
    }

    /// As if Photos took everything that was swept.
    func empty() async {
        model.pretendDeleting()
        await run(1.0 / 60, settle: 0.04)
        model.moved(Set(model.swept.map(\.id)))
    }

    /// Swept a few, closed the app and opened it again.
    func reopened() async {
        await open()
        await play([.sweep, .sweep, .sweep, .keep, .sweep])
        model.stage.world.clear()
        model.begin(with: Self.design.map(\.item))
        await run(0.03)
    }

    /// The choices of the design: five away, two kept.
    func seeded(_ props: [Prop] = design) async {
        await open(props)
        await play([.sweep, .keep, .sweep, .sweep, .sweep, .keep, .sweep])
        await run(2.5, settle: 0.4)
    }
}
#endif
