import Foundation
import CoreGraphics

/// Library search-results selection rules for the "Use case 01 — Search
/// screenshots. Review. Act." flow.
///
/// Pure and in-memory: no PhotoKit, vault write, marker write, SwiftUI, or
/// network API lives here, so the macOS harness exercises exactly what the app
/// ships. Every rule reuses the shipped `CleanupSelection` (in-memory items,
/// 50-cap, Kept rule, notices). Nothing here deletes, exports, or persists.

/// One search hit's non-PII display/selection facts, read from the vault off
/// the main actor. `sourceApp` is the existing effective label (nil = none).
struct SearchResultDetail: Equatable, Identifiable {
    let candidate: CleanupCandidate
    let sourceApp: String?
    let indexed: Bool

    var id: String { candidate.assetID }
    var assetID: String { candidate.assetID }
    var createdAt: Date? { candidate.createdAt }
    var lineCount: Int { candidate.lineCount }
    var decision: ReviewDecision? { candidate.decision }
    var hasContent: Bool { candidate.hasContent }
}

/// The ordered result set a Manual check screen pages through, and where it
/// opened from. Identifiers only: no content, no decision.
struct ManualCheckContext: Hashable, Equatable {
    let assetIDs: [String]
    let startID: String
    let query: String
    let cameFromSelect: Bool
}

/// Which way a drag across the search grid changes tiles. Decided once from
/// the tile where the finger landed: selected → removing, unselected → adding.
enum SearchSweepMode: Equatable {
    case add
    case remove
}

/// The two Manual check bottom-bar actions. Both write an existing
/// `ReviewDecision` label only; the screenshot is untouched.
enum ManualDecisionAction: Equatable {
    case flag
    case confirm
}

enum SearchSelectionRules {
    /// Visible results after the sort/filter chips: optional source-app filter,
    /// newest or oldest first (undated last), ties keep search order.
    static func orderedHits(
        _ hits: [SearchHit],
        details: [String: SearchResultDetail],
        newestFirst: Bool,
        sourceApp: String?
    ) -> [SearchHit] {
        let filtered = hits.filter { hit in
            guard let sourceApp else { return true }
            return details[hit.assetID]?.sourceApp == sourceApp
        }
        return filtered.enumerated().sorted { lhs, rhs in
            switch (lhs.element.createdAt, rhs.element.createdAt) {
            case let (x?, y?):
                if x != y { return newestFirst ? x > y : x < y }
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                break
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Distinct source-app labels present in the current hits, sorted for the
    /// Filters menu. Never includes filenames or asset identifiers.
    static func availableSources(
        hits: [SearchHit], details: [String: SearchResultDetail]
    ) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for hit in hits {
            guard let app = details[hit.assetID]?.sourceApp, !app.isEmpty else { continue }
            if seen.insert(app).inserted { result.append(app) }
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Ordered, deduplicated cleanup candidates for the current hits. A hit's
    /// matched OCR line proves text exists, so a hit whose detail row could not
    /// be read still yields a truthful OCR-backed candidate; a detail that
    /// says the row has no content is never selectable.
    static func candidates(
        hits: [SearchHit], details: [String: SearchResultDetail]
    ) -> [CleanupCandidate] {
        var seen = Set<String>()
        var result: [CleanupCandidate] = []
        for hit in hits {
            guard seen.insert(hit.assetID).inserted else { continue }
            if let detail = details[hit.assetID] {
                if detail.candidate.hasContent { result.append(detail.candidate) }
            } else {
                result.append(
                    CleanupCandidate(
                        assetID: hit.assetID,
                        createdAt: hit.createdAt,
                        score: nil,
                        decision: nil,
                        lineCount: 0,
                        cardCount: 0,
                        hasOCRText: true,
                        hasCardContent: false
                    )
                )
            }
        }
        return result
    }

    /// Select all over the current results. Reuses the shipped `selectAll`:
    /// the 50-cap holds, Kept rows are never bulk-selected, and the cap notice
    /// appears only when the cap actually stopped the fill. A Kept row that
    /// was skipped is explained with the existing R1 kept copy.
    static func selectAll(
        selection: inout CleanupSelection, ordered: [CleanupCandidate]
    ) -> CleanupSelectionChange {
        let kept = ordered.filter(\.isKept).count
        var change = selection.selectAll(
            ordered,
            filter: .all,
            exactFilterCount: ordered.count,
            exactFilterKeptCount: kept
        )
        if kept > selection.selectedKeptCount,
           !change.notices.contains(.keptSkipped) {
            change.notices.append(.keptSkipped)
        }
        return change
    }

    /// Toolbar title: "Select all" until every eligible result is selected,
    /// then "Clear all".
    static func middleTitle(
        selection: CleanupSelection, ordered: [CleanupCandidate]
    ) -> String {
        let kept = ordered.filter(\.isKept).count
        return selection.isComplete(
            filterCount: ordered.count, filterKeptCount: kept
        ) ? SearchCopy.clearAll : SearchCopy.selectAll
    }

    /// Selected identifiers in results order (stable export order).
    static func selectedIDs(
        selection: CleanupSelection, ordered: [CleanupCandidate]
    ) -> [String] {
        ordered.map(\.assetID).filter { selection.contains($0) }
    }

    /// The single selected identifier when exactly one result is selected.
    static func singleSelectionID(_ selection: CleanupSelection) -> String? {
        guard selection.count == 1 else { return nil }
        return selection.identifiers.first
    }

    /// Drag direction fixed at the start tile.
    static func sweepMode(startSelected: Bool) -> SearchSweepMode {
        startSelected ? .remove : .add
    }

    /// Applies one drag step to the tiles it newly touched.
    ///
    /// Adding skips Kept rows (strict exclusion: Keep is explicit-tap-only and
    /// never bulk-selected) and reports the existing kept copy; the 50-cap and
    /// its notice come straight from `CleanupSelection.toggle`. Removing is
    /// non-destructive and may clear an explicitly selected Kept row.
    static func sweep(
        selection: inout CleanupSelection,
        ordered: [CleanupCandidate],
        mode: SearchSweepMode,
        visiting ids: Set<String>
    ) -> CleanupSelectionChange {
        var combined = CleanupSelectionChange()
        for candidate in ordered where ids.contains(candidate.assetID) {
            switch mode {
            case .add:
                if candidate.isKept {
                    if !combined.notices.contains(.keptSkipped) {
                        combined.notices.append(.keptSkipped)
                    }
                    continue
                }
                guard !selection.contains(candidate.assetID) else { continue }
            case .remove:
                guard selection.contains(candidate.assetID) else { continue }
            }
            let change = selection.toggle(candidate)
            combined.changed = combined.changed || change.changed
            combined.refused = combined.refused || change.refused
            combined.added.formUnion(change.added)
            combined.removed.formUnion(change.removed)
            for notice in change.notices where !combined.notices.contains(notice) {
                combined.notices.append(notice)
            }
        }
        return combined
    }

    /// Every tile whose frame the finger segment passes through, sampled every
    /// 6 pt, returned in results order. Pure geometry over grid frames.
    static func tileIDs(
        alongFrom start: CGPoint,
        to end: CGPoint,
        frames: [String: CGRect],
        ordered: [String]
    ) -> [String] {
        guard !frames.isEmpty, !ordered.isEmpty else { return [] }
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = max(abs(dx), abs(dy))
        let steps = max(1, Int(ceil(distance / 6.0)))
        var hit = Set<String>()
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: start.x + dx * t, y: start.y + dy * t)
            for (id, frame) in frames where frame.contains(point) {
                hit.insert(id)
            }
        }
        return ordered.filter { hit.contains($0) }
    }

    /// Manual check pager step. Wraps through all results; nil when there is
    /// nothing to page through.
    static func step(from index: Int, by delta: Int, total: Int) -> Int? {
        guard total > 1, index >= 0, index < total else { return nil }
        let next = (index + delta) % total
        return next < 0 ? next + total : next
    }

    /// Flag toggles the "Needs a look" label; Confirm toggles the Keep label.
    /// Pressing the active action again clears the label back to Unreviewed.
    /// Both are labels only (existing `ReviewDecision`), never a deletion.
    static func nextDecision(
        current: ReviewDecision?, action: ManualDecisionAction
    ) -> ReviewDecision? {
        switch action {
        case .flag: return current == .review ? nil : .review
        case .confirm: return current == .keep ? nil : .keep
        }
    }
}

/// Fixed copy for the rebuilt search-results flow. All strings live here so
/// QA can pin them; none interpolates a filename, identifier, or entity value.
enum SearchCopy {
    static let screenTitle = "Search"
    static let selectTitle = "Select"
    static let select = "Select"
    static let cancel = "Cancel"
    static let selectAll = "Select all"
    static let clearAll = "Clear all"
    static let resultsMetaBrowse = "Screenshots · OCR"
    static let resultsMetaSelect = "Tap or drag to select"
    static let exportAction = "Export content"
    static let deleteAction = "Delete"
    static let selectHint = "Tap or drag across cards to select or deselect. Your choices stay on this iPhone."
    static let longPressHint = "Touch and hold to start selecting."
    static let deleteHint = "Opens the text review before anything is deleted."

    static let chipsScreenshots = "Screenshots"
    static let chipsNewest = "Newest first"
    static let chipsOldest = "Oldest first"
    static let chipsFilters = "Filters"
    static let filtersAllSources = "All sources"

    static let backToResults = "Results"
    static let flag = "Flag"
    static let confirm = "Mark as checked"
    static let flagged = "Flagged"
    static let notFlagged = "Not flagged"
    static let checked = "Checked"
    static let unreviewed = "Unreviewed"
    static let notUseful = "Not useful"
    static let manualHint =
        "Flag and Confirm are labels only. The screenshot stays in Photos; nothing is deleted here."
    static let labelFailed = "Couldn't save the label. Nothing was changed."

    static let selectedValue = "Selected"
    static let notSelectedValue = "Not selected"
    static let browseHint = "Double-tap to open."
    static let toggleHint = "Double-tap to select or deselect."

    static let metaCaptured = "Captured"
    static let metaSourceApp = "Source app"
    static let metaText = "Text"
    static let metaCards = "Cards"
    static let sourceAppUnknown = "Unknown"

    /// "24 results for “duolingo”" (50 hits shows "50+ results for “duolingo”").
    static func header(count: Int, query: String) -> String {
        let amount: String
        if count >= 50 {
            amount = "50+ results"
        } else if count == 1 {
            amount = "1 result"
        } else {
            amount = "\(count) results"
        }
        return "\(amount) for “\(query)”"
    }

    /// Select-mode top-bar center: "Select" at zero, otherwise "N selected".
    static func selectionTitle(_ count: Int) -> String {
        count == 0 ? selectTitle : "\(count) selected"
    }

    /// "Filters" with the active-filter count when one is applied.
    static func filtersChip(activeCount: Int) -> String {
        activeCount > 0 ? "\(chipsFilters) · \(activeCount)" : chipsFilters
    }

    /// "4 selected of 24"; a capped result set shows "4 selected of 50+".
    static func selectedOf(_ count: Int, total: Int) -> String {
        let totalText = total >= 50 ? "\(total)+" : "\(total)"
        return "\(count) selected of \(totalText)"
    }

    /// Manual check top-bar position, e.g. "02 / 24".
    static func position(index: Int, total: Int) -> String {
        String(format: "%02d / %02d", index + 1, total)
    }

    /// Manual check pager caption, e.g. "2 of 24".
    static func counter(index: Int, total: Int) -> String {
        "\(index + 1) of \(total)"
    }

    static func statusPrimary(_ decision: ReviewDecision?) -> String {
        switch decision {
        case .keep: return checked
        case .discard: return notUseful
        default: return unreviewed
        }
    }

    static func statusFlag(_ decision: ReviewDecision?) -> String {
        decision == .review ? flagged : notFlagged
    }

    static func cardTitle(sourceApp: String?) -> String {
        guard let sourceApp, !sourceApp.isEmpty else { return "Screenshot" }
        return sourceApp
    }

    static func lineText(_ count: Int) -> String {
        count == 1 ? "1 line" : "\(count) lines"
    }

    /// "Duolingo · Nov 12" for the compact grid card; source app only when
    /// the screenshot has no date.
    static func cardCaption(sourceApp: String?, date: Date?) -> String {
        let title = cardTitle(sourceApp: sourceApp)
        guard let date else { return title }
        return "\(title) · \(cardDate(date))"
    }

    /// "Nov 12" for the compact grid card; "No date" when the screenshot has none.
    static func cardDate(_ date: Date?) -> String {
        date?.formatted(.dateTime.day().month(.abbreviated)) ?? "No date"
    }

    /// "Nov 12 · 12 lines" (date omitted when the screenshot has none).
    static func cardMeta(date: Date?, lineCount: Int) -> String {
        let lines = lineText(lineCount)
        guard let date else { return lines }
        return "\(date.formatted(.dateTime.day().month(.abbreviated))) · \(lines)"
    }

    static func cardAccessibilityLabel(date: Date?, snippet: String) -> String {
        var label = "Screenshot"
        if let date {
            label += ", " + date.formatted(.dateTime.day().month(.wide).year())
        }
        return label + ". " + snippet
    }
}
