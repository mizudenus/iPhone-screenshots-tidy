import SwiftUI
import UIKit

/// X1 — the batch export review sheet (spec §3.1, Sentinel C-EXPORT-10…20).
///
/// The sheet receives a snapshot of 2…50 selected cards in selection order. It
/// builds every document for the chosen format in memory, shows the exact file
/// count and total byte size, and writes nothing until the user taps Share…
/// (C-EXPORT-13/17). On tap it writes N protected temp files and presents one
/// share sheet with N URLs (C-EXPORT-18/19). Any preparation failure deletes the
/// whole batch and shows the fixed count-only copy; no sheet opens.
struct CardExportBatchSheet: View {
    /// Snapshot taken when the sheet was presented; never re-read from the
    /// database or the live selection after this point (C-EXPORT-17).
    let cards: [CaptureCard]

    @Environment(\.dismiss) private var dismiss

    @State private var format: CardExportFormat = .markdown
    @State private var exportedAt = Date()
    @State private var previews: [CardExportFormat: CardExportBatch] = [:]
    @State private var shareItem: ShareItem?
    @State private var pendingURLs: [URL] = []
    @State private var prepareFailed = false

    private var contents: [CardExportContent] {
        cards.map(CardExportContent.init)
    }

    private var count: Int { cards.count }

    private var hasEmptyCard: Bool {
        contents.contains(where: CardExport.isEmpty)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Export is your choice. These cards stay on this iPhone until you share them.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("batch.export.privacy")

                    summary
                    selectedRows
                    formatSection

                    if hasEmptyCard {
                        Text("Add something to the card first.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("batch.export.empty")
                    }

                    if prepareFailed {
                        failurePanel
                    }

                    Button {
                        share()
                    } label: {
                        Text(shareLabel)
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(hasEmptyCard || previews[format] == nil)
                    .accessibilityIdentifier("batch.export.primary")

                    Text(
                        "No account, no server, no automatic upload. Choose where the "
                            + "\(count) files go in the next step."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("batch.export.footer")
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Export \(count) cards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("batch.export.close")
                }
            }
        }
        .task { buildPreviews() }
        .onDisappear {
            // C-EXPORT-19 safety net: a file set left by an interrupted share is
            // removed when the sheet goes away or the app relaunches.
            cleanup()
            CardExportFile.removeStaleFiles()
        }
        .sheet(item: $shareItem, onDismiss: { cleanup() }) { item in
            ActivityShareSheet(urls: item.urls) { cleanup() }
        }
        .accessibilityIdentifier("batch.export.sheet")
    }

    // MARK: - Summary

    private var summary: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Files")
                Spacer(minLength: 8)
                Text("\(count)")
                    .monospacedDigit()
            }
            Divider()
            HStack {
                Text("Total size")
                Spacer(minLength: 8)
                Text(sizeCaption(previews[format]))
                    .monospacedDigit()
            }
            Divider()
            HStack {
                Text("Format")
                Spacer(minLength: 8)
                Text(format.label)
            }
        }
        .font(.subheadline)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("batch.export.summary")
    }

    private var selectedRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Selected cards")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(Array(cards.enumerated()), id: \.offset) { index, card in
                    HStack(spacing: 10) {
                        Text(displayTitle(card))
                            .font(.subheadline)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(card.createdAt.formatted(.dateTime.day().month(.abbreviated).year()))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                    if index < cards.count - 1 {
                        Divider()
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 12)
            )
        }
        .accessibilityIdentifier("batch.export.rows")
    }

    // MARK: - Format

    private var formatSection: some View {
        VStack(spacing: 10) {
            ForEach(CardExportFormat.allCases) { option in
                formatRow(option)
            }
        }
    }

    private func formatRow(_ option: CardExportFormat) -> some View {
        let batch = previews[option]
        let selected = format == option
        return Button {
            format = option
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    Text(option.label)
                        .font(.headline)
                    Spacer(minLength: 8)
                    Text(batchCaption(batch))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let first = batch?.documents.first {
                    Text(first.filename)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        selected ? Color.accentColor : Color(.separator),
                        lineWidth: selected ? 1.5 : 0.5
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("batch.export.format.\(option.rawValue)")
    }

    private func batchCaption(_ batch: CardExportBatch?) -> String {
        guard let batch else { return "—" }
        return "\(batch.count) files · \(batch.totalByteCountText)"
    }

    private func sizeCaption(_ batch: CardExportBatch?) -> String {
        guard let batch else { return "—" }
        return batch.totalByteCountText
    }

    private var shareLabel: String {
        count == 1 ? "Share 1 file…" : "Share \(count) files…"
    }

    private var failurePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Couldn't prepare \(count) files. Nothing was shared.")
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { share() }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
                .accessibilityIdentifier("batch.export.retry")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("batch.export.failure")
    }

    // MARK: - Actions

    /// Builds both format previews in memory. No file is written here.
    private func buildPreviews() {
        guard previews.isEmpty else { return }
        let snapshot = contents
        guard snapshot.count >= 2,
              snapshot.count <= CardExport.maxBatchCount,
              !snapshot.contains(where: CardExport.isEmpty) else {
            return
        }
        var built: [CardExportFormat: CardExportBatch] = [:]
        for option in CardExportFormat.allCases {
            if let batch = try? CardExport.batch(
                for: snapshot, format: option, exportedAt: exportedAt
            ) {
                built[option] = batch
            }
        }
        previews = built
    }

    /// C-EXPORT-13/17/18/19: re-check the snapshot, build every document in
    /// memory, write exactly N protected temp files, then present one sheet
    /// with N URLs. Any failure deletes the whole batch and opens no sheet.
    /// Defensive N >= 2: a batch is 2…50 by definition; routing already sends a
    /// one-card selection to `CardExportSheet` (X0).
    private func share() {
        prepareFailed = false
        let snapshot = contents
        guard snapshot.count >= 2,
              snapshot.count <= CardExport.maxBatchCount,
              !snapshot.contains(where: CardExport.isEmpty) else {
            prepareFailed = true
            return
        }
        do {
            let batch = try CardExport.batch(
                for: snapshot, format: format, exportedAt: exportedAt
            )
            let urls = try CardExportFile.writeBatch(batch.documents)
            pendingURLs = urls
            shareItem = ShareItem(urls: urls)
        } catch {
            prepareFailed = true
        }
    }

    /// Removes the temp files after success, cancel, or error.
    private func cleanup() {
        for url in pendingURLs {
            CardExportFile.remove(url)
        }
        pendingURLs = []
        shareItem = nil
    }

    private func displayTitle(_ card: CaptureCard) -> String {
        let trimmed = card.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else { return card.kind.label }
        return trimmed
    }
}
