import Foundation
import Photos

public enum Deleter {
    public enum Failure: Error { case nothingFound, cancelled, failed(String) }

    /// Moves the items to Recently Deleted in one go. macOS asks for confirmation itself, once for the whole batch,
    /// and keeps them for 30 days. Sweep never deletes anything for good.
    /// Returns the items that were handed to Photos; one that left the library in the meantime is not among them.
    public static func moveToRecentlyDeleted(ids: [String]) async throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard assets.count > 0 else { throw Failure.nothingFound }
        var found: Set<String> = []
        assets.enumerateObjects { asset, _, _ in found.insert(asset.localIdentifier) }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets)
            }
        } catch let error as NSError where error.domain == PHPhotosErrorDomain
            && error.code == PHPhotosError.userCancelled.rawValue {
            throw Failure.cancelled
        } catch {
            throw Failure.failed(error.localizedDescription)
        }
        return found
    }
}
