import SwiftUI
import UIKit

struct AssetThumbnail: View {
    let assetID: String
    let size: CGSize

    @State private var image: UIImage?
    @State private var failed = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            Color(.secondarySystemBackground)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else if failed {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(width: size.width, height: size.height)
        .task(id: assetID) {
            failed = false
            image = await PhotoLibrary().thumbnail(
                assetID: assetID, size: size, scale: displayScale
            )
            failed = image == nil
        }
    }
}
