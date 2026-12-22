#if STUDIO
import AVFoundation
import AppKit
import SwiftUI
import SweepCore

/// `Sweep --measure <photos> <out> [speed|video|sound|calm|voice|settings|knock|window]`: things you cannot see in one picture.
@MainActor
enum Measure {
    static func run(photos: String, out: String, only: [String]) async {
        let source = Studio.folder(photos)
        for (name, work) in [("speed", speed), ("video", video), ("sound", sound), ("calm", calm), ("voice", voice), ("settings", settings), ("knock", knock), ("window", window)] as [(String, (@escaping (String, Int) -> CGImage?, String) async -> Void)] {
            guard only.isEmpty || only.contains(name) else { continue }
            print("== \(name)")
            await work(source, out)
        }
    }

    // MARK: How long one picture takes

    private static func speed(_ source: @escaping (String, Int) -> CGImage?, _ out: String) async {
        // The app takes at most 8 presses a second. The last one is far beyond what anyone can do.
        for (name, items, pause) in [("one video", 1, 0.0), ("a full pile from last time", 0, 0.0), ("holding the arrow key", 40, 0.12), ("80 at once", 80, 0.0)] as [(String, Int, Double)] {
          // Other programs use the graphics chip too. The same thing five times, and the quickest of each picture, is what ours costs.
          var steps: [[Double]] = [], gpus: [[Double]] = [], most = 0
          for _ in 0..<(items == 80 ? 2 : 5) {
            let studio = Studio(picture: source), stage = studio.model.stage, world = stage.world
            await studio.open()
            var step: [Double] = [], gpu: [Double] = []
            func beat() {
                let a = CACurrentMediaTime()
                stage.advance(1 / 120)
                let b = CACurrentMediaTime()
                stage.film(0, dark: false, scale: 2)
                step.append((b - a) * 1000); gpu.append((stage.renderer?.lastGPU ?? 0) * 1000)
                most = max(most, world.flakeCount)
            }
            if items == 0 {
                let photos = (0..<12).map { World.Photo(id: "x\($0)", bytes: 4_820_000_000, aspect: 0.8) }
                stage.pour(photos) { source(["ocean", "concert", "rain", "mist"][(Int($0.dropFirst()) ?? 0) % 4], 500) }
            }
            for i in 0..<items {
                let photo = World.Photo(id: "x\(i)", bytes: 4_820_000_000, aspect: 0.8)
                world.show([photo])
                if let picture = source(["ocean", "concert", "rain", "mist"][i % 4], 500) { stage.put([photo.id: picture]) }
                world.throwTop(.away)
                for _ in 0..<Int(pause * 120) { beat() }
            }
            for _ in 0..<(items == 40 ? 60 : 180) { beat() }
            steps.append(step); gpus.append(gpu)
          }
            func text(_ runs: [[Double]]) -> String {
                let s = runs[0].indices.map { i in runs.map { $0[i] }.min() ?? 0 }.sorted()
                return String(format: "median %.2f, 99%% under %.2f, worst %.2f ms", s[s.count / 2], s[s.count * 99 / 100], s.last ?? 0)
            }
            print("\(name): up to \(most) flakes\n   physics  \(text(steps))\n   graphics \(text(gpus))")
        }
    }

    // MARK: Video on the paper

    private static func video(_ source: @escaping (String, Int) -> CGImage?, _ out: String) async {
        // ffmpeg made these: a picture with a big arrow up, once filmed upright and once with the phone on its side.
        let folder = out
        MediaLoader.demoVideo = { id in URL(fileURLWithPath: "\(folder)/\(id == "ocean" ? "upright" : "side").mov") }
        for (name, plays) in [("ocean", 0), ("concert", 1)] {
            let studio = Studio(picture: source), model = studio.model
            await studio.open()
            if plays == 1 { model.play(.keep); await studio.run(1.5) }
            model.togglePlay()
            var frames = 0, first: Double?
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < 1.6 {
                let was = model.stage.renderer?.photos[name]?.texture
                model.stage.advance(1 / 60)
                if model.stage.renderer?.photos[name]?.texture !== was { frames += 1; first = first ?? CACurrentMediaTime() - start }
                await studio.rest(1.0 / 60)
            }
            await studio.run(0.01, settle: 0.3)
            studio.save("video-\(name)", in: out)
            print("\(name): \(frames) frames in 1.6 s, first after \(String(format: "%.2f", first ?? -1)) s, at \(String(format: "%.2f", model.reel.place ?? -1)), failed \(model.reel.failed)")
            model.togglePlay()
            model.seek(to: 0.9)
            for _ in 0..<30 { model.stage.advance(1 / 60); await studio.rest(1.0 / 60) }
            print("  paused \(!model.reel.isPlaying), jumped to \(String(format: "%.2f", model.reel.place ?? -1))")
            model.play(.sweep)
            await studio.run(0.34, settle: 0.1)
            studio.save("video-\(name)-breaks", in: out)
        }
    }

    // MARK: Sound

    private static func sound(_ source: @escaping (String, Int) -> CGImage?, _ out: String) async {
        for (name, event) in [("whoosh", .whoosh), ("smash-5gb", .smash(1)), ("smash-small", .smash(0.05)), ("thud-5gb", .thud(1)), ("thud-small", .thud(0.05))] as [(String, World.Event)] {
            _ = SoundBox.samples(event)
            let begin = CACurrentMediaTime()
            guard let samples = SoundBox.samples(event) else { print(name, "silent"); continue }
            let took = (CACurrentMediaTime() - begin) * 1000
            let peak = samples.map(abs).max() ?? 0, end = samples.suffix(200).map(abs).max() ?? 0
            let loud = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
            print(String(format: "%@: %.2f s, peak %.2f, average %.3f, last 5 ms %.4f, start %.4f, made in %.2f ms", name, Double(samples.count) / SoundBox.rate, peak, loud, end, abs(samples[0]), took))
            write(samples, to: "\(out)/\(name).wav")
        }
        // How long the main thread waits for the engine. Nothing is scheduled, so this is silent.
        let engine = AVAudioEngine(), format = AVAudioFormat(standardFormatWithSampleRate: SoundBox.rate, channels: 1)
        let a = CACurrentMediaTime()
        for _ in 0..<8 { let player = AVAudioPlayerNode(); engine.attach(player); engine.connect(player, to: engine.mainMixerNode, format: format) }
        engine.mainMixerNode.outputVolume = 0
        let b = CACurrentMediaTime()
        try? engine.start()
        let c = CACurrentMediaTime()
        engine.pause()
        try? await Task.sleep(for: .seconds(0.5))
        let d = CACurrentMediaTime()
        try? engine.start()
        let e = CACurrentMediaTime()
        engine.stop()
        print(String(format: "engine: set up %.1f ms, first start %.1f ms, start after a pause %.1f ms", (b - a) * 1000, (c - b) * 1000, (e - d) * 1000))
    }

    static func write(_ samples: [Float], to path: String) {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: SoundBox.rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let data = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (i, v) in samples.enumerated() { data[0][i] = v }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: SoundBox.rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        try? FileManager.default.removeItem(atPath: path)
        if let file = try? AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: settings) { try? file.write(from: buffer) }
    }

    // MARK: Reduce Motion

    private static func calm(_ source: @escaping (String, Int) -> CGImage?, _ out: String) async {
        let studio = Studio(picture: source), model = studio.model, world = model.stage.world
        await studio.open()
        world.calm = true
        model.play(.sweep)
        let flying = world.shreds.flatMap(\.flakes).filter { $0.state != .rest }.count
        model.stage.advance(1 / 120)
        print("after one beat: \(flying) flakes in the air, shake \(world.shake), pull \(world.pull), top home \(world.topIsHome)")
        model.play(.keep); model.play(.sweep)
        await studio.run(0.05, settle: 0.4)
        studio.save("calm", in: out)
        model.play(.takeBack); model.stage.advance(1 / 120)
        print("taken back: \(model.sweptCount) swept, top is \(world.top?.id ?? "nothing"), flying \(world.shreds.flatMap(\.flakes).filter { $0.state != .rest }.count)")
        model.openReview(); model.stage.advance(1 / 120)
        await studio.run(0.02, settle: 0.6)
        studio.save("calm-review", in: out)
        model.moved(Set(model.swept.map(\.id))); model.stage.advance(1 / 120)
        print("done: \(world.flakeCount) flakes")
    }

    // MARK: VoiceOver

    private static func voice(_ source: @escaping (String, Int) -> CGImage?, _ out: String) async {
        // The same switch VoiceOver turns on. Without it SwiftUI does not build the tree.
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let studio = Studio(live: true, picture: source), model = studio.model
        await studio.open()
        await studio.rest(0.5)
        print("window children:", studio.window.accessibilityChildren()?.count ?? -1, "content:", studio.window.contentView?.accessibilityChildren()?.count ?? -1)
        func ask(_ object: NSObject, _ name: String) -> Any? { object.responds(to: Selector(name)) ? object.value(forKey: name) : nil }
        func walk(_ element: Any, _ depth: Int) {
            guard let e = element as? NSObject, depth < 30 else { return }
            let label = ["accessibilityLabel", "accessibilityTitle"].compactMap { ask(e, $0) }.map { ($0 as? NSAttributedString)?.string ?? "\($0)" }.first { !$0.isEmpty } ?? ""
            let value = ask(e, "accessibilityValue").map { "\($0)" } ?? "", role = (ask(e, "accessibilityRole") as? String ?? "-").replacingOccurrences(of: "AX", with: "")
            let actions = (ask(e, "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []).map(\.name)
            let help = ask(e, "accessibilityHelp") as? String ?? ""
            let shown = (ask(e, "isAccessibilityElement") as? Bool ?? false) && (role != "Group" || !label.isEmpty)
            if shown {
                print(String(repeating: "  ", count: depth) + role, "\"\(label)\"", value.isEmpty || value == label ? "" : "= \(value.prefix(60))",
                      help.isEmpty ? "" : "(\(help))", actions.isEmpty ? "" : "actions: \(actions.joined(separator: ", "))")
            }
            for child in ask(e, "accessibilityChildren") as? [Any] ?? [] { walk(child, shown ? depth + 1 : depth) }
        }
        print("-- cards"); if let view = studio.window.contentView { walk(view, 0) }
        model.play(.sweep); await studio.run(2); model.play(.sweep); await studio.run(3)
        model.openReview(); await studio.run(2, settle: 0.6)
        print("-- review"); if let view = studio.window.contentView { walk(view, 0) }
        model.moved(Set(model.swept.map(\.id))); await studio.run(0.2, settle: 0.6)
        print("-- done"); if let view = studio.window.contentView { walk(view, 0) }
    }

    // MARK: Settings

    private static func settings(_ source: @escaping (String, Int) -> CGImage?, _ out: String) async {
        for dark in [false, true] {
            let studio = Studio(dark: dark, picture: source)
            await studio.open()
            let host = NSHostingView(rootView: SettingsView(model: studio.model))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.isReleasedWhenClosed = false
            await studio.rest(0.4)
            guard let rep = Studio.sheet(host.bounds.size, 2) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            if let picture = rep.cgImage { Studio.write(picture, to: "\(out)/settings\(dark ? "-dark" : "").png") }
            print("settings \(host.bounds.size)")
        }
    }

    // MARK: In a real window

    /// The only check that needs a window on the screen: the clock of the display, the drawing into the window, and the blow.
    /// It is fully transparent and lets every click through, so nobody sees or feels it.
    private static func window(_ source: @escaping (String, Int) -> CGImage?, _ out: String) async {
        NSApp.setActivationPolicy(.accessory)
        let studio = Studio(live: true, picture: source), model = studio.model, window = studio.window
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        model.begin(with: Studio.design.map(\.item))
        await studio.rest(2.5)
        guard let view = find(window.contentView) else { return print("no stage") }
        func used() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
        func watch(_ name: String, _ seconds: Double) async {
            let beats = view.beats, drawn = view.drawn, cpu = used(), home = window.frame.origin, begin = CACurrentMediaTime()
            var far = 0.0
            while CACurrentMediaTime() - begin < seconds {
                far = max(far, hypot(window.frame.origin.x - home.x, window.frame.origin.y - home.y))
                await studio.rest(0.004)
            }
            print(String(format: "%@: %d beats, %d pictures and %.0f%% of one core in %.1f s; the window moved %.0f points and is %.1f from home", name, view.beats - beats, view.drawn - drawn,
                         (used() - cpu) / seconds * 100, seconds, far, hypot(window.frame.origin.x - home.x, window.frame.origin.y - home.y)))
        }
        await watch("at rest", 2)
        // The colour, the lid and the number follow the hand.
        let hand = Task {
            let begin = CACurrentMediaTime()
            model.stage.grab(at: model.stage.world.cardCenter + Vec2(20, 60), time: begin)
            while !Task.isCancelled {
                let t = CACurrentMediaTime()
                model.stage.drag(Vec2(230 * sin((t - begin) * 4), 0), time: t)
                await studio.rest(0.004)
            }
            model.stage.drag(Vec2(20, 0), time: CACurrentMediaTime()); await studio.rest(0.2)
            model.stage.letGo(time: CACurrentMediaTime())
        }
        await watch("a card pulled left and right", 3)
        hand.cancel()
        await studio.rest(2)
        model.play(.sweep, Vec2(-2600, -200))
        await watch("a heavy throw", 1.5)
        await studio.rest(6)
        await watch("at rest again", 2)
        window.orderOut(nil)
    }

    private static func find(_ view: NSView?) -> StageView? {
        guard let view else { return nil }
        return view as? StageView ?? view.subviews.lazy.compactMap(find).first
    }

    // MARK: The blow to the window

    private static func knock(_ source: @escaping (String, Int) -> CGImage?, _ out: String) async {
        for heavy in [0.02, 0.2, 1.0] {
            var blow = Blow(home: CGPoint(x: 300, y: 200))
            blow.hit(heavy)
            var far = 0.0, time = 0.0
            while let at = blow.step(1 / 120), time < 3 { far = max(far, hypot(at.x - 300, at.y - 200)); time += 1 / 120 }
            print(String(format: "weight %.2f: the window moves %.1f points and is back after %.2f s", heavy, far, time))
        }
    }
}
#endif
