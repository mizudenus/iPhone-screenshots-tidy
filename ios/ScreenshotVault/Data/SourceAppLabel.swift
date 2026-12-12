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
}

/// Effective source-app label for one screenshot.
///
/// A user-confirmed correction always wins over the heuristic guess and is
/// reported as `corrected: true` with no confidence band — it is no longer a
/// guess, so no "Likely"/"Maybe" word applies. Uncorrected assets carry the
/// guess's band; when the band is `.none` there is nothing to show, so `app`
/// is nil and the UI keeps the row height without a chip.
struct SourceAppLabel: Equatable {
    let app: String?
    let band: SourceAppBand
    let corrected: Bool

    static let none = SourceAppLabel(app: nil, band: .none, corrected: false)

    /// Builds the effective label from stored columns. Raw confidence never
    /// leaves this function.
    static func effective(
        guess: String?, confidence: Double?, override: String?
    ) -> SourceAppLabel {
        if let override {
            let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return SourceAppLabel(app: trimmed, band: .none, corrected: true)
            }
        }
        let band = SourceAppBand.band(for: confidence)
        guard band != .none,
              let guess,
              !guess.isEmpty,
              guess != SourceAppGuess.unknown.rawValue else {
            return .none
        }
        return SourceAppLabel(app: guess, band: band, corrected: false)
    }
}
