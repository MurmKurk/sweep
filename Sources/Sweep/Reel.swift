import AVFoundation
import Observation
import QuartzCore
import SweepCore

/// Plays the video of the top card. It draws nothing itself: it hands its frames to the stage, so the video plays on the
/// paper, bends with it, and breaks into pieces with the frame that was showing.
@MainActor @Observable
final class Reel {
    private(set) var isPlaying = false
    private(set) var isWaiting = false
    private(set) var failed = false
    /// 0 to 1, or nil while this video has not been touched.
    private(set) var place: Double?

    /// The item it belongs to.
    @ObservationIgnored private(set) var id: String?
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var output: AVPlayerItemVideoOutput?
    @ObservationIgnored private var turns = 0
    @ObservationIgnored private var length = 0.0
    @ObservationIgnored private var watchers: [NSKeyValueObservation] = []
    @ObservationIgnored private var end: NSObjectProtocol?
    @ObservationIgnored private var opening: Task<Bool, Never>?
    @ObservationIgnored private var wanted: Double?
    @ObservationIgnored private var seeking = false
    /// A frame can still arrive until this moment, also while the video is paused.
    @ObservationIgnored private var restless = 0.0

    var isBusy: Bool { isPlaying || CACurrentMediaTime() < restless }

    func start(_ item: Item, _ loader: MediaLoader, sound: Bool) { if id != item.id || !isPlaying { toggle(item, loader, sound: sound) } }

    func toggle(_ item: Item, _ loader: MediaLoader, sound: Bool) {
        if id == item.id, isPlaying {
            player?.pause()
            isPlaying = false
            return
        }
        claim(item)
        isPlaying = true
        place = place ?? 0
        Task {
            guard await open(item, sound: sound), id == item.id, isPlaying else { return }
            player?.play()
        }
    }

    /// Goes to a place in the video. Only the newest request counts, so skimming never falls behind the pointer.
    func seek(_ item: Item, to target: Double, _ loader: MediaLoader, sound: Bool) {
        claim(item)
        let target = min(0.999, max(0, target))
        place = target
        wanted = target
        Task {
            guard await open(item, sound: sound), id == item.id, !seeking else { return }
            seeking = true
            while let next = wanted, id == item.id {
                wanted = nil
                restless = CACurrentMediaTime() + 1.5
                await player?.seek(to: CMTime(seconds: length * next, preferredTimescale: 600), toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity)
                restless = CACurrentMediaTime() + 0.5
            }
            seeking = false
        }
    }

    func setSound(_ on: Bool) { player?.isMuted = !on }

    func stop() {
        player?.pause()
        watchers = []
        if let end { NotificationCenter.default.removeObserver(end) }
        end = nil
        opening?.cancel()
        opening = nil
        player = nil
        output = nil
        id = nil
        wanted = nil
        seeking = false
        restless = 0
        if isPlaying { isPlaying = false }
        if isWaiting { isWaiting = false }
        if failed { failed = false }
        if place != nil { place = nil }
    }

    /// The newest frame, if there is one since the last time you asked, and how it lies.
    func frame() -> (picture: CVPixelBuffer, turns: Int)? {
        guard let output, let player else { return nil }
        let now = output.itemTime(forHostTime: CACurrentMediaTime())
        if isPlaying, wanted == nil, length > 0 {
            let at = min(1, max(0, player.currentTime().seconds / length))
            if abs(at - (place ?? -1)) * length > 0.1 { place = at }
        }
        guard output.hasNewPixelBuffer(forItemTime: now), let picture = output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: nil) else { return nil }
        return (picture, turns)
    }

    private func claim(_ item: Item) {
        guard id != item.id else { return }
        stop()
        id = item.id
        length = item.duration
    }

    /// Gets the video ready. Photos streams it from iCloud when it is not on this Mac, so the first frame can take a moment.
    private func open(_ item: Item, sound: Bool) async -> Bool {
        if player != nil { return true }
        if let opening { return await opening.value }
        isWaiting = true
        let task = Task { [weak self] () -> Bool in
            guard let source = await MediaLoader.playerItem(for: item.id) else { return false }
            let track = try? await source.asset.loadTracks(withMediaType: .video).first
            let shape = try? await track?.load(.naturalSize, .preferredTransform)
            guard let self, self.id == item.id, !Task.isCancelled else { return false }
            self.attach(source, shape?.0 ?? CGSize(width: item.pixelWidth, height: item.pixelHeight), shape?.1 ?? .identity, sound)
            return true
        }
        opening = task
        let ready = await task.value
        if id == item.id, !ready {
            failed = true
            isPlaying = false
            isWaiting = false
        }
        return ready
    }

    private func attach(_ source: AVPlayerItem, _ size: CGSize, _ transform: CGAffineTransform, _ sound: Bool) {
        // Frames no bigger than the print needs, in the colours of the stage. HDR video is brought back to that range.
        let k = min(1, 1920 / max(1, max(size.width, size.height)))
        let out = AVPlayerItemVideoOutput(outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferWidthKey as String: Int(size.width * k / 2) * 2,
            kCVPixelBufferHeightKey as String: Int(size.height * k / 2) * 2,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        source.add(out)
        output = out
        turns = Int((atan2(transform.b, transform.a) / (.pi / 2)).rounded()) & 3
        let new = AVPlayer(playerItem: source)
        new.isMuted = !sound
        player = new
        watchers = [
            source.observe(\.status) { [weak self] source, _ in
                let bad = source.status == .failed
                Task { @MainActor in if bad, self?.player === new { self?.failed = true; self?.isPlaying = false; self?.isWaiting = false } }
            },
            new.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
                let waits = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                Task { @MainActor in if self?.player === new { self?.isWaiting = waits } }
            },
        ]
        end = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: source, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isPlaying = false
                self?.place = 0
                self?.restless = CACurrentMediaTime() + 0.5
                new.seek(to: .zero)
            }
        }
    }

    #if STUDIO
    func pretend(_ id: String?, place: Double?, playing: Bool) { self.id = nil; self.place = place; isPlaying = playing }
    #endif
}
