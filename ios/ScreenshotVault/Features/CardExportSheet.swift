import SwiftUI
import UIKit

/// X0 — the single-card export sheet (spec §10, Sentinel C-EXPORT-1…7).
///
/// The sheet builds both documents in memory, renders the three-line previews
/// and byte counts from those strings, and writes nothing until the user taps
/// **Share…** (C-EXPORT-2). On tap it writes exactly one protected temp file and
/// hands that one URL to the system share sheet (C-EXPORT-1, C-EXPORT-3). The
/// share sheet is the only egress; this file contains no network API.
struct CardExportSheet: View {
    let content: CardExportContent

    @Environment(\.dismiss) private var dismiss

    @State private var format: CardExportFormat = .markdown
    @State private var exportedAt = Date()
    @State private var documents: [CardExportFormat: CardExportDocument] = [:]
    @State private var shareItem: ShareItem?
    @State private var pendingFileURLs: [URL] = []
    @State private var prepareFailed = false

    private var isEmpty: Bool { CardExport.isEmpty(content) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Export is your choice. This card stays on this iPhone until you share it.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("export.privacy")

                    VStack(spacing: 10) {
                        formatRow(.markdown)
                        formatRow(.json)
                    }

                    if isEmpty {
                        Text("Add something to the card first.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("export.empty")
                    }

                    if prepareFailed {
                        failurePanel
                    }

                    Button {
                        share()
                    } label: {
                        Text("Share…")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isEmpty)
                    .accessibilityIdentifier("export.primary")

                    Text(
                        "No account, no server, no automatic upload. Choose where the file goes in the next step."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("export.footer")
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("export.close")
                }
            }
        }
        .task { buildDocuments() }
        .onDisappear {
            // C-EXPORT-3 safety net: a file left behind by an interrupted
            // share is removed when the sheet goes away or the app relaunches
            // into another export.
            cleanupShareFile()
            CardExportFile.removeStaleFiles()
        }
        .sheet(item: $shareItem, onDismiss: { cleanupShareFile() }) { item in
            ActivityShareSheet(urls: item.urls) { cleanupShareFile() }
        }
        .accessibilityIdentifier("export.sheet")
    }

    // MARK: - Format rows

    private func formatRow(_ option: CardExportFormat) -> some View {
        let document = documents[option]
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
                    Text(byteCaption(document))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let document {
                    Text(document.filename)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    ForEach(Array(document.previewLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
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
        .accessibilityIdentifier("export.format.\(option.rawValue)")
    }

    private func byteCaption(_ document: CardExportDocument?) -> String {
        guard let document else { return "—" }
        return document.byteCountText
    }

    private var failurePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Couldn't prepare the file.")
                .font(.subheadline.weight(.semibold))
            Button("Try Again") { share() }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
                .accessibilityIdentifier("export.retry")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("export.failure")
    }

    // MARK: - Actions

    /// Builds both previews in memory. No file is written here.
    private func buildDocuments() {
        guard documents.isEmpty else { return }
        var built: [CardExportFormat: CardExportDocument] = [:]
        for option in CardExportFormat.allCases {
            if let document = try? CardExport.document(
                for: content, format: option, exportedAt: exportedAt
            ) {
                built[option] = document
            }
        }
        documents = built
        if built.count != CardExportFormat.allCases.count {
            prepareFailed = true
        }
    }

    /// C-EXPORT-1/2/3: build (already done), write one protected temp file,
    /// present it. Any failure shows the fixed failure copy and no sheet.
    private func share() {
        prepareFailed = false
        buildDocuments()
        guard !isEmpty, let document = documents[format] else {
            prepareFailed = true
            return
        }
        do {
            let url = try CardExportFile.write(document)
            pendingFileURLs = [url]
            shareItem = ShareItem(urls: [url])
        } catch {
            prepareFailed = true
        }
    }

    /// Removes the temp file after success, cancel, or error. Uses the stored
    /// URLs because SwiftUI may clear the sheet binding before `onDismiss` runs.
    private func cleanupShareFile() {
        for url in pendingFileURLs {
            CardExportFile.remove(url)
        }
        pendingFileURLs = []
        shareItem = nil
    }
}

// MARK: - Share sheet glue

/// Identity wrapper so the same file set cannot be presented twice by accident.
struct ShareItem: Identifiable, Equatable {
    let id = UUID()
    /// X0 passes one URL; X1 passes N in one presentation (C-EXPORT-18).
    let urls: [URL]
}

/// The one system share sheet. `activityItems` holds exactly the prepared file
/// URLs: one for X0, N for X1 in a single presentation. The completion handler
/// deletes the temp files on success, cancel, and error (C-EXPORT-3/19).
struct ActivityShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    let onFinish: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(
            activityItems: urls, applicationActivities: nil
        )
        controller.completionWithItemsHandler = { _, _, _, _ in
            DispatchQueue.main.async { onFinish() }
        }
        return controller
    }

    func updateUIViewController(
        _ uiViewController: UIActivityViewController, context: Context
    ) {}
}

// MARK: - Temp file

/// Writes the export to a private temporary directory with complete data
/// protection, excluded from backup, and sweeps stale files (C-EXPORT-3).
enum CardExportFile {
    static let directoryName = "CardExport"

    static func directory() throws -> URL {
        let manager = FileManager.default
        var dir = manager.temporaryDirectory
            .appendingPathComponent(directoryName, isDirectory: true)
        if !manager.fileExists(atPath: dir.path) {
            try manager.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    /// Writes exactly one file for one share action. The stale sweep keeps at
    /// most the file about to be written.
    static func write(_ document: CardExportDocument) throws -> URL {
        let dir = try directory()
        removeStaleFiles()
        let url = dir.appendingPathComponent(document.filename, isDirectory: false)
        try document.data.write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = url
        try? file.setResourceValues(values)
        return url
    }

    /// X1: writes exactly one protected temp file per document into the one
    /// export directory and returns the URLs in selection order (C-EXPORT-18).
    /// All-or-nothing: any failure deletes every file this batch created (plus
    /// the prefix sweep) and rethrows, so the caller opens no sheet (C-EXPORT-13).
    static func writeBatch(_ documents: [CardExportDocument]) throws -> [URL] {
        let dir = try directory()
        removeStaleFiles()
        var urls: [URL] = []
        urls.reserveCapacity(documents.count)
        do {
            for document in documents {
                let url = dir.appendingPathComponent(document.filename, isDirectory: false)
                try document.data.write(
                    to: url, options: [.atomic, .completeFileProtection]
                )
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var file = url
                try? file.setResourceValues(values)
                urls.append(url)
            }
            return urls
        } catch {
            for url in urls { remove(url) }
            removeStaleFiles()
            throw error
        }
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Deletes every `screenshot-vault-card-*` file in the export directory.
    /// Called at launch and before a write and when the sheet appears or
    /// disappears, so an interrupted share cannot leave a stale export behind.
    static func removeStaleFiles() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(directoryName, isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil
        ) else {
            return
        }
        for entry in entries where entry.lastPathComponent.hasPrefix(CardExport.filenamePrefix) {
            try? FileManager.default.removeItem(at: entry)
        }
    }
}
