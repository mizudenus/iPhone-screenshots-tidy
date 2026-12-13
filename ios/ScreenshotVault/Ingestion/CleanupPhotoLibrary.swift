import Foundation
import Photos

/// PhotoKit failure from the cleanup delete path. Fixed cases only; the app
/// never surfaces a raw error string (C-DEL-3).
enum CleanupPhotoError: Error, Equatable {
    case accessDenied
    case assetMissing
}

/// PhotoKit side of Phase 4 reviewed deletion — a thin adapter with no policy,
/// no copy, and no logging. PhotoKit identifiers appear only as arguments and
/// return values here and are never printed, stored in evidence, or exported.
extension PhotoLibrary {
    /// Which of `identifiers` are currently in the library. Runs off the main
    /// actor at the call site. Nil means Photos access is not full, so the
    /// caller treats every identifier as unverified. `nil` options: this is a
    /// read for reconciliation/classification and requests no network access.
    static func presentIdentifiers(_ identifiers: [String]) -> Set<String>? {
        guard let presence = presenceMap(identifiers) else { return nil }
        return Set(presence.filter { $0.value }.keys)
    }

    /// Identifier -> present map for the same set. Nil when access is not full.
    static func presenceMap(_ identifiers: [String]) -> [String: Bool]? {
        guard authorizationStatus == .authorized else { return nil }
        var presence: [String: Bool] = [:]
        presence.reserveCapacity(identifiers.count)
        for identifier in identifiers { presence[identifier] = false }
        guard !identifiers.isEmpty else { return presence }

        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        fetched.enumerateObjects { asset, _, _ in
            presence[asset.localIdentifier] = true
        }
        return presence
    }

    /// The one and only `performChanges` call site in the app target
    /// (C-DEL-1, C-DEL-5). It deletes exactly the confirmed identifiers and
    /// nothing else: no album change, favorite, metadata edit, creation
    /// request, or expunge; originals land in Recently Deleted. Photos access is
    /// re-checked here, immediately before the change, and no image or network
    /// option is involved, so an iCloud-only asset that cannot be deleted fails
    /// as a per-item error instead of being worked around.
    static func deleteConfirmedAssets(_ identifiers: [String]) async throws {
        guard !identifiers.isEmpty else { return }
        guard authorizationStatus == .authorized else {
            throw CleanupPhotoError.accessDenied
        }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        guard fetched.count == identifiers.count else {
            throw CleanupPhotoError.assetMissing
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(fetched)
        }
    }
}
