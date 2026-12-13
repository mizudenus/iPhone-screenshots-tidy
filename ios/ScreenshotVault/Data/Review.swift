import Foundation

/// The three display bands from spec §7. The numeric thresholds stay in
/// `UsefulnessScorer`; the UI only maps the engine verdict to a label, so the
/// score can never be shown as a number (C-UI-2).
enum ReviewBand: String, Equatable, CaseIterable {
    case likely
    case look
    case notUseful

    static func from(score: Double?) -> ReviewBand? {
        guard let score else { return nil }
        switch UsefulnessScorer.classify(score) {
        case .keep: return .likely
        case .review: return .look
        case .discard: return .notUseful
        }
    }

    /// Sentence-case label; always rendered as text, never color alone.
    var label: String {
        switch self {
        case .likely: "Likely useful"
        case .look: "Needs a look"
        case .notUseful: "Not useful"
        }
    }

    /// Suggested order: likely useful, then needs a look, then not useful.
    var sortRank: Int {
        switch self {
        case .likely: 0
        case .look: 1
        case .notUseful: 2
        }
    }
}

enum ReviewSort: String, CaseIterable, Identifiable {
    case suggested
    case newest
    case oldest

    /// R2 (F6.12): the tag chips open on newest-first.
    static let `default`: ReviewSort = .newest

    var id: String { rawValue }

    var label: String {
        switch self {
        case .suggested: "Suggested"
        case .newest: "Newest"
        case .oldest: "Oldest"
        }
    }
}

/// One row of the review queue. `assetID` is the internal navigation key; it is
/// never rendered or announced. The struct carries only band/reason/date/app
/// label data, never OCR text or a numeric score for display.
struct ReviewRow: Identifiable, Equatable {
    let assetID: String
    let createdAt: Date?
    let score: Double?
    let reason: String?
    let decision: ReviewDecision?
    let sourceApp: SourceAppLabel
    /// OCR line count for the shipped cleanup order and the content rule.
    let ocrLineCount: Int
    /// SQL saw at least one non-whitespace OCR line (R1 content rule).
    let hasOCRText: Bool
    /// Readable cards that carry content (C4-9 tolerant decode).
    let cardCount: Int

    init(
        assetID: String,
        createdAt: Date?,
        score: Double?,
        reason: String?,
        decision: ReviewDecision?,
        sourceApp: SourceAppLabel,
        ocrLineCount: Int = 0,
        hasOCRText: Bool = false,
        cardCount: Int = 0
    ) {
        self.assetID = assetID
        self.createdAt = createdAt
        self.score = score
        self.reason = reason
        self.decision = decision
        self.sourceApp = sourceApp
        self.ocrLineCount = ocrLineCount
        self.hasOCRText = hasOCRText
        self.cardCount = cardCount
    }

    var id: String { assetID }
    var band: ReviewBand? { ReviewBand.from(score: score) }

    /// True once usefulness scoring has produced a reason for this asset.
    var isScored: Bool { score != nil }

    /// The R1 reviewable rule, unchanged: indexed with non-whitespace OCR text
    /// or a non-empty card. A zero-content row is listed, never selectable.
    var hasContent: Bool { hasOCRText || ocrLineCount > 0 || cardCount > 0 }
    var isReviewable: Bool { hasContent }

    /// The same row as an R1 cleanup candidate, so Review reuses the R1
    /// selection, cap, and Select All machinery without a second rule.
    var cleanupCandidate: CleanupCandidate {
        CleanupCandidate(
            assetID: assetID,
            createdAt: createdAt,
            score: score,
            decision: decision,
            lineCount: ocrLineCount,
            cardCount: cardCount,
            hasOCRText: hasOCRText || ocrLineCount > 0,
            hasCardContent: cardCount > 0
        )
    }

    func with(decision: ReviewDecision?) -> ReviewRow {
        ReviewRow(
            assetID: assetID,
            createdAt: createdAt,
            score: score,
            reason: reason,
            decision: decision,
            sourceApp: sourceApp,
            ocrLineCount: ocrLineCount,
            hasOCRText: hasOCRText,
            cardCount: cardCount
        )
    }
}

/// Pure ordering used by R0. Suggested = band descending, then score
/// descending, then creation date descending. Ordering never mutates data.
enum ReviewSorting {
    static func sorted(_ rows: [ReviewRow], by sort: ReviewSort) -> [ReviewRow] {
        switch sort {
        case .suggested:
            return rows.sorted(by: suggestedBefore)
        case .newest:
            return rows.sorted(by: newestBefore)
        case .oldest:
            return rows.sorted(by: oldestBefore)
        }
    }

    private static func suggestedBefore(_ lhs: ReviewRow, _ rhs: ReviewRow) -> Bool {
        let lhsBand = lhs.band?.sortRank ?? 3
        let rhsBand = rhs.band?.sortRank ?? 3
        if lhsBand != rhsBand { return lhsBand < rhsBand }
        let lhsScore = lhs.score ?? -1
        let rhsScore = rhs.score ?? -1
        if lhsScore != rhsScore { return lhsScore > rhsScore }
        return newestBefore(lhs, rhs)
    }

    private static func newestBefore(_ lhs: ReviewRow, _ rhs: ReviewRow) -> Bool {
        switch (lhs.createdAt, rhs.createdAt) {
        case let (l?, r?): return l > r
        case (nil, _): return false
        case (_, nil): return true
        }
    }

    private static func oldestBefore(_ lhs: ReviewRow, _ rhs: ReviewRow) -> Bool {
        switch (lhs.createdAt, rhs.createdAt) {
        case let (l?, r?): return l < r
        case (nil, _): return false
        case (_, nil): return true
        }
    }
}

/// Fixed copy for the review surfaces (spec §6/§7/§8). Every reason string is
/// in one place so QA can assert it; none interpolates OCR text, entities, or a
/// filename (C-UI-2).
enum ReviewCopy {
    static let headerLine =
        "Sorted by how useful it looks. Nothing is deleted or moved automatically."
    static let footerLine =
        "Nothing here deletes a screenshot by itself. Cleanup lets you choose, with review first."
    static let footerPrivacy = "Usefulness is scored on this iPhone. Nothing is uploaded."
    static let labelOnly = "Only a label. Nothing is deleted."
    static let whyTitle = "Why this?"
    static let whyScored = "Scored with rules on this iPhone."
    static let whyOverride = "Your choices override the score."

    // MARK: R2 tag chips (F6.12/F6.14/F6.15)

    // Binding copy from Nova's R2 spec §8 ruling 23. A tag *is* the stored
    // decision.
    static let chipAll = "All"
    static let chipUnreviewed = "Unreviewed"
    static let chipKeep = "Keep"
    static let chipNeedsLook = "Needs a look"
    static let chipNotUseful = "Not useful"

    /// Chip label with its exact count, e.g. "Unreviewed 12".
    static func chipLabel(_ title: String, count: Int) -> String {
        "\(title) \(count)"
    }

    /// Chip VoiceOver label (spec §3.3): "{label}, filter, {N} screenshots"
    /// plus ", selected" on the active chip. Pure so QA can pin the wording.
    static func chipVoiceOver(_ title: String, count: Int, selected: Bool) -> String {
        "\(title), filter, \(count) screenshots" + (selected ? ", selected" : "")
    }

    /// The select-mode Cleanup action, e.g. "Review 3…" (N = 0 stays visible
    /// and disabled). Never labeled "Delete".
    static func cleanupAction(_ count: Int) -> String {
        "Review \(count)…"
    }

    /// VoiceOver hints for one row: unchanged outside select mode; in select
    /// mode the same tap now toggles the in-memory selection.
    static let openHint = "Double-tap to open."
    static let selectHint = "Double-tap to select."

    /// Maps the closed reason vocabulary to one plain sentence. Unknown values
    /// degrade to a neutral sentence rather than leaking raw text.
    static func reasonSentence(_ reason: String?) -> String {
        guard let reason, !reason.isEmpty else { return "Not scored yet." }
        switch reason {
        case "dense text", "multi-line content", "dense content":
            return "Dense text that may be worth keeping."
        case "short lines only", "very little text":
            return "Short text; a person should decide."
        case "low text coverage":
            return "Mostly empty screen."
        case "mostly repeated lines", "repeated lines":
            return "Mostly repeated lines."
        case "one line dominates":
            return "One line takes up most of the screen."
        case "looks like a status bar":
            return "Looks like the status bar."
        case "keyboard overlay with little content":
            return "Looks like a keyboard, not content."
        case "settings-style list":
            return "Looks like a settings screen."
        case "navigation chrome only":
            return "Mostly navigation buttons."
        case "contains a link":
            return "Has a link you can open later."
        case "contains an email address":
            return "Contains an email address."
        case "contains a phone number":
            return "Contains a phone number."
        case "contains a date":
            return "Contains a date you may want."
        case "contains an amount":
            return "Looks like a receipt with an amount."
        case "mixed signals":
            return "Short text; a person should decide."
        default:
            return "Short text; a person should decide."
        }
    }

    static func actionLabel(_ decision: ReviewDecision) -> String {
        switch decision {
        case .keep: "Keep"
        case .review: "Review"
        case .discard: "Not useful"
        }
    }

    /// Copy shown after a single decision (spec §6.3).
    static func appliedToast(_ decision: ReviewDecision) -> String {
        switch decision {
        case .keep: "Kept"
        case .review: "To review"
        case .discard: "Marked not useful"
        }
    }

    /// One undo toast covers a whole batch (spec §6.4).
    static func batchToast(_ decision: ReviewDecision, count: Int) -> String {
        switch decision {
        case .keep: "\(count) kept"
        case .review: "\(count) to review"
        case .discard: "\(count) marked not useful"
        }
    }

    static func batchQuestion(_ decision: ReviewDecision, count: Int) -> String {
        switch decision {
        case .keep:
            return "Keep \(count) screenshots? This only changes their label. Nothing is deleted."
        case .review:
            return "Mark \(count) to review? This only changes their label. Nothing is deleted."
        case .discard:
            return "Mark \(count) as not useful? This only changes their label. Nothing is deleted."
        }
    }

    static func batchConfirm(_ decision: ReviewDecision, count: Int) -> String {
        "\(actionLabel(decision)) \(count)"
    }
}

/// Pure capture helpers: prefill selection, the suggested kind, and the field
/// ordering. No I/O; run over already-stored OCR lines only.
enum CardSuggestion {
    struct SourceLine {
        let text: String
        let confidence: Float
    }

    static let prefillConfidence: Float = 0.5
    static let prefillLimit = 2_000

    /// Lines at or above the confidence floor, joined in reading order, capped
    /// at 2,000 characters. Never invents text.
    static func prefillBody(from lines: [SourceLine]) -> String {
        let kept = lines
            .filter { $0.confidence >= prefillConfidence }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var body = kept.joined(separator: "\n")
        if body.count > prefillLimit {
            body = String(body.prefix(prefillLimit))
        }
        return body
    }

    /// Default kind from the stored text. Deterministic and value-free: it only
    /// chooses a kind, never copies an entity value into a field.
    static func suggestedKind(for lineTexts: [String]) -> CardKind {
        let lowered = lineTexts.joined(separator: "\n").lowercased()
        if hasURL(lowered) { return .link }
        if hasReceiptSignal(lowered) { return .receipt }
        if hasTwoLanguages(lineTexts) { return .translation }
        if hasQuoteSignal(lineTexts) { return .quote }
        return .note
    }

    private static func hasURL(_ lowered: String) -> Bool {
        lowered.contains("http://") || lowered.contains("https://")
            || lowered.contains("www.")
            || lowered.split(whereSeparator: { $0.isWhitespace })
                .contains { $0.contains(".com") || $0.contains(".org") || $0.contains(".net") }
    }

    private static func hasReceiptSignal(_ lowered: String) -> Bool {
        let words = ["total", "subtotal", "receipt", "invoice", "order", "amount due",
                     "tracking", "qty"]
        if words.contains(where: { lowered.contains($0) }) { return true }
        return lowered.contains(where: { "$€£¥".contains($0) })
    }

    private static func hasTwoLanguages(_ lines: [String]) -> Bool {
        var hasCJK = false
        var hasLatin = false
        for line in lines {
            for scalar in line.unicodeScalars {
                switch scalar.value {
                case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF:
                    hasCJK = true
                case 0x41...0x5A, 0x61...0x7A:
                    hasLatin = true
                default:
                    break
                }
            }
        }
        return hasCJK && hasLatin
    }

    private static func hasQuoteSignal(_ lines: [String]) -> Bool {
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("\"") || trimmed.hasPrefix("\u{201C}")
                || trimmed.hasPrefix("\u{2018}") {
                return true
            }
            if trimmed.contains(" \u{2014} ") { return true }
        }
        return false
    }
}

/// Field metadata shared by C1 and C2: presentation order, label, and keyboard
/// hints. Keys match `CardKind` allowlists exactly.
enum CardFields {
    static let order: [String] = [
        "url", "sourceText", "translation", "merchant", "total", "currency",
        "tracking", "date", "attribution", "sourceLanguage", "targetLanguage",
        "note",
    ]

    static func label(_ key: String) -> String {
        switch key {
        case "url": "URL"
        case "sourceText": "Source text"
        case "translation": "Translation"
        case "merchant": "Merchant"
        case "total": "Total"
        case "currency": "Currency"
        case "tracking": "Order or tracking number"
        case "date": "Date"
        case "attribution": "Attribution"
        case "sourceLanguage": "Source language"
        case "targetLanguage": "Target language"
        case "note": "Note"
        default: key
        }
    }

    static func isURL(_ key: String) -> Bool { key == "url" }

    /// Required fields that must be non-empty before Save is enabled.
    static func required(_ kind: CardKind) -> [String] {
        kind.requiredFields
    }

    /// Deterministic field list for a kind (required first, then optional, then
    /// receipt's at-least-one set).
    static func keys(for kind: CardKind) -> [String] {
        let all = Set(kind.requiredFields + kind.optionalFields + kind.atLeastOneFields)
        return order.filter { all.contains($0) }
    }
}
