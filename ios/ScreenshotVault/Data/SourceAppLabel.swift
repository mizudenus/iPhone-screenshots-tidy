import Foundation

/// Coarse confidence band for a source-app guess. Sentinel C-SRC-2: the UI and
/// export use this band and never a raw numeric confidence.
enum SourceAppBand: String, Equatable {
    case likely
    case maybe
    case none

    /// Spec thresholds: ≥ 0.80 likely, 0.50–0.79 maybe, < 0.50 none.
    static func band(for confidence: Double?) -> SourceAppBand {
        guard let confidence else { return .none }
        if confidence >= 0.80 { return .likely }
        if confidence >= 0.50 { return .maybe }
        return .none
    }

    /// The word shown in VoiceOver and in the exported Markdown line.
    var confidenceWord: String {
        switch self {
        case .likely: "likely"
        case .maybe: "maybe"
        case .none: "none"
        }
    }
}

/// Where an effective source-app label came from. Used only for copy and the
/// card snapshot; the raw heuristic score is never stored here.
enum SourceAppScope: String, Equatable {
    case heuristic
    case perAsset
    case perApp
}

/// Display names for the fixed heuristic categories. These are on-device copy
/// only; no installed-app list is ever read or sent anywhere.
enum SourceAppDisplay {
    static func name(forGuess raw: String) -> String {
        switch raw {
        case SourceAppGuess.duolingo.rawValue: "Duolingo"
        case SourceAppGuess.receipt.rawValue: "Receipts"
        case SourceAppGuess.chat.rawValue: "Messages"
        case SourceAppGuess.settings.rawValue: "Settings"
        case SourceAppGuess.article.rawValue: "Articles"
        default: raw
        }
    }

    /// The category a correction applies to, as display copy (Nova §8 ruling).
    /// Returns nil for an unknown or empty category so the sheet never invents
    /// a scope; internal keys never reach the screen.
    static func categoryName(forGuess raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != SourceAppGuess.unknown.rawValue else {
            return nil
        }
        return name(forGuess: trimmed)
    }

    /// Exact category-scope caption shown with the correction actions. It uses
    /// display names only: choosing "Amazon" in Receipts still reads "all
    /// Receipts screenshots".
    static func categoryScopeSentence(category: String) -> String {
        "Your choice applies to all \(category) screenshots, not just this one."
    }

    /// The scope applies to Use the guess too: clearing reverts the whole
    /// category, not only this screenshot.
    static func categoryScopeClearsSentence(category: String) -> String {
        "Use the guess also clears your choice for all \(category) screenshots."
    }
}

/// Effective source-app label for one screenshot.
///
/// Precedence (Sentinel Stage B1 addendum): a per-app user-confirmed label wins
/// over a per-asset override, which wins over the heuristic guess. A corrected
/// value is no longer a guess, so it carries no band. Uncorrected assets carry
/// the guess's band; when the band is `.none` there is nothing to show, so
/// `app` is nil and the UI keeps the row height without a chip.
struct SourceAppLabel: Equatable {
    let app: String?
    let band: SourceAppBand
    let corrected: Bool
    let scope: SourceAppScope

    static let none = SourceAppLabel(
        app: nil, band: .none, corrected: false, scope: .heuristic
    )

    /// Builds the effective label from stored columns. Raw confidence never
    /// leaves this function; `appRule` is the user-confirmed label for this
    /// asset's heuristic category, if one exists.
    static func effective(
        guess: String?,
        confidence: Double?,
        override: String?,
        appRule: String? = nil
    ) -> SourceAppLabel {
        if let rule = trimmed(appRule) {
            return SourceAppLabel(app: rule, band: .none, corrected: true, scope: .perApp)
        }
        if let override = trimmed(override) {
            return SourceAppLabel(
                app: override, band: .none, corrected: true, scope: .perAsset
            )
        }
        let band = SourceAppBand.band(for: confidence)
        guard band != .none,
              let guess,
              !guess.isEmpty,
              guess != SourceAppGuess.unknown.rawValue else {
            return .none
        }
        return SourceAppLabel(
            app: SourceAppDisplay.name(forGuess: guess),
            band: band,
            corrected: false,
            scope: .heuristic
        )
    }

    /// The heuristic category may seed a per-app rule only when it is a real
    /// guess; empty and `unknown` categories cannot (C-SRC-5).
    static func ruleKey(forGuess guess: String?) -> String? {
        guard let guess = trimmed(guess)?.lowercased(),
              guess != SourceAppGuess.unknown.rawValue,
              SourceAppGuess.allCases.contains(where: { $0.rawValue == guess }) else {
            return nil
        }
        return guess
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }
}

/// The source-app values a card snapshots at capture time (C-UI-5). The scope
/// powers provenance copy; no confidence number is ever stored or shown.
struct CardSourceApp: Equatable {
    let label: String
    let band: SourceAppBand
    let corrected: Bool
    let scope: SourceAppScope

    init?(_ label: SourceAppLabel) {
        guard let app = label.app else { return nil }
        self.label = app
        self.band = label.band
        self.corrected = label.corrected
        self.scope = label.scope
    }

    /// Reads a snapshot back from storage. Only the four display fields are
    /// persisted; the label was already validated when it was written.
    init(label: String, band: SourceAppBand, corrected: Bool, scope: SourceAppScope) {
        self.label = label
        self.band = band
        self.corrected = corrected
        self.scope = scope
    }
}
