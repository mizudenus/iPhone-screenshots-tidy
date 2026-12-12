import CoreGraphics
import Foundation
import Photos
import UIKit

enum PhotoLibraryError: LocalizedError {
    case accessDenied
    case assetMissing
    case imageUnavailable

    var errorDescription: String? {
        switch self {
        case .accessDenied: "Photos access is required to read screenshots."
        case .assetMissing: "This screenshot is no longer in the photo library."
        case .imageUnavailable: "The screenshot image could not be loaded."
        }
    }
}

/// PhotoKit image-request failure with aggregate-only metadata. The message is
/// kept for the on-device error column only; gate reporting uses domain/code and
/// the `inCloud` flag, never the message.
struct PhotoImageError: Error, LocalizedError {
    let underlying: NSError
    let inCloud: Bool

    var errorDescription: String? { underlying.localizedDescription }
}

final class PhotoLibrary {
    static let imageManager = PHCachingImageManager()

    // PhotoKit's only read-capable level is .readWrite; the app never calls
    // performChanges and declares no add-usage string, so it cannot modify the library.
    static func requestAuthorization() async -> PHAuthorizationStatus {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                continuation.resume(returning: status)
            }
        }
    }

    static var authorizationStatus: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    /// Fetches screenshot assets, reads their metadata, and stops after `limit`
    /// entries — all on a background queue. PHAsset property access is a
    /// synchronous XPC round-trip, so none of it may run on the main actor.
    func scanMetas(limit: Int) async -> [AssetMeta] {
        guard limit > 0 else { return [] }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let options = PHFetchOptions()
                options.sortDescriptors = [
                    NSSortDescriptor(key: "creationDate", ascending: false)
                ]
                let fetched = PHAsset.fetchAssets(with: .image, options: options)
                var metas: [AssetMeta] = []
                metas.reserveCapacity(min(limit, 4096))
                fetched.enumerateObjects { asset, _, stop in
                    guard asset.mediaSubtypes.contains(.photoScreenshot) else { return }
                    metas.append(self.meta(for: asset))
                    if metas.count >= limit {
                        stop.pointee = true
                    }
                }
                continuation.resume(returning: metas)
            }
        }
    }

    func asset(id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    func meta(for asset: PHAsset) -> AssetMeta {
        let filename = PHAssetResource.assetResources(for: asset)
            .first?.originalFilename ?? "Screenshot"
        return AssetMeta(
            id: asset.localIdentifier,
            filename: filename,
            createdAt: asset.creationDate,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight
        )
    }

    func image(for asset: PHAsset, maxDimension: CGFloat = 2048) async throws -> CGImage {
        let longest = CGFloat(max(asset.pixelWidth, asset.pixelHeight))
        let scale = longest > maxDimension ? maxDimension / longest : 1
        let target = CGSize(
            width: max(1, CGFloat(asset.pixelWidth) * scale),
            height: max(1, CGFloat(asset.pixelHeight) * scale)
        )

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .none
        options.version = .current
        options.isNetworkAccessAllowed = true

        return try await withCheckedThrowingContinuation { continuation in
            var finished = false

            Self.imageManager.requestImage(
                for: asset,
                targetSize: target,
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                guard !finished else { return }

                if let cancelled = info?[PHImageCancelledKey] as? Bool, cancelled {
                    finished = true
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let error = info?[PHImageErrorKey] as? Error {
                    finished = true
                    let inCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                    continuation.resume(
                        throwing: PhotoImageError(
                            underlying: error as NSError,
                            inCloud: inCloud
                        )
                    )
                    return
                }
                if let degraded = info?[PHImageResultIsDegradedKey] as? Bool, degraded {
                    return
                }
                guard let cgImage = image?.cgImage else {
                    finished = true
                    continuation.resume(throwing: PhotoLibraryError.imageUnavailable)
                    return
                }
                finished = true
                continuation.resume(returning: cgImage)
            }
        }
    }

    func thumbnail(
        assetID: String, size: CGSize, scale: CGFloat = 2
    ) async -> UIImage? {
        await requestImage(
            assetID: assetID,
            target: CGSize(width: size.width * scale, height: size.height * scale),
            contentMode: .aspectFill
        )
    }

    func preview(assetID: String, maxDimension: CGFloat = 1000) async -> UIImage? {
        guard let asset = asset(id: assetID) else { return nil }
        let longest = CGFloat(max(asset.pixelWidth, asset.pixelHeight))
        let scale = longest > maxDimension ? maxDimension / longest : 1
        return await requestImage(
            assetID: assetID,
            target: CGSize(
                width: CGFloat(asset.pixelWidth) * scale,
                height: CGFloat(asset.pixelHeight) * scale
            ),
            contentMode: .aspectFit
        )
    }

    private func requestImage(
        assetID: String, target: CGSize, contentMode: PHImageContentMode
    ) async -> UIImage? {
        guard let asset = asset(id: assetID) else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        return await withCheckedContinuation { continuation in
            var finished = false
            Self.imageManager.requestImage(
                for: asset,
                targetSize: target,
                contentMode: contentMode,
                options: options
            ) { image, info in
                guard !finished else { return }
                if let degraded = info?[PHImageResultIsDegradedKey] as? Bool, degraded {
                    return
                }
                finished = true
                continuation.resume(returning: image)
            }
        }
    }
}
