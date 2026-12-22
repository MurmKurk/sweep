import AVFoundation
import CoreGraphics
import Foundation
import SweepCore

/// `Sweep.app/Contents/MacOS/Sweep --probe probe.txt`: loads the library the way the app does and writes how many items
/// there are, how long it took and how fast pictures and video arrive. A check, not a feature.
@MainActor
enum Probe {
    /// The sandbox only allows writing inside the app's own container, so the file lands in its tmp folder.
    static func run(writingTo name: String) async {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(name).path
        var lines: [String] = []
        func timed(_ label: String, _ work: () async -> String) async {
            let start = Date()
            let result = await work()
            lines.append(String(format: "%@: %@ (%.2f s)", label, result, Date().timeIntervalSince(start)))
        }
        func size(_ image: CGImage?) -> String { image.map { "\($0.width)x\($0.height)" } ?? "NIL" }

        let access = await Library.requestAccess()
        lines.append("access: \(access)")
        if access != .denied {
            let cache = SizeCache(url: SizeCache.defaultURL)
            let loaded = await Library.load(known: cache.entries)
            cache.replace(with: loaded.sizes)
            let items = loaded.items.sorted { $0.bytes > $1.bytes }
            let videos = items.filter { $0.kind == .video }, photos = items.filter { $0.kind == .photo }
            lines.append("items: \(items.count) (photos \(photos.count), videos \(videos.count))")
            lines.append(String(format: "load: %.2f s (listing %.2f s)", loaded.seconds, loaded.listSeconds))
            lines.append("total: \(Format.bytes(items.reduce(0) { $0 + $1.bytes })), videos: \(Format.bytes(videos.reduce(0) { $0 + $1.bytes }))")
            lines.append("size unknown (0 bytes): \(items.filter { $0.bytes == 0 }.count)")

            let loader = MediaLoader()
            for item in videos.prefix(6) + photos.prefix(4) {
                await timed("picture of \(item.kind.rawValue), \(Format.bytes(item.bytes))") { size(await loader.image(item.id)) }
                await timed("  small one") { size(await loader.thumb(item.id)) }
                await timed("  name and place") { await loader.details(for: item.id).map { $0.inCloud ? "in iCloud" : "on this Mac" } ?? "NIL" }
            }
            if let video = videos.first {
                // The way the cards play it: frames through the reel, no player view.
                let reel = Reel()
                func frames(for seconds: Double) async -> Int {
                    var seen = 0
                    for _ in 0..<Int(seconds * 60) {
                        if reel.frame() != nil { seen += 1 }
                        try? await Task.sleep(for: .milliseconds(16))
                    }
                    return seen
                }
                reel.toggle(video, loader, sound: false)
                await timed("frames in 8 s of a \(Format.bytes(video.bytes)) video") { "\(await frames(for: 8)), failed \(reel.failed)" }
                reel.toggle(video, loader, sound: false)
                for place in [0.5, 0.9, 0.2, 0.7, 0.35] {
                    await timed("frame at \(Int(place * 100))%") {
                        reel.seek(video, to: place, loader, sound: false)
                        for _ in 0..<600 {
                            if reel.frame() != nil { return "ok" }
                            try? await Task.sleep(for: .milliseconds(8))
                        }
                        return "NIL"
                    }
                }
                reel.stop()
            }
        }
        try? lines.joined(separator: "\n").appending("\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
