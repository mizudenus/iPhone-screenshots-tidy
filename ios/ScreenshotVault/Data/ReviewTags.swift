import Foundation

/// Phase 4 R2 (F6.12–F6.15) — Review becomes the tag-grouped selection surface.
///
/// A screenshot's tag *is* its stored review decision (Keep / Needs a look /
/// Not useful) plus Unreviewed. This file is the pure model behind the chips,
/// the per-chip counts, the per-chip Select All, and the Cleanup action's
/// enablement. Foundation only: no PhotoKit, SwiftUI, or network API lives here,
/// so the macOS harness exercises exactly what the app ships.
///
/// Nothing here writes the vault, touches PhotoKit, or writes the cleanup
/// marker. Every selection is in-memory, bounded by the existing 50-cap, and
/// keyed by the internal navigation identifier only.

/// The five ruled chips, in Nova's order (F6.12). The chip changes the view and
/// the Select All set, never eligibility.
enum ReviewChip: String, CaseIterable, Identifiable, Equatable {
    case all
    case unreviewed
    case keep
    case review
    case notUseful

    var id: String { rawValue }

    /// Default chip (F6.12): Unreviewed.
    static let `default`: ReviewChip = .unreviewed

    var title: String {
        switch self {
        case .all: ReviewCopy.chipAll
        case .unreviewed: ReviewCopy.chipUnreviewed
        case .keep: ReviewCopy.chipKeep
        case .review: ReviewCopy.chipNeedsLook
        case .notUseful: ReviewCopy.chipNotUseful
        }
    }

    /// R2 spec §3.7: chips are the C0 filter row, so they carry the shipped
    /// `cleanup.filter.*` identifiers. The earlier `review.chip.*` names are
    /// retired; the harness asserts the new names in the same block that
    /// records the retirement (ios/Harness/main.swift, "R2 chip row").
    var identifier: String {
        switch self {
        case .all: "cleanup.filter.all"
        case .unreviewed: "cleanup.filter.unreviewed"
        case .keep: "cleanup.filter.keep"
        case .review: "cleanup.filter.needsalook"
        case .notUseful: "cleanup.filter.notuseful"
        }
    }

    /// Pure view predicate. All includes every tag; the others match exactly
    /// one stored decision (or the absence of one).
    func includes(_ decision: ReviewDecision?) -> Bool {
        switch self {
        case .all: return true
        case .unreviewed: return decision == nil
        case .keep: return decision == .keep
        case .review: return decision == .review
        case .notUseful: return decision == .discard
        }
    }
}

/// Exact per-chip counts. R2 (spec §3.3, F4): every chip label counts
/// *reviewable* screenshots only, so the four tag labels sum to All and a
/// zero-content row can never appear in a chip or inflate its number.
struct ReviewChipCounts: Equatable {
    var keep = 0
    var review = 0
    var notUseful = 0
    var unreviewed = 0

    var indexed: Int { keep + review + notUseful + unreviewed }

    init() {}

    init(keep: Int, review: Int, notUseful: Int, unreviewed: Int) {
        self.keep = keep
        self.review = review
        self.notUseful = notUseful
        self.unreviewed = unreviewed
    }

    /// Maps the content-filtered vault counts (`reviewSelectionCounts`). The
    /// unfiltered stored-decision totals are never a chip label.
    init(review counts: ReviewSelectionCounts) {
        keep = counts.reviewableKeep
        review = counts.reviewableReview
        notUseful = counts.reviewableNotUseful
        unreviewed = counts.reviewableUnreviewed
    }

    func count(for chip: ReviewChip) -> Int {
        switch chip {
        case .all: indexed
        case .unreviewed: unreviewed
        case .keep: keep
        case .review: review
        case .notUseful: notUseful
        }
    }
}

/// Chip filtering and ordering. The chip decides membership; the existing sort
/// menu decides order (default newest-first, F6.12).
enum ReviewChipFiltering {
    /// Membership is decision **and** content: a zero-content screenshot is
    /// reachable only through the "No text to review" entry, never a tag chip.
    static func rows(_ rows: [ReviewRow], chip: ReviewChip) -> [ReviewRow] {
        rows.filter { $0.isReviewable && chip.includes($0.decision) }
    }

    static func ordered(
        _ rows: [ReviewRow], chip: ReviewChip, sort: ReviewSort
    ) -> [ReviewRow] {
        ReviewSorting.sorted(self.rows(rows, chip: chip), by: sort)
    }

    /// The same order applied to paged grid tiles when the sort menu changes.
    /// Keyset paging stays in `(created_at DESC, id ASC)` order; this only
    /// reorders the tiles already loaded. Ties break on the asset key so the
    /// order is deterministic without rendering an identifier.
    static func ordered(
        _ candidates: [CleanupCandidate], sort: ReviewSort
    ) -> [CleanupCandidate] {
        candidates.sorted { lhs, rhs in
            switch sort {
            case .newest:
                if let order = candidateDateOrder(lhs, rhs) { return order }
            case .oldest:
                if let order = candidateDateOrder(rhs, lhs) { return order }
            case .suggested:
                let lhsBand = lhs.band?.sortRank ?? 3
                let rhsBand = rhs.band?.sortRank ?? 3
                if lhsBand != rhsBand { return lhsBand < rhsBand }
                let lhsScore = lhs.score ?? -1
                let rhsScore = rhs.score ?? -1
                if lhsScore != rhsScore { return lhsScore > rhsScore }
                if let order = candidateDateOrder(lhs, rhs) { return order }
            }
            return lhs.assetID < rhs.assetID
        }
    }

    /// Newest-first date order, or nil when the dates tie or are both absent.
    private static func candidateDateOrder(
        _ lhs: CleanupCandidate, _ rhs: CleanupCandidate
    ) -> Bool? {
        switch (lhs.createdAt, rhs.createdAt) {
        case let (l?, r?): return l == r ? nil : l > r
        case (nil, nil): return nil
        case (nil, _): return false
        case (_, nil): return true
        }
    }
}

/// R2: a chip change in select mode clears the selection and acknowledgements
/// and acks with the existing list-changed notice. Outside select mode it is
/// silent. Pure so the behaviour is pinned off-device.
enum ReviewChipChange {
    static func notice(wasSelecting: Bool) -> String? {
        wasSelecting ? CleanupCopy.listChangedNotice : nil
    }
}

/// Exact per-chip *reviewable* counts (F6.14), now also the source of the chip
/// labels and of the review header caption (R2 F3/F4). `reviewable` is exactly
/// the All chip count and the four tag counts sum to it; `noContent` is the
/// remainder of the index that no chip may contain.
struct ReviewSelectionCounts: Equatable {
    var reviewable = 0
    var reviewableUnreviewed = 0
    var reviewableKeep = 0
    var reviewableReview = 0
    var reviewableNotUseful = 0
    /// Screenshots with a readable saved card (the caption's M).
    var savedCards = 0
    /// Indexed screenshots with no OCR text and no readable card.
    var noContent = 0

    /// Every indexed screenshot = the four tag groups + zero-content.
    var indexed: Int { reviewable + noContent }

    init() {}

    init(
        reviewable: Int,
        reviewableUnreviewed: Int,
        reviewableKeep: Int,
        reviewableReview: Int,
        reviewableNotUseful: Int,
        savedCards: Int = 0,
        noContent: Int = 0
    ) {
        self.reviewable = reviewable
        self.reviewableUnreviewed = reviewableUnreviewed
        self.reviewableKeep = reviewableKeep
        self.reviewableReview = reviewableReview
        self.reviewableNotUseful = reviewableNotUseful
        self.savedCards = savedCards
        self.noContent = noContent
    }

    /// True when the four tag counts add up to All (the F4 invariant).
    var tagsSumToAll: Bool {
        reviewableUnreviewed + reviewableKeep + reviewableReview + reviewableNotUseful
            == reviewable
    }

    func reviewable(for chip: ReviewChip) -> Int {
        switch chip {
        case .all: reviewable
        case .unreviewed: reviewableUnreviewed
        case .keep: reviewableKeep
        case .review: reviewableReview
        case .notUseful: reviewableNotUseful
        }
    }

    /// Kept rows consume cap room but are never bulk-selected (R1-3), so they
    /// count as "kept" only in the chips that can contain them.
    func kept(for chip: ReviewChip) -> Int {
        switch chip {
        case .all, .keep: reviewableKeep
        case .unreviewed, .review, .notUseful: 0
        }
    }

    /// Eligible non-Kept rows in the chip: exactly what Select All may add.
    func eligibleNonKept(for chip: ReviewChip) -> Int {
        max(0, reviewable(for: chip) - kept(for: chip))
    }
}

/// Per-chip Select All over the R1 machinery. The bounded walk itself is
/// `CleanupSelectAll.walk` (cap, page budget, non-advancing-cursor guarantee);
/// this only applies its plan to a chip and keeps the Kept rule.
enum ReviewChipSelectAll {
    /// Applies one walk plan to the in-memory selection.
    ///
    /// A failed or stalled walk applies nothing: the view keeps its selection
    /// and shows the failure. The cap notice therefore only appears when the
    /// 50-cap actually stopped the fill, and an exhausted chip is never called
    /// a cap.
    static func apply(
        plan: CleanupSelectAll.Plan,
        chip: ReviewChip,
        counts: ReviewSelectionCounts,
        selection: inout CleanupSelection
    ) -> CleanupSelectionChange {
        guard plan.stop == .cap || plan.stop == .exhausted else {
            return CleanupSelectionChange()
        }
        var change = selection.selectAll(
            plan.candidates,
            filter: .all,
            exactFilterCount: counts.reviewable(for: chip),
            exactFilterKeptCount: counts.kept(for: chip)
        )
        // The Keep chip has no non-Kept rows, so the shared rule adds nothing.
        // Explain that with the existing R1 Kept copy instead of doing nothing
        // silently.
        if chip == .keep, counts.reviewableKeep > 0,
           !change.notices.contains(.keptSkipped) {
            change.notices.append(.keptSkipped)
        }
        return change
    }

    /// Select All / Deselect All, exactly as the R1 bar names it.
    static func title(
        chip: ReviewChip,
        counts: ReviewSelectionCounts,
        selection: CleanupSelection
    ) -> String {
        selection.middleActionTitle(
            filterCount: counts.reviewable(for: chip),
            filterKeptCount: counts.kept(for: chip)
        )
    }

    /// Enabled while the chip still has eligible rows, or to clear a selection
    /// that is already complete. The Keep chip stays enabled only to explain
    /// the Kept rule.
    static func isEnabled(
        chip: ReviewChip,
        counts: ReviewSelectionCounts,
        selection: CleanupSelection
    ) -> Bool {
        if !selection.isEmpty,
           selection.isComplete(
               filterCount: counts.reviewable(for: chip),
               filterKeptCount: counts.kept(for: chip)
           ) {
            return true
        }
        if counts.eligibleNonKept(for: chip) > 0 { return true }
        return chip == .keep && counts.reviewableKeep > 0
    }
}

/// F6.15: Cleanup is an action on the current selection, enabled only with at
/// least one selected screenshot.
enum ReviewCleanupAction {
    static func isEnabled(_ selectionCount: Int) -> Bool {
        selectionCount > 0
    }

    static func title(_ selectionCount: Int) -> String {
        ReviewCopy.cleanupAction(selectionCount)
    }
}
