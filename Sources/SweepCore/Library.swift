import Foundation
import Photos

public enum Library {
    public enum Access: Sendable { case granted, limited, denied, notDetermined }

    public static func access() -> Access {
        map(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    /// Shows the system prompt the first time. Returns the final state.
    public static func requestAccess() async -> Access {
        map(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    private static func map(_ status: PHAuthorizationStatus) -> Access {
        switch status {
        case .authorized: .granted
        case .limited: .limited
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    public struct Loaded: Sendable {
        public let items: [Item]
        /// Every size known after this run, ready to hand to `SizeCache`.
        public let sizes: [String: SizeCache.Entry]
        /// Seconds spent asking PhotoKit, for the `--probe` check.
        public let seconds: Double
        /// Of those, the time spent just listing the items, before any size was asked.
        public let listSeconds: Double
    }

    /// Reads every photo and video once. Sizes come from PhotoKit's own bookkeeping, so nothing is downloaded
    /// from iCloud. Hidden items and the Recently Deleted album are left out.
    ///
    /// Listing takes ~0.1 s for 5,000 items; asking the Photos service for each size takes ~1 ms apiece and cannot
    /// run in parallel (measured), so sizes seen before are taken from `known` and only new or edited items are asked.
    /// `progress(done, total)` is called now and then from a background thread.
    public static func load(known: [String: SizeCache.Entry] = [:],
                            progress: (@Sendable (Int, Int) -> Void)? = nil) async -> Loaded {
        await Task.detached(priority: .userInitiated) {
            let start = Date()
            let options = PHFetchOptions()
            options.includeHiddenAssets = false
            let result = PHAsset.fetchAssets(with: options)
            let listed = Date().timeIntervalSince(start)
            let total = result.count
            var items: [Item] = []
            var sizes: [String: SizeCache.Entry] = [:]
            items.reserveCapacity(total)
            sizes.reserveCapacity(total)
            var done = 0
            result.enumerateObjects { asset, _, _ in
                done += 1
                if done % 100 == 0 { progress?(done, total) }
                guard asset.mediaType == .image || asset.mediaType == .video else { return }
                let modified = asset.modificationDate?.timeIntervalSince1970 ?? 0
                let id = asset.localIdentifier
                let entry: SizeCache.Entry
                if let cached = known[id], cached.modified == modified {
                    entry = cached
                } else {
                    var bytes: Int64 = 0
                    for resource in PHAssetResource.assetResources(for: asset) {
                        // "fileSize" is not public API, but it is what every photo tool reads, and it does not download.
                        bytes += (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
                    }
                    entry = SizeCache.Entry(modified: modified, bytes: bytes)
                }
                sizes[id] = entry
                items.append(Item(
                    id: id, kind: asset.mediaType == .video ? .video : .photo, bytes: entry.bytes,
                    date: asset.creationDate, duration: asset.duration,
                    isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot), isFavorite: asset.isFavorite,
                    pixelWidth: asset.pixelWidth, pixelHeight: asset.pixelHeight
                ))
            }
            progress?(total, total)
            return Loaded(items: items, sizes: sizes, seconds: Date().timeIntervalSince(start), listSeconds: listed)
        }.value
    }
}
