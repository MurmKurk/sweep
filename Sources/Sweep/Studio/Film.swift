#if STUDIO
import AVFoundation
import AppKit
import SweepCore

/// `Sweep --film <folder> [preview]`: the app plays a scene and films itself, picture by picture, with the sounds it makes.
///
/// Nothing is recorded from a screen. The table runs on the clock of the film, and SwiftUI's own animations are slowed
/// down by as much as making the film takes longer than watching it. So every picture is sharp and none is ever dropped.
@MainActor
final class Film {
    private let studio: Studio, writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let scale: Double
    /// When the last picture was due, and the most one ever took too long.
    private var due: Double
    private var frames = 0, late = (by: 0.0, at: 0.0)
    private var pointer = Vec2(900, 640), hand = NSCursor.arrow
    /// The video that plays, and since when.
    private var video: (id: String, since: Double, length: Double)?
    private var heard: [(at: Double, event: World.Event)] = []

    private var model: AppModel { studio.model }
    private var stage: Stage { studio.model.stage }
    private var time: Double { Double(frames) / 60 }

    static func run(_ folder: String, only: String?) async {
        let preview = only == "preview"
        Motion.slow = preview ? 5 : 10
        let studio = Studio(props: Studio.demo, picture: Studio.scenes())
        for name in DemoPhotos.names { _ = studio.model.loader.demo?(name, 1800) }
        await studio.open(Studio.demo)
        await studio.rest(0.5)
        guard let film = Film(studio, URL(fileURLWithPath: "\(folder)/film.mov"), scale: preview ? 1 : 2) else { return print("no film") }
        await film.play()
        await film.finish("\(folder)/film.wav")
    }

    private init?(_ studio: Studio, _ file: URL, scale: Double) {
        self.studio = studio
        self.scale = scale
        try? FileManager.default.removeItem(at: file)
        guard let writer = try? AVAssetWriter(outputURL: file, fileType: .mov) else { return nil }
        self.writer = writer
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: MainWindow.size.width * scale, AVVideoHeightKey: MainWindow.size.height * scale,
            AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 0.92],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        ])
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: MainWindow.size.width * scale, kCVPixelBufferHeightKey as String: MainWindow.size.height * scale,
        ])
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        due = CACurrentMediaTime()
        let passOn = studio.model.stage.onEvent
        studio.model.stage.onEvent = { [weak self] event in
            if let self { heard.append((time, event)) }
            passOn?(event)
        }
    }

    // MARK: The scene

    private func play() async {
        let card = stage.plan.card, size = stage.plan.size
        await roll(0.25)
        // A video plays on the paper.
        await move(to: Vec2(card.minX + 36, card.maxY - 36), 0.5)
        model.reel.pretend("sea", place: 0, playing: true)
        video = ("sea", time, 723)
        await roll(0.2)
        await move(to: Vec2(card.midX + 60, card.midY + 90), 0.5)
        await roll(0.2)
        // Pull it, think about it, throw it.
        await fling(Vec2(-205, -22), 0.7, hold: 0.25, flick: Vec2(-190, -10))
        await roll(0.65)
        await move(to: Vec2(card.midX + 40, card.midY + 60), 0.6)
        await fling(Vec2(-90, -14), 0.3, hold: 0, flick: Vec2(-230, -26))
        await roll(0.45)
        // This one stays.
        await move(to: Vec2(card.midX - 50, card.midY + 70), 0.5)
        await fling(Vec2(150, -10), 0.5, hold: 0.12, flick: Vec2(180, -20))
        await roll(0.5)
        // Quick, with the keys.
        for act in [AppModel.Act.sweep, .sweep, .keep, .sweep] {
            model.press(act)
            await roll(0.3)
        }
        await roll(0.9)
        // The pile is real: you can kick it.
        await move(to: Vec2(250, size.height - 40), 0.45)
        await move(to: Vec2(40, size.height - 110), 0.22, poking: true)
        await move(to: Vec2(230, size.height - 60), 0.24, poking: true)
        await roll(0.5)
        // Changed your mind.
        model.press(.takeBack)
        await roll(1.35)
        model.press(.keep)
        await roll(0.6)
        await move(to: Vec2(size.width - 60, 28), 0.7)
        await roll(0.12)
        model.openReview()
        await roll(2.6)
        await move(to: Vec2(size.width - 110, 30), 0.3)
        await roll(0.3)
        model.pretendDeleting()
        await roll(0.02)
        model.moved(Set(model.swept.map(\.id)))
        await roll(2.9)
    }

    /// The pointer moves like a hand: it speeds up, slows down, and never goes quite straight.
    private func move(to goal: Vec2, _ seconds: Double, poking: Bool = false) async {
        let from = pointer, way = goal - from, side = Vec2(-way.y, way.x) * 0.07
        var last = pointer
        await roll(seconds) { [self] u in
            let s = u * u * u * (10 - 15 * u + 6 * u * u)
            pointer = from + way * s + side * sin(.pi * s)
            let over = stage.world.canGrab(pointer)
            hand = over ? .openHand : .arrow
            stage.world.hover(over ? (pointer - stage.world.cardCenter) / (stage.world.cardSize / 2) : nil)
            if poking { stage.world.poke(at: pointer, velocity: (pointer - last) * 60) }
            last = pointer
        }
    }

    private func fling(_ way: Vec2, _ seconds: Double, hold: Double, flick: Vec2) async {
        let from = pointer
        hand = .closedHand
        stage.grab(at: from, time: time)
        func go(_ to: Vec2) { pointer = from + to; stage.drag(to, time: time + 1.0 / 60) }
        await roll(seconds) { u in go(way * (u * u * (3 - 2 * u))) }
        if hold > 0 { await roll(hold) { u in go(way + Vec2(sin(u * 5) * 3, sin(u * 7) * 2)) } }
        let start = pointer - from
        await roll(0.1) { u in go(start + flick * u * u) }
        stage.letGo(time: time)
        if video != nil { model.reel.pretend(nil, place: nil, playing: false) }
        video = nil
        hand = .arrow
    }

    // MARK: The camera

    private func roll(_ seconds: Double, _ act: ((Double) -> Void)? = nil) async {
        let count = max(1, Int((seconds * 60).rounded()))
        for i in 1...count {
            act?(Double(i) / Double(count))
            if let video {
                if let frame = DemoPhotos.image(video.id, longest: scale > 1 ? 1330 : 1000, time: 2 + time - video.since) { stage.put([video.id: frame]) }
                model.reel.pretend(video.id, place: (time - video.since) / video.length, playing: true)
            }
            stage.advance(1 / 120)
            stage.film(1 / 120, dark: studio.dark, scale: scale)
            frames += 1
            // Every picture gets the same time. One that takes longer moves the rest along, so nothing ever has to catch up.
            due += Motion.slow / 60
            let now = CACurrentMediaTime()
            if now - due > late.by { late = (now - due, time) }
            due = max(due, now)
            await studio.rest(max(0.003, due - now))
            await shoot()
        }
    }

    private func shoot() async {
        while !input.isReadyForMoreMediaData { await studio.rest(0.002) }
        var made: CVPixelBuffer?
        guard let picture = studio.picture(scale: scale), let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess,
              let made, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return print("no picture at", time) }
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        let w = CVPixelBufferGetWidth(made), h = CVPixelBufferGetHeight(made)
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(made), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(made), space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        context.draw(picture, in: CGRect(x: 0, y: 0, width: w, height: h))
        studio.drawButtons(in: context, scale: scale)
        // The pointer, a bit bigger than life.
        let image = hand.image, k = scale * 1.35, spot = hand.hotSpot
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(x: pointer.x * scale - spot.x * k, y: Double(h) - pointer.y * scale - (image.size.height - spot.y) * k, width: image.size.width * k, height: image.size.height * k))
        NSGraphicsContext.restoreGraphicsState()
        adaptor.append(made, withPresentationTime: CMTime(value: CMTimeValue(frames - 1), timescale: 60))
    }

    private func finish(_ sound: String) async {
        input.markAsFinished()
        await writer.finishWriting()
        var mix = [Float](repeating: 0, count: Int((time + 0.5) * SoundBox.rate))
        for (at, event) in heard {
            guard let samples = SoundBox.samples(event) else { continue }
            let from = Int(at * SoundBox.rate)
            for i in samples.indices where from + i < mix.count { mix[from + i] += samples[i] }
        }
        // Blows that fall together stay below full strength.
        Measure.write(mix.map { tanh($0) }, to: sound)
        print(String(format: "%d pictures, %.1f s, %d sounds, one picture took %.0f of %.0f ms too long, at %.1f s", frames, time, heard.count,
                     late.by * 1000, Motion.slow / 60 * 1000, late.at))
    }
}
#endif
