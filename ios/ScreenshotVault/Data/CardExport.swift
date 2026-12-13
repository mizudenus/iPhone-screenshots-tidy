import Foundation

/// One export format offered by X0 (spec §10): Markdown is the default.
enum CardExportFormat: String, CaseIterable, Identifiable, Equatable {
    case markdown
    case json

    var id: String { rawValue }

    /// Row label. Fixed copy, never user content.
    var label: String {
        switch self {
        case .markdown: "Markdown"
        case .json: "JSON"
        }
    }

    var fileExtension: String {
        switch self {
        case .markdown: "md"
        case .json: "json"
        }
    }
}

/// Everything the exporter is allowed to read from a card (Sentinel
/// C-EXPORT-4: an explicit allowlist, never a database row or `VaultAsset`).
///
/// The view passes the live editor values so previews match what is on screen;
/// `assetID` intentionally does not exist here, so it cannot leak into a file.
struct CardExportContent: Equatable {
    var kind: CardKind
    var title: String?
    var body: String
    var fields: [String: String]
    var sourceDate: Date?
    var sourceApp: CardSourceApp?
    var createdAt: Date
    var updatedAt: Date

    init(
        kind: CardKind,
        title: String?,
        body: String,
        fields: [String: String],
        sourceDate: Date?,
        sourceApp: CardSourceApp?,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.kind = kind
        self.title = title
        self.body = body
        self.fields = fields
        self.sourceDate = sourceDate
        self.sourceApp = sourceApp
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(_ card: CaptureCard) {
        self.init(
            kind: card.kind,
            title: card.title,
            body: card.body,
            fields: card.fields,
            sourceDate: card.sourceDate,
            sourceApp: card.sourceApp,
            createdAt: card.createdAt,
            updatedAt: card.updatedAt
        )
    }
}

/// A built, not-yet-written export file. `text` is the exact string the file
/// will contain, so the byte-size caption and the previews are rendered from
/// memory (C-EXPORT-2).
struct CardExportDocument: Equatable {
    let format: CardExportFormat
    let filename: String
    let text: String

    var data: Data { Data(text.utf8) }
    var byteCount: Int { data.count }

    /// "1 byte" / "N bytes" (Nova: pluralize; raw bytes, no KB/MB rounding).
    var byteCountText: String {
        byteCount == 1 ? "1 byte" : "\(byteCount) bytes"
    }

    /// First three non-blank lines, used for the X0 preview. Truncation for
    /// display is the view's job.
    var previewLines: [String] {
        Array(
            text
                .components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .prefix(3)
        )
    }
}

enum CardExportError: Error, Equatable {
    case encodingFailed
    /// X1: one or more selected cards has nothing to export (C-EXPORT-10).
    case emptyCard
    /// X1: no card selected; the UI never asks for this (C-EXPORT-17).
    case noCards
    /// X1: exactly one card selected. A batch is 2…50 by definition and X0 owns
    /// the single-card route, so a one-card selection is rejected here too
    /// (C-EXPORT-17).
    case singleCard
    /// X1: more than `CardExport.maxBatchCount` cards, rejected before a file
    /// is built (C-EXPORT-17).
    case tooManyCards(Int)
}

/// One prepared batch: exactly one document per selected card, in selection
/// order. Built entirely in memory; nothing here touches a file (C-EXPORT-13).
struct CardExportBatch: Equatable {
    let format: CardExportFormat
    let documents: [CardExportDocument]

    var count: Int { documents.count }

    var totalByteCount: Int {
        documents.reduce(0) { $0 + $1.byteCount }
    }

    /// "1 byte" / "N bytes" for the review sheet, same raw-bytes rule as X0.
    var totalByteCountText: String {
        totalByteCount == 1 ? "1 byte" : "\(totalByteCount) bytes"
    }
}

/// Pure Markdown/JSON serialization for the single-card export (X0, spec §10).
///
/// No Foundation file, network, or UI API is used here, so the macOS harness
/// exercises the exact formatter the app ships. Privacy rules implemented:
/// allowlisted keys and non-empty values only, Markdown escaping in values,
/// untouched paragraph breaks in the body, day-precision source dates, ISO 8601
/// UTC timestamps, and the source confidence enum `likely | maybe | none`.
enum CardExport {
    /// Stable JSON schema identifier (spec §10.2 / Sentinel C-EXPORT-4).
    static let schema = "screenshot-vault.card/v1"

    /// Filename prefix. The stale-file sweep keys on it (C-EXPORT-3).
    static let filenamePrefix = "screenshot-vault-card-"

    /// X1 cap: 1–50 explicitly selected cards, no select-all (C-EXPORT-10).
    /// Enforced when selecting and again before preparation (C-EXPORT-17).
    static let maxBatchCount = 50

    /// A card with no title, no body, and no non-empty field has nothing to
    /// export, so Share stays disabled (spec §10, CF-19).
    static func isEmpty(_ content: CardExportContent) -> Bool {
        let title = trimmed(content.title)
        let body = CardRules.normalizedBody(content.body)
        let hasField = serializedFields(content).isEmpty == false
        return title == nil && body.isEmpty && !hasField
    }

    /// `screenshot-vault-card-YYYY-MM-DD.{md,json}` using the export date. The
    /// card text never contributes to the name.
    static func filename(
        for format: CardExportFormat,
        exportedAt: Date,
        timeZone: TimeZone = .current
    ) -> String {
        filenamePrefix + dayStamp(exportedAt, timeZone: timeZone)
            + "." + format.fileExtension
    }

    /// Builds one document entirely in memory.
    static func document(
        for content: CardExportContent,
        format: CardExportFormat,
        exportedAt: Date,
        timeZone: TimeZone = .current
    ) throws -> CardExportDocument {
        let text: String
        switch format {
        case .markdown:
            text = markdown(for: content, exportedAt: exportedAt, timeZone: timeZone)
        case .json:
            text = try json(for: content, exportedAt: exportedAt, timeZone: timeZone)
        }
        return CardExportDocument(
            format: format,
            filename: filename(for: format, exportedAt: exportedAt, timeZone: timeZone),
            text: text
        )
    }

    // MARK: - Batch (X1, spec §3)

    /// `screenshot-vault-card-YYYY-MM-DD-NN.{md,json}` with fixed-width `NN`
    /// assigned in selection order (C-EXPORT-12/18). The card text, title,
    /// kind, app label, UUID, and asset ID never contribute to the name.
    static func batchFilename(
        for format: CardExportFormat,
        exportedAt: Date,
        selectionIndex: Int,
        timeZone: TimeZone = .current
    ) -> String {
        filenamePrefix + dayStamp(exportedAt, timeZone: timeZone)
            + "-" + paddedSelectionIndex(selectionIndex)
            + "." + format.fileExtension
    }

    /// Builds every document for one format in memory, in selection order.
    /// Throws before returning anything on an empty selection, an empty card, a
    /// one-card selection, or a selection over the cap, so a caller can never
    /// write a partial batch (C-EXPORT-13/17). A batch is 2…50 by definition;
    /// X0 owns the single-card route, so N=1 is rejected here as a defensive
    /// backstop even though the UI already routes it elsewhere. The serializer
    /// is the same one X0 ships.
    static func documents(
        for contents: [CardExportContent],
        format: CardExportFormat,
        exportedAt: Date,
        timeZone: TimeZone = .current
    ) throws -> [CardExportDocument] {
        guard !contents.isEmpty else { throw CardExportError.noCards }
        guard contents.count <= maxBatchCount else {
            throw CardExportError.tooManyCards(contents.count)
        }
        guard !contents.contains(where: { isEmpty($0) }) else {
            throw CardExportError.emptyCard
        }
        guard contents.count >= 2 else { throw CardExportError.singleCard }
        var documents: [CardExportDocument] = []
        documents.reserveCapacity(contents.count)
        for (offset, content) in contents.enumerated() {
            let text: String
            switch format {
            case .markdown:
                text = markdown(for: content, exportedAt: exportedAt, timeZone: timeZone)
            case .json:
                text = try json(for: content, exportedAt: exportedAt, timeZone: timeZone)
            }
            documents.append(
                CardExportDocument(
                    format: format,
                    filename: batchFilename(
                        for: format,
                        exportedAt: exportedAt,
                        selectionIndex: offset + 1,
                        timeZone: timeZone
                    ),
                    text: text
                )
            )
        }
        return documents
    }

    /// The batch wrapper: the same documents plus the aggregate size the review
    /// sheet shows. Both builders are pure and memory-only.
    static func batch(
        for contents: [CardExportContent],
        format: CardExportFormat,
        exportedAt: Date,
        timeZone: TimeZone = .current
    ) throws -> CardExportBatch {
        CardExportBatch(
            format: format,
            documents: try documents(
                for: contents, format: format, exportedAt: exportedAt, timeZone: timeZone
            )
        )
    }

    /// Two digits, no locale: "01"…"50". The only varying part of a batch name.
    static func paddedSelectionIndex(_ index: Int) -> String {
        index < 10 ? "0\(index)" : "\(index)"
    }

    // MARK: - Markdown (spec §10.1)

    static func markdown(
        for content: CardExportContent,
        exportedAt: Date,
        timeZone: TimeZone = .current
    ) -> String {
        var lines: [String] = []

        let heading = trimmed(content.title) ?? content.kind.label
        lines.append("# " + escapedValue(heading))
        lines.append("")

        if let sourceDate = content.sourceDate {
            lines.append(
                "- Captured from a screenshot on \(displayDay(sourceDate, timeZone: timeZone))"
            )
        } else {
            lines.append("- Captured from a screenshot")
        }

        if let sourceApp = content.sourceApp,
           let confidence = confidenceWord(sourceApp) {
            lines.append(
                "- Source app: \(escapedValue(sourceApp.label)) (\(confidence))"
            )
        }

        lines.append("- Kind: \(content.kind.label)")
        lines.append(
            "- Created: \(dayStamp(content.createdAt, timeZone: timeZone))"
                + "  ·  Updated: \(dayStamp(content.updatedAt, timeZone: timeZone))"
        )

        let body = escapedBody(content.body)
        if !body.isEmpty {
            lines.append("")
            lines.append(body)
        }

        let fields = serializedFields(content)
        if !fields.isEmpty {
            lines.append("")
            lines.append("## Fields")
            for field in fields {
                lines.append("- **\(field.label):** \(escapedValue(field.value))")
            }
        }

        lines.append("")
        lines.append("---")
        lines.append(
            "Captured with Screenshot Vault on this iPhone. Exported by you on "
                + "\(displayDay(exportedAt, timeZone: timeZone))."
        )
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - JSON (spec §10.2)

    static func json(
        for content: CardExportContent,
        exportedAt: Date,
        timeZone: TimeZone = .current
    ) throws -> String {
        var root: [String: Any] = [
            "schema": schema,
            "kind": content.kind.rawValue,
        ]

        if let title = trimmed(content.title) {
            root["title"] = title
        }
        let body = CardRules.normalizedBody(content.body)
        if !body.isEmpty {
            root["body"] = body
        }

        let fields = serializedFields(content)
        if !fields.isEmpty {
            var object: [String: String] = [:]
            for field in fields {
                object[field.key] = field.value
            }
            root["fields"] = object
        }

        var source: [String: Any] = ["capturedFrom": "screenshot"]
        if let sourceDate = content.sourceDate {
            source["capturedDate"] = dayStamp(sourceDate, timeZone: timeZone)
        }
        if let sourceApp = content.sourceApp,
           let label = trimmed(sourceApp.label) {
            // A correction is no longer a guess, so it carries the `none`
            // confidence word with `corrected: true` (C-EXPORT-4).
            let confidence = sourceApp.corrected
                ? SourceAppBand.none.rawValue
                : sourceApp.band.rawValue
            source["sourceApp"] = [
                "label": label,
                "confidence": confidence,
                "corrected": sourceApp.corrected,
            ]
        }
        root["source"] = source

        root["createdAt"] = isoTimestamp(content.createdAt)
        root["updatedAt"] = isoTimestamp(content.updatedAt)
        root["exportedAt"] = isoTimestamp(exportedAt)

        guard let data = try? JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else {
            throw CardExportError.encodingFailed
        }
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    // MARK: - Field allowlist

    /// Non-empty allowlisted fields for the kind, in the fixed display order.
    /// Unknown keys and blank values are dropped (spec §5.2, C-EXPORT-4).
    static func serializedFields(
        _ content: CardExportContent
    ) -> [(key: String, label: String, value: String)] {
        let allowed = content.kind.allowedFields
        var result: [(key: String, label: String, value: String)] = []
        for key in CardFields.order where allowed.contains(key) {
            guard let raw = content.fields[key] else { continue }
            let value = singleLine(raw)
            guard !value.isEmpty else { continue }
            result.append((key, CardFields.label(key), value))
        }
        return result
    }

    // MARK: - Escaping

    /// Characters that can change inline Markdown rendering anywhere in a
    /// value. `.`, `-`, `+`, `!`, and `?` are not escaped so amounts and dates
    /// stay readable; a leading `#` or `>` is neutralised in `escapedValue`.
    private static let inlineSpecials: Set<Character> = [
        "\\", "`", "*", "_", "[", "]", "<", ">", "|", "~", "&",
    ]

    /// Escapes a single-line value (title, field value, source-app label).
    /// Newlines become spaces so a value can never open a new block.
    static func escapedValue(_ raw: String) -> String {
        let text = singleLine(raw)
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            if inlineSpecials.contains(character) {
                out.append("\\")
            }
            out.append(character)
        }
        // A value never starts a line here, but a leading block marker in a
        // single-line context is cheap to neutralise.
        if let first = out.first, first == "#" || first == ">" {
            out = "\\" + out
        }
        return out
    }

    /// Keeps the user's paragraph breaks and plain text, escaping only lines
    /// that Markdown would otherwise reinterpret as a heading, quote, code
    /// fence, thematic break, or setext underline (spec §10.1: never beyond
    /// what breaks rendering). List items stay untouched.
    static func escapedBody(_ raw: String) -> String {
        CardRules.normalizedBody(raw)
            .components(separatedBy: "\n")
            .map { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard let first = trimmed.first else { return line }
                let isHead = first == "#" || first == ">" || first == "`"
                let uniformRun = trimmed.allSatisfy { $0 == first } && trimmed.count >= 3
                let isThematic = uniformRun && (first == "-" || first == "*" || first == "_")
                let isSetext = trimmed.allSatisfy { $0 == "=" }
                guard isHead || isThematic || isSetext else { return line }
                guard let index = line.firstIndex(where: { !$0.isWhitespace }) else {
                    return "\\" + line
                }
                var out = line
                out.insert("\\", at: index)
                return out
            }
            .joined(separator: "\n")
    }

    // MARK: - Formatting

    /// "likely" / "maybe" / "set by you"; nil when the snapshot has no usable
    /// app label, so the source line is omitted.
    static func confidenceWord(_ sourceApp: CardSourceApp) -> String? {
        guard !sourceApp.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        if sourceApp.corrected { return "set by you" }
        switch sourceApp.band {
        case .likely: return SourceAppBand.likely.confidenceWord
        case .maybe: return SourceAppBand.maybe.confidenceWord
        case .none: return nil
        }
    }

    /// "3 Dec 2026" for the Markdown captured line and footer.
    static func displayDay(_ date: Date, timeZone: TimeZone) -> String {
        formatter("d MMM yyyy", timeZone: timeZone).string(from: date)
    }

    /// "2026-12-13" for filenames, Markdown timestamps, and `capturedDate`.
    static func dayStamp(_ date: Date, timeZone: TimeZone) -> String {
        formatter("yyyy-MM-dd", timeZone: timeZone).string(from: date)
    }

    /// ISO 8601 UTC with seconds, e.g. "2026-12-03T18:20:00Z".
    static func isoTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func formatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format
        return formatter
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    /// Collapses line endings and runs of whitespace so one value stays one
    /// line. Field editors are single-line today; this keeps a pasted newline
    /// from breaking the Markdown list.
    private static func singleLine(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
