import SwiftUI
import UIKit

struct AssetDetailView: View {
    let assetID: String

    @EnvironmentObject private var model: AppModel
    @State private var asset: VaultAsset?
    @State private var lines: [OCRLine] = []
    @State private var preview: UIImage?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                previewCard
                metadata
                if let asset, asset.state == .failed {
                    failureCard(asset)
                }
                ocrCard
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(asset?.filename ?? "Screenshot")
        .navigationBarTitleDisplayMode(.inline)
        .task { load() }
        .onChange(of: model.scanState) { _, _ in load() }
    }

    private var previewCard: some View {
        ZStack {
            Color(.secondarySystemBackground)
            if let preview {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 360)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var metadata: some View {
        if let asset {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    stateChip(asset.state)
                    Spacer()
                    if let createdAt = asset.createdAt {
                        Text(createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("\(asset.pixelWidth) × \(asset.pixelHeight) · \(asset.lineCount) OCR lines")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func failureCard(_ asset: VaultAsset) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Indexing failed", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.red)
            if let error = asset.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                model.retry(asset.id)
            } label: {
                Label("Retry This Screenshot", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isScanning)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var ocrCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recognized text")
                    .font(.headline)
                Spacer()
                if let asset {
                    Button {
                        model.retry(asset.id)
                    } label: {
                        Label("Re-index", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                    }
                    .disabled(model.isScanning)
                }
            }

            if lines.isEmpty {
                Text(
                    asset?.state == .indexed
                        ? "No text was recognized in this screenshot."
                        : "This screenshot has not been indexed yet."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(lines) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(line.text)
                                .font(.subheadline)
                                .textSelection(.enabled)
                            Spacer(minLength: 4)
                            Text("\(Int(line.confidence * 100))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func stateChip(_ state: AssetState) -> some View {
        let (label, color): (String, Color) = switch state {
        case .indexed: ("Indexed", .green)
        case .failed: ("Failed", .red)
        case .indexing: ("Indexing", .blue)
        case .pending: ("Queued", .orange)
        }
        return Text(label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private func load() {
        asset = model.asset(id: assetID)
        lines = model.lines(for: assetID)
        guard preview == nil else { return }
        Task {
            preview = await PhotoLibrary().preview(assetID: assetID)
        }
    }
}
