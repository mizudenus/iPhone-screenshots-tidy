import Foundation

/// The five capture-card kinds Phase 2 ships (spec §5.1). The raw value is the
/// literal stored in `card.kind` and exported as `kind`; it never changes.
enum CardKind: String, CaseIterable, Equatable {
    case note
    case quote
    case link
    case receipt
    case translation

    /// User-facing label. UI surfaces may use this; it contains no user content.
    var label: String {
        switch self {
        case .note: "Note"
        case .quote: "Quote"
        case .link: "Link"
        case .receipt: "Receipt or order"
        case .translation: "Translation"
        }
    }

    /// Field keys that must carry a value before the card can be saved.
    var requiredFields: [String] {
        switch self {
        case .note, .quote, .receipt: []
        case .link: ["url"]
        case .translation: ["sourceText", "translation"]
        }
    }

    /// Optional field keys. Empty values are dropped, never stored blank.
    var optionalFields: [String] {
        switch self {
        case .note: []
        case .quote: ["attribution", "note"]
        case .link: ["note"]
        case .receipt: ["merchant", "total", "currency", "tracking", "date", "note"]
        case .translation: ["sourceLanguage", "targetLanguage"]
        }
    }

    /// Receipt cards need at least one of these, not all (spec §5.1).
    var atLeastOneFields: [String] {
        self == .receipt ? ["merchant", "total", "tracking"] : []
    }

    /// The JSON allowlist. Any other key is rejected rather than stored.
    var allowedFields: Set<String> {
        Set(requiredFields + optionalFields + atLeastOneFields)
    }

    /// Note and Quote put their required text in the body; there is no field.
    var requiresBody: Bool {
        self == .note || self == .quote
    }
}

/// A saved capture card. It snapshots its text at capture time and references
/// the source screenshot only by a plain `assetID` plus a display date;
/// re-indexing the screenshot never rewrites a saved card.
///
/// Deliberately absent: images, thumbnails, filenames, paths, OCR text,
/// coordinates, and scores (Sentinel D3/C-EXPORT-4). The PhotoKit identifier is
/// stored internally only, in `assetID`; it is never exported or displayed, and
/// it is not a `View.id` or accessibility string (Sentinel C-CARD-1).
struct CaptureCard: Identifiable, Equatable {
    let id: String
    /// Internal PhotoKit reference, stored so a card can outlive its screenshot.
    /// Never surfaced in UI, accessibility, logs, errors, or export.
    let assetID: String
    let kind: CardKind
    let title: String?
    let body: String
    let fields: [String: String]
    /// Screenshot creation date, day precision for display. Nil when Photos
    /// reported no date. Never a filename or identifier.
    let sourceDate: Date?
    /// Source-app label snapshotted at capture time (C-UI-5). A later per-app
    /// change never rewrites this; C2 offers Update source app instead.
    let sourceApp: CardSourceApp?
    let createdAt: Date
    let updatedAt: Date
}

enum CardError: LocalizedError, Equatable {
    case assetMissing
    case cardMissing
    case missingRequiredFields
    case unallowedField(String)
    case invalidURL

    var errorDescription: String? {
        switch self {
        case .assetMissing: "The screenshot for this card is no longer available."
        case .cardMissing: "This card could not be found."
        case .missingRequiredFields: "Add the required fields to save this card."
        case .unallowedField: "That field can't be saved on this card."
        case .invalidURL: "Enter a web address beginning with https://."
        }
    }
}

/// Normalisation and validation shared by create and update. Pure, no I/O.
enum CardRules {
    /// Trims edges, normalises line endings, and collapses runs of blank lines
    /// to one while keeping the user's single line breaks.
    static func normalizedBody(_ body: String) -> String {
        body
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(
                of: "\n[ \t]*\n[ \t]*\n+", with: "\n\n", options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizedTitle(_ title: String?) -> String? {
        guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// Validates the field allowlist, trims values, and drops empties. Unknown
    /// keys are rejected so no stray or PII-bearing key sneaks into the JSON.
    static func normalizedFields(
        _ fields: [String: String], kind: CardKind
    ) throws -> [String: String] {
        let allowed = kind.allowedFields
        for key in fields.keys where !allowed.contains(key) {
            throw CardError.unallowedField(key)
        }
        var cleaned: [String: String] = [:]
        for (key, value) in fields {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            cleaned[key] = trimmed
        }
        if let url = cleaned["url"] {
            cleaned["url"] = try normalizedURL(url)
        }
        return cleaned
    }

    /// Trims, adds `https://` when the scheme is missing, and rejects anything
    /// that is not an http(s) address with a host.
    static func normalizedURL(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CardError.missingRequiredFields }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            throw CardError.invalidURL
        }
        return candidate
    }

    /// Normalises and validates one card write. Throws before any row is
    /// touched, so a failed save never leaves a partial card behind.
    static func prepare(
        kind: CardKind,
        title: String?,
        body: String,
        fields: [String: String]
    ) throws -> (title: String?, body: String, fields: [String: String]) {
        let body = normalizedBody(body)
        let title = normalizedTitle(title)
        let fields = try normalizedFields(fields, kind: kind)

        if kind.requiresBody && body.isEmpty {
            throw CardError.missingRequiredFields
        }
        for required in kind.requiredFields where fields[required] == nil {
            throw CardError.missingRequiredFields
        }
        if !kind.atLeastOneFields.isEmpty,
           kind.atLeastOneFields.allSatisfy({ fields[$0] == nil }) {
            throw CardError.missingRequiredFields
        }
        return (title, body, fields)
    }
}
