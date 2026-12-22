import AVFoundation
import SweepCore

/// The sounds, made in code: paper and wood, lower and longer the heavier the file. No sound files in the app.
///
/// An actor of its own, because starting the sound of a Mac takes up to 0.3 seconds and a card must not wait for that.
actor SoundBox {
    private let engine = AVAudioEngine()
    private var players: [AVAudioPlayerNode] = []
    private var next = 0
    private var rest: Task<Void, Never>?
    static let rate = 44_100.0
    /// They play by themselves, so they stay between the softest and the loudest sound macOS makes. Measured, see `--measure sound`.
    private static let volume: Float = 0.55

    /// Gets ready while a card is still in the hand, so the first sound is on time.
    func warm() { _ = ready() }

    private func ready() -> Bool {
        // An audio engine that runs for nothing costs battery.
        rest?.cancel()
        rest = Task {
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { engine.pause() }
        }
        if players.isEmpty {
            players = (0..<8).map { _ in AVAudioPlayerNode() }
            let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1)
            for player in players { engine.attach(player); engine.connect(player, to: engine.mainMixerNode, format: format) }
        }
        return engine.isRunning || (try? engine.start()) != nil
    }

    func play(_ event: World.Event) {
        guard let samples = Self.samples(event), let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let out = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { out[0].update(from: $0.baseAddress!, count: samples.count) }
        guard ready() else { return }
        let player = players[next]
        next = (next + 1) % players.count
        player.stop()
        player.scheduleBuffer(buffer, completionHandler: nil)
        player.play()
    }

    /// The sound of something that happened, as samples between -1 and 1. Nil when it is silent.
    static func samples(_ event: World.Event) -> [Float]? {
        switch event {
        case .whoosh:
            return mix([(swish(from: 500, to: 2600, length: 0.24), 0.14)])
        case .smash(let heavy):
            let m = heavy.squareRoot()
            return mix([(snaps(Int(70 + 330 * m), length: 0.35 + 0.6 * m), Float(0.2 + 0.2 * m)), (boom(from: 190 - 80 * m, length: 0.2 + 0.3 * m), Float(0.1 + 0.35 * m))])
        case .thud(let heavy):
            let m = heavy.squareRoot()
            return mix([(boom(from: 160 - 60 * m, length: 0.16 + 0.15 * m), Float(0.1 + 0.2 * m)), (snaps(8, length: 0.06), 0.05)])
        case .kept, .reformed, .parked:
            return nil
        }
    }

    /// Adds the parts up, each exactly as loud as asked at its loudest moment. The levels stay under 1 together, so nothing can ever blast.
    private static func mix(_ parts: [(sound: [Float], level: Float)]) -> [Float] {
        var out = [Float](repeating: 0, count: parts.map(\.sound.count).max() ?? 0)
        for (sound, level) in parts {
            let peak = sound.reduce(0) { max($0, abs($1)) }
            guard peak > 0 else { continue }
            for i in sound.indices { out[i] += sound[i] * level * volume / peak }
        }
        // Two milliseconds to come in, so nothing clicks.
        for i in 0..<min(88, out.count) { out[i] *= Float(i) / 88 }
        return out
    }

    /// Something heavy lands: a tone that falls.
    private static func boom(from: Double, length: Double) -> [Float] {
        let n = Int(length * rate)
        var phase = 0.0
        return (0..<n).map { i in
            let t = Double(i) / Double(n)
            phase += from * pow(45 / from, t) / rate
            return Float(sin(phase * 2 * .pi) * pow(0.001, t))
        }
    }

    /// Air along paper: noise through a narrow band that slides up.
    private static func swish(from: Double, to: Double, length: Double) -> [Float] {
        let n = Int(length * rate)
        var low = 0.0, band = 0.0
        return (0..<n).map { i in
            let t = Double(i) / Double(n), f = 2 * sin(.pi * from * pow(to / from, t) / rate)
            band += f * (Double(noise[i % noise.count]) - low - 1.25 * band)
            low += f * band
            return Float(band * sin(.pi * t))
        }
    }

    /// Paper that breaks is a shower of tiny snaps: a few loud ones and very many soft ones, most of them right after the blow.
    private static func snaps(_ count: Int, length: Double) -> [Float] {
        var out = [Float](repeating: 0, count: Int(length * rate))
        for _ in 0..<count {
            let u = Double.random(in: 0..<1), at = Int(u * u * 0.9 * Double(out.count)), size = Int.random(in: 80...360)
            // Holding each value longer makes a snap deeper.
            let hold = Int.random(in: 1...4), from = Int.random(in: 0..<noise.count - 400)
            var force = Float(pow(Double.random(in: 0.06...1), -0.5) * (1 - 0.9 * u))
            let fade = Float(exp(-6 / Double(size)))
            for i in 0..<min(size, out.count - at) {
                out[at + i] += noise[from + i / hold] * force
                force *= fade
            }
        }
        return out
    }

    /// Made once: drawing fresh numbers during a crash would cost a picture on the screen.
    private static let noise: [Float] = (0..<65_536).map { _ in .random(in: -1...1) }
}
