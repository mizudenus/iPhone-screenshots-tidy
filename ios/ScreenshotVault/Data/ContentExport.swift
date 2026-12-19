import Foundation

/// Everything the content exporter is allowed to read for one screenshot
/// (allowlist, mirrors `CardExportContent`). `assetID` intentionally does not
/// exist here, so it can never leak into an exported file.
struct ContentExportItem: Equatable {
    var createdAt: Date?
    var sourceApp: SourceAppLabel?
    var ocrLines: [String]
    var cards: [CardExportContent]

    /// Non-blank recognized text lines, in the stored top-to-bottom order.
    var textLines: [String] {
        ocrLines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Cards that have something to export (same rule as X0/X1).
    var exportableCards: [CardExportContent] {
        cards.filter { !CardExport.isEmpty($0) }
    }

    var hasContent: Bool {
        !textLines.isEmpty
    }
}

enum ContentExportError: Error, Equatable {
    case noItems
    case tooManyItems(Int)
    case emptyContent
}

/// A built, not-yet-written single combined export file.
struct ContentExportDocument: Equatable {
    let filename: String
    let text: String

    var data: Data { Data(text.utf8) }
    var byteCount: Int { data.count }

    var byteCountText: String {
        byteCount == 1 ? "1 byte" : "\(byteCount) bytes"
    }

    /// First few non-blank lines for the sheet preview; display truncation is
    /// the view's job.
    var previewLines: [String] {
        Array(
            text
                .components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .prefix(6)
        )
    }
}

/// Pure plain-text serialization for exporting the contents of 1–50 selected
/// screenshots into one file: only each screenshot's stored OCR lines, in order,
/// with a blank line between screenshots. No headings, dates, counts, cards, or
/// markup escaping are added; screenshots with no recognized text are skipped.
///
/// No Foundation file, network, or UI API is used here, so the macOS harness
/// exercises the exact formatter the app ships. The output never contains an
/// asset identifier, filename, or path.
enum ContentExport {
    static let filenamePrefix = "screenshot-vault-contents-"
    static let maxBatchCount = 50

    /// `screenshot-vault-contents-YYYY-MM-DD.txt` using the export date.
    static func filename(exportedAt: Date, timeZone: TimeZone = .current) -> String {
        filenamePrefix + CardExport.dayStamp(exportedAt, timeZone: timeZone) + ".txt"
    }

    static func document(
        items: [ContentExportItem],
        exportedAt: Date,
        timeZone: TimeZone = .current
    ) throws -> ContentExportDocument {
        ContentExportDocument(
            filename: filename(exportedAt: exportedAt, timeZone: timeZone),
            text: try plainText(items: items)
        )
    }

    /// The recognized text of each screenshot, separated by one blank line.
    static func plainText(items: [ContentExportItem]) throws -> String {
        guard !items.isEmpty else { throw ContentExportError.noItems }
        guard items.count <= maxBatchCount else {
            throw ContentExportError.tooManyItems(items.count)
        }
        let blocks = items.map(\.textLines).filter { !$0.isEmpty }
        guard !blocks.isEmpty else { throw ContentExportError.emptyContent }
        return blocks.map { $0.joined(separator: "\n") }.joined(separator: "\n\n") + "\n"
    }
}

/// Fixed copy for the Review select bar's content-export action.
enum ContentExportCopy {
    static func exportButton(_ count: Int) -> String {
        "Export \(count)…"
    }
}
