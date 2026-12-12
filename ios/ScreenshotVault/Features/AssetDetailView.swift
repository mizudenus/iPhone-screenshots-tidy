import SwiftUI
import UIKit

/// C0 — asset detail with the capture entry and the Captured cards section.
/// The navigation title uses the screenshot date, never a filename, and no
/// surface here exposes a local identifier.
struct AssetDetailView: View {
    let assetID: String
    /// Search-originated detail is read-only in Phase 2 (spec §9.1): it keeps
    /// the Captured cards list but offers no Capture entry.
    var allowsCapture = true

    @EnvironmentObject private var model: AppModel

    @State private var asset: VaultAsset?
    @State private var lines: [OCRLine] = []
    @State private var preview: UIImage?
    @State private var cards: [CaptureCard] = []
    @State private var sourceLabel: SourceAppLabel = .none
    @State private var showCapture = false
    @State private var showCorrection = false
    @State private var savedBannerCard: CaptureCard?
    @State private var bannerTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let savedBannerCard {
                    savedBanner(savedBannerCard)
                }
                previewCard
                metadata
                if let asset, asset.state == .failed {
                    failureCard(asset)
                }
                ocrCard
                cardsSection
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(detailTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if allowsCapture {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showCapture = true
                    } label: {
                        Label("Capture", systemImage: "note.text.badge.plus")
                    }
                    .disabled(asset == nil)
                    .accessibilityIdentifier("detail.captureButton")
                }
            }
        }
        .task { load() }
        .onChange(of: model.scanState) { _, _ in load() }
        .sheet(isPresented: $showCapture, onDismiss: load) {
            CaptureSheet(assetID: assetID) { card in
                showSavedBanner(card)
            }
        }
        .sheet(isPresented: $showCorrection, onDismiss: load) {
            SourceAppCorrectionSheet(assetID: assetID)
        }
    }

    private var detailTitle: String {
        guard let createdAt = asset?.createdAt else { return "Screenshot" }
        return createdAt.formatted(.dateTime.day().month(.abbreviated).year())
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
                HStack(spacing: 8) {
                    stateChip(asset.state)
                    if sourceLabel.app != nil {
                        Button {
                            showCorrection = true
                        } label: {
                            SourceAppBadge(label: sourceLabel)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("detail.sourceApp")
                    }
                    Spacer()
                    if let createdAt = asset.createdAt {
                        Text(createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("\(asset.lineCount) OCR lines")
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

    private var cardsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Captured cards")
                    .font(.headline)
                Spacer()
                if allowsCapture {
                    Button {
                        showCapture = true
                    } label: {
                        Label("New card", systemImage: "plus")
                            .font(.caption.weight(.semibold))
                    }
                    .frame(minHeight: 44)
                }
            }

            if cards.isEmpty {
                Text("No cards yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("detail.cardsEmpty")
            } else {
                ForEach(cards) { card in
                    NavigationLink {
                        CardScreenView(cardID: card.id)
                    } label: {
                        CardRow(card: card)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("detail.cardsSection")
    }

    private func savedBanner(_ card: CaptureCard) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text("Card saved. The screenshot is still in Photos.")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            NavigationLink {
                CardScreenView(cardID: card.id)
            } label: {
                Text("View card")
                    .font(.subheadline.weight(.semibold))
            }
            .frame(minHeight: 44)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.saved.banner")
    }

    private func showSavedBanner(_ card: CaptureCard) {
        bannerTask?.cancel()
        withAnimation { savedBannerCard = card }
        cards = model.cards(assetID: assetID)
        bannerTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { savedBannerCard = nil }
        }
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
        cards = model.cards(assetID: assetID)
        sourceLabel = model.sourceLabel(assetID: assetID) ?? .none
        guard preview == nil else { return }
        Task {
            preview = await PhotoLibrary().preview(assetID: assetID)
        }
    }
}

private struct CardRow: View {
    let card: CaptureCard

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title ?? card.kind.label)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(card.body.isEmpty ? card.kind.label : snippet)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var icon: String {
        switch card.kind {
        case .note: "note.text"
        case .quote: "quote.opening"
        case .link: "link"
        case .receipt: "doc.text"
        case .translation: "character.bubble"
        }
    }

    private var snippet: String {
        let collapsed = card.body
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(collapsed.prefix(80))
    }

    private var accessibilityLabel: String {
        let title = card.title ?? card.kind.label
        return "\(title), \(card.kind.label) card. Double-tap to open."
    }
}
