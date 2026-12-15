import Foundation

/// Everything the content exporter is allowed to read for one screenshot
/// (allowlist, mirrors `CardExportContent`). `assetID` intentionally does not
/// exist here, so it can never leak into an exported file.
struct ContentExportItem: Equatable {
    var createdAt: Date?
    var sourceApp: SourceAppLabel?
    var ocrLines: [String]
    var cards: [CardExportContent]

    init(
        createdAt: Date?,
        sourceApp: SourceAppLabel?,
        ocrLines: [String],
        cards: [CardExportContent]
    ) {
        self.createdAt = createdAt
        self.sourceApp = sourceApp
        self.ocrLines = ocrLines
        self.cards = cards
    }

    /// Non-blank recognized text lines, in the stored top-to-bottom order.
    var textLines: [String] {
        ocrLines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Cards that have something to export (same rule as X0/X1).
    var exportableCards: [CardExportContent] {
        cards.filter { !CardExport.isEmpty($0) }
    }

    var hasContent: Bool {
        !textLines.isEmpty || !exportableCards.isEmpty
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

/// Pure Markdown serialization for exporting the contents of 1–50 selected
/// screenshots into one file: per-screenshot date and source app, the stored
/// OCR lines, and the saved cards with their allowlisted fields.
///
/// No Foundation file, network, or UI API is used here, so the macOS harness
/// exercises the exact formatter the app ships. The output never contains an
/// asset identifier, filename, or path; Markdown escaping reuses the X0 rules.
enum ContentExport {
    static let filenamePrefix = "screenshot-vault-contents-"
    static let maxBatchCount = 50

    /// `screenshot-vault-contents-YYYY-MM-DD.md` using the export date.
    static func filename(exportedAt: Date, timeZone: TimeZone = .current) -> String {
        filenamePrefix + CardExport.dayStamp(exportedAt, timeZone: timeZone) + ".md"
    }

    static func document(
        items: [ContentExportItem],
        exportedAt: Date,
        timeZone: TimeZone = .current
    ) throws -> ContentExportDocument {
        ContentExportDocument(
            filename: filename(exportedAt: exportedAt, timeZone: timeZone),
            text: try markdown(items: items, exportedAt: exportedAt, timeZone: timeZone)
        )
    }

    static func markdown(
        items: [ContentExportItem],
        exportedAt: Date,
        timeZone: TimeZone = .current
    ) throws -> String {
        guard !items.isEmpty else { throw ContentExportError.noItems }
        guard items.count <= maxBatchCount else {
            throw ContentExportError.tooManyItems(items.count)
        }
        guard items.contains(where: \.hasContent) else {
            throw ContentExportError.emptyContent
        }

        var lines: [String] = []
        lines.append("# Screenshot text export")
        lines.append("")
        lines.append("- Screenshots: \(items.count)")
        lines.append("- Exported: \(CardExport.displayDay(exportedAt, timeZone: timeZone))")

        for (offset, item) in items.enumerated() {
            lines.append("")
            lines.append("---")
            lines.append("")
            lines.append("## \(offset + 1). \(screenshotDay(item.createdAt, timeZone: timeZone))")
            if let source = sourceLine(item.sourceApp) {
                lines.append(source)
            }
            lines.append("- OCR lines: \(item.textLines.count)")
            lines.append("- Saved cards: \(item.exportableCards.count)")

            lines.append("")
            lines.append("### Text")
            lines.append("")
            let text = item.textLines.joined(separator: "\n")
            if text.isEmpty {
                lines.append("No text was recognized in this screenshot.")
            } else {
                lines.append(CardExport.escapedBody(text))
            }

            lines.append("")
            lines.append("### Saved cards")
            let cards = item.exportableCards
            if cards.isEmpty {
                lines.append("")
                lines.append("No saved cards.")
            } else {
                for card in cards {
                    lines.append("")
                    appendCard(card, to: &lines, timeZone: timeZone)
                }
            }
        }

        lines.append("")
        lines.append("---")
        lines.append("")
        lines.append(
            "Exported with Screenshot Vault on this iPhone. Exported by you on "
                + "\(CardExport.displayDay(exportedAt, timeZone: timeZone))."
        )
        return lines.joined(separator: "\n") + "\n"
    }

    private static func appendCard(
        _ card: CardExportContent,
        to lines: inout [String],
        timeZone: TimeZone
    ) {
        let heading = trimmed(card.title) ?? card.kind.label
        lines.append("#### " + CardExport.escapedValue(heading))
        lines.append("")
        lines.append("- Kind: \(card.kind.label)")
        lines.append(
            "- Created: \(CardExport.dayStamp(card.createdAt, timeZone: timeZone))"
                + "  ·  Updated: \(CardExport.dayStamp(card.updatedAt, timeZone: timeZone))"
        )

        let body = CardExport.escapedBody(card.body)
        if !body.isEmpty {
            lines.append("")
            lines.append(body)
        }

        let fields = CardExport.serializedFields(card)
        if !fields.isEmpty {
            lines.append("")
            lines.append("**Fields**")
            for field in fields {
                lines.append("- **\(field.label):** \(CardExport.escapedValue(field.value))")
            }
        }
    }

    private static func screenshotDay(_ date: Date?, timeZone: TimeZone) -> String {
        guard let date else { return "No date" }
        return CardExport.displayDay(date, timeZone: timeZone)
    }

    /// Mirrors the X0 card source line: the adjective is a closed vocabulary
    /// word, never a numeric confidence.
    private static func sourceLine(_ label: SourceAppLabel?) -> String? {
        guard let label,
              let app = trimmed(label.app) else { return nil }
        if label.corrected {
            return "- Source app: \(CardExport.escapedValue(app)) (set by you)"
        }
        switch label.band {
        case .likely:
            return "- Source app: \(CardExport.escapedValue(app)) (likely)"
        case .maybe:
            return "- Source app: \(CardExport.escapedValue(app)) (maybe)"
        case .none:
            return nil
        }
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }
}

/// Fixed copy for the Review select bar's content-export action.
enum ContentExportCopy {
    static func exportButton(_ count: Int) -> String {
        "Export \(count)…"
    }
}
