import CoreGraphics
import Foundation
import ImageIO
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

/// Original-resource fetch failure. The message stays on-device; gate evidence
/// only ever uses the underlying NSError domain and code.
struct OriginalResourceError: Error, LocalizedError {
    let underlying: NSError

    var errorDescription: String? { underlying.localizedDescription }
}

final class PhotoLibrary {
    static let imageManager = PHCachingImageManager()

    // PhotoKit's only read-capable level is .readWrite. The app declares no
    // add-usage string; its single library mutation is the reviewed
    // `deleteAssets` batch in CleanupPhotoLibrary.swift (Phase 4, C-DEL-1/5).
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

    /// Fetches the original photo resource and downsamples it with ImageIO.
    /// Used only when the fast PHImageManager path fails; the full-size bitmap
    /// is never decoded into memory.
    func originalImage(
        for assetID: String, maxDimension: CGFloat = 2048
    ) async throws -> CGImage {
        try await Task.detached(priority: .userInitiated) {
            try await Self.loadOriginalImage(for: assetID, maxDimension: maxDimension)
        }.value
    }

    /// Runs entirely off the main actor: original-resource I/O and ImageIO
    /// downsampling can take long enough to stall the UI if left on main.
    private static func loadOriginalImage(
        for assetID: String, maxDimension: CGFloat
    ) async throws -> CGImage {
        guard let asset = PHAsset.fetchAssets(
            withLocalIdentifiers: [assetID], options: nil
        ).firstObject else {
            throw PhotoLibraryError.assetMissing
        }

        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: { $0.type == .photo })
            ?? resources.first(where: { $0.type == .fullSizePhoto })
            ?? resources.first else {
            throw PhotoLibraryError.imageUnavailable
        }

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true

        let data: Data = try await withCheckedThrowingContinuation { continuation in
            var finished = false
            var buffer = Data()
            PHAssetResourceManager.default().requestData(
                for: resource,
                options: options,
                dataReceivedHandler: { chunk in
                    buffer.append(chunk)
                },
                completionHandler: { error in
                    guard !finished else { return }
                    finished = true
                    if let error {
                        continuation.resume(
                            throwing: OriginalResourceError(
                                underlying: error as NSError
                            )
                        )
                    } else {
                        continuation.resume(returning: buffer)
                    }
                }
            )
        }

        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            throw OriginalResourceError(
                underlying: NSError(
                    domain: "OriginalResource",
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey: "The original screenshot could not be decoded."
                    ]
                )
            )
        }

        let downsampleOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxDimension.rounded())),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source, 0, downsampleOptions as CFDictionary
        ) else {
            throw OriginalResourceError(
                underlying: NSError(
                    domain: "OriginalResource",
                    code: 2,
                    userInfo: [
                        NSLocalizedDescriptionKey: "The original screenshot could not be downsampled."
                    ]
                )
            )
        }
        return image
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
