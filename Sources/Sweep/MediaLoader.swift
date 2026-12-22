import AVFoundation
import AppKit
import Photos

/// Gets pictures and video from Photos. Photos does the iCloud downloading; the app itself never talks to a server.
@MainActor
final class MediaLoader {
    struct Details: Equatable {
        let name: String
        /// The original is still in iCloud, so playing it streams.
        let inCloud: Bool
    }

    #if STUDIO
    /// The demo library, for pictures of the app without a Photos library.
    var demo: ((String, Int) -> CGImage?)?
    var demoDetails: [String: Details] = [:]
    nonisolated(unsafe) static var demoVideo: (@Sendable (String) -> URL?)?
    #endif

    /// The picture for a print: fitted inside 1800 x 1800 pixels. Nil when Photos cannot deliver it.
    func image(_ id: String) async -> CGImage? {
        #if STUDIO
        if let demo { return demo(id, 1800) }
        #endif
        return await Self.request(id: id, longest: 1800, network: true)
    }

    /// Small picture for the review. Never goes to iCloud, Photos keeps small copies on the Mac.
    func thumb(_ id: String) async -> CGImage? {
        #if STUDIO
        if let demo { return demo(id, 700) }
        #endif
        return await Self.request(id: id, longest: 700, network: false)
    }

    /// The file name Photos keeps for the original.
    func details(for id: String) async -> Details? {
        #if STUDIO
        if let known = demoDetails[id] { return known }
        #endif
        return await Task.detached {
            guard let asset = Self.asset(id) else { return nil }
            let all = PHAssetResource.assetResources(for: asset)
            guard let main = all.first(where: { $0.type == .video || $0.type == .photo }) ?? all.first else { return nil }
            // Not public API, like the file size. When it ever goes away the little cloud is simply not shown.
            let key = "locallyAvailable"
            let here = main.responds(to: NSSelectorFromString("isLocallyAvailable")) ? main.value(forKey: key) as? Bool : nil
            return Details(name: main.originalFilename, inCloud: here == false)
        }.value
    }

    nonisolated private static func asset(_ id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    nonisolated private static func request(id: String, longest: Int, network: Bool) async -> CGImage? {
        guard let asset = asset(id) else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat // one answer, never a blurry first one
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = network
        let image: NSImage? = await withCheckedContinuation { continuation in
            var finished = false
            PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: longest, height: longest), contentMode: .aspectFit, options: options
            ) { image, info in
                if finished { return }
                let failed = info?[PHImageErrorKey] != nil || (info?[PHImageCancelledKey] as? Bool) == true
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if degraded && !failed { return }
                finished = true
                continuation.resume(returning: image)
            }
        }
        return image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    nonisolated static func playerItem(for id: String) async -> AVPlayerItem? {
        #if STUDIO
        if let demoVideo { return demoVideo(id).map { AVPlayerItem(url: $0) } }
        #endif
        guard let asset = asset(id) else { return nil }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic
        return await withCheckedContinuation { continuation in
            var finished = false
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                if finished { return }
                finished = true
                continuation.resume(returning: item)
            }
        }
    }
}
