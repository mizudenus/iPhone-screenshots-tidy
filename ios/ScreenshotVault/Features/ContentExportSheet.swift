import SwiftUI
import UIKit

/// Combined screenshot-content export half-sheet: one Markdown file holding
/// the selected screenshots' stored OCR text and saved cards. The sheet
/// receives a snapshot of 1–50 asset identifiers, reads their exportable
/// content in memory, and writes nothing until the user taps Export…. The temp
/// file lives in the protected `ContentExport` directory and is removed on
/// dismissal or as soon as the share sheet finishes.
///
/// Options that would copy images or write other formats (PDF/PNG/ZIP) are
/// shown as not available in this build: image export needs a privacy review
/// before it can ship. The system share sheet stays the only egress.
struct ContentExportSheet: View {
    let assetIDs: [String]

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var items: [ContentExportItem]?
    @State private var loadFailed = false
    @State private var exportedAt = Date()
    @State private var document: ContentExportDocument?
    @State private var shareItem: ShareItem?
    @State private var pendingURLs: [URL] = []
    @State private var prepareFailed = false

    private var count: Int { assetIDs.count }

    private var exportButtonTitle: String {
        count == 1 ? "Export 1 item" : "Export \(count) items"
    }

    private var subtitle: String {
        let shots = count == 1 ? "1 screenshot selected" : "\(count) screenshots selected"
        return "\(shots) · OCR text and saved cards included"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(subtitle)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("content.export.subtitle")

                    Text("Export is your choice. This file stays on this iPhone until you share it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("content.export.privacy")

                    optionSection(
                        title: "What to export",
                        tiles: [
                            ExportOption(title: "Text & cards", caption: "OCR lines and saved cards", selected: true, available: true),
                            ExportOption(title: "Images", caption: "Not in this build", selected: false, available: false),
                            ExportOption(title: "Both", caption: "Not in this build", selected: false, available: false),
                        ],
                        identifier: "content.export.what"
                    )

                    optionSection(
                        title: "Format",
                        tiles: [
                            ExportOption(title: "Markdown", caption: ".md file", selected: true, available: true),
                            ExportOption(title: "PDF", caption: "Not in this build", selected: false, available: false),
                            ExportOption(title: "ZIP", caption: "Not in this build", selected: false, available: false),
                        ],
                        identifier: "content.export.format"
                    )

                    destinationSection

                    Text("Only one Markdown file is produced. Image, PDF, PNG, and ZIP exports need a privacy review before they ship.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("content.export.optionsNote")

                    if let document, let items {
                        summary(document, items: items)
                        rows(items)
                        preview(document)
                    } else if loadFailed {
                        unavailablePanel
                    } else {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Preparing export…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if prepareFailed {
                        failurePanel
                    }

                    Button {
                        share()
                    } label: {
                        Text(exportButtonTitle)
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(document == nil)
                    .accessibilityIdentifier("content.export.primary")
                    .accessibilityHint("Opens the system share sheet. You choose where the file goes.")

                    Text("No account, no server, no automatic upload. Choose where the file goes in the next step.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("content.export.footer")
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Export content")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("content.export.close")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await load() }
        .onDisappear {
            cleanup()
            ContentExportFile.removeStaleFiles()
        }
        .sheet(item: $shareItem, onDismiss: { cleanup() }) { item in
            ActivityShareSheet(urls: item.urls) { cleanup() }
        }
        .accessibilityIdentifier("content.export.sheet")
    }

    // MARK: - Options

    private struct ExportOption: Identifiable {
        let title: String
        let caption: String
        let selected: Bool
        let available: Bool
        var id: String { title }
    }

    private func optionSection(
        title: String, tiles: [ExportOption], identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(tiles) { tile in
                    optionTile(tile)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    private func optionTile(_ tile: ExportOption) -> some View {
        VStack(spacing: 4) {
            Text(tile.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(tile.caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 64)
        .padding(.horizontal, 5)
        .padding(.vertical, 6)
        .foregroundStyle(
            tile.available ? (tile.selected ? Color.accentColor : Color.primary) : Color.secondary
        )
        .background(
            tile.selected
                ? Color.accentColor.opacity(0.14)
                : Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    tile.selected
                        ? Color.accentColor
                        : Color(.separator).opacity(0.4),
                    lineWidth: tile.selected ? 1.5 : 1
                )
        }
        .opacity(tile.available ? 1 : 0.6)
        .accessibilityElement(children: .combine)
        .accessibilityValue(
            tile.selected ? "Selected" : (tile.available ? "" : "Not available in this build")
        )
    }

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Where it goes")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundStyle(Color.accentColor)
                    Text("System share sheet")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                }
                Text("You choose the app or location in the next step. Nothing is sent until you pick one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("content.export.destination")
        }
    }

    // MARK: - Panels

    private func summary(_ document: ContentExportDocument, items: [ContentExportItem]) -> some View {
        let textLines = items.reduce(0) { $0 + $1.textLines.count }
        let cardCount = items.reduce(0) { $0 + $1.exportableCards.count }
        return VStack(spacing: 10) {
            HStack {
                Text("File")
                Spacer(minLength: 8)
                Text(document.filename)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Divider()
            HStack {
                Text("Size")
                Spacer(minLength: 8)
                Text(document.byteCountText)
                    .monospacedDigit()
            }
            Divider()
            HStack {
                Text("Screenshots")
                Spacer(minLength: 8)
                Text("\(count)")
                    .monospacedDigit()
            }
            Divider()
            HStack {
                Text("OCR lines")
                Spacer(minLength: 8)
                Text("\(textLines)")
                    .monospacedDigit()
            }
            Divider()
            HStack {
                Text("Saved cards")
                Spacer(minLength: 8)
                Text("\(cardCount)")
                    .monospacedDigit()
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
        .accessibilityIdentifier("content.export.summary")
    }

    private func rows(_ items: [ContentExportItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Included screenshots")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(spacing: 10) {
                        Text(dayText(item.createdAt))
                            .font(.subheadline)
                        Spacer(minLength: 8)
                        Text(caption(item))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                    if index < items.count - 1 {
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
        .accessibilityIdentifier("content.export.rows")
    }

    private func preview(_ document: ContentExportDocument) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Preview")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(document.previewLines.joined(separator: "\n"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 12)
                )
                .accessibilityHidden(true)
            Text("First lines only. The shared file contains every OCR line and saved card for the selected screenshots.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("content.export.preview")
    }

    private var unavailablePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Couldn't prepare the file. Nothing was shared.")
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again") {
                Task { await load() }
            }
            .buttonStyle(.bordered)
            .frame(minHeight: 44)
            .accessibilityIdentifier("content.export.retry")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("content.export.failure")
    }

    private var failurePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Couldn't prepare the file. Nothing was shared.")
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { share() }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
                .accessibilityIdentifier("content.export.retry")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("content.export.failure")
    }

    // MARK: - Actions

    private func load() async {
        loadFailed = false
        document = nil
        guard let loaded = await model.loadContentExportItems(for: assetIDs) else {
            items = nil
            loadFailed = true
            return
        }
        items = loaded
        exportedAt = Date()
        document = try? ContentExport.document(items: loaded, exportedAt: exportedAt)
        if document == nil { loadFailed = true }
    }

    private func share() {
        prepareFailed = false
        guard let items,
              let built = try? ContentExport.document(items: items, exportedAt: exportedAt) else {
            prepareFailed = true
            return
        }
        do {
            let url = try ContentExportFile.write(built)
            pendingURLs = [url]
            shareItem = ShareItem(urls: [url])
        } catch {
            prepareFailed = true
        }
    }

    private func cleanup() {
        for url in pendingURLs {
            ContentExportFile.remove(url)
        }
        pendingURLs = []
        shareItem = nil
    }

    private func dayText(_ date: Date?) -> String {
        date?.formatted(.dateTime.day().month(.abbreviated).year()) ?? "No date"
    }

    private func caption(_ item: ContentExportItem) -> String {
        let lines = item.textLines.count
        let cards = item.exportableCards.count
        let lineText = lines == 1 ? "1 line" : "\(lines) lines"
        let cardText = cards == 1 ? "1 card" : "\(cards) cards"
        return "\(lineText) · \(cardText)"
    }
}
