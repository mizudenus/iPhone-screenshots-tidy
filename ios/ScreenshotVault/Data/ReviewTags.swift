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

    var identifier: String {
        switch self {
        case .all: "review.chip.all"
        case .unreviewed: "review.chip.unreviewed"
        case .keep: "review.chip.keep"
        case .review: "review.chip.review"
        case .notUseful: "review.chip.notuseful"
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

/// Exact per-chip counts from the stored decisions (`decisionCounts`). They are
/// recomputed on every label change, so a chip can never show a stale number.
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

    /// Maps the vault's decision counts (`discard` is the Not useful tag).
    init(queue: VaultDatabase.ReviewQueueCounts) {
        keep = queue.keep
        review = queue.review
        notUseful = queue.discard
        unreviewed = queue.undecided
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
    static func rows(_ rows: [ReviewRow], chip: ReviewChip) -> [ReviewRow] {
        rows.filter { chip.includes($0.decision) }
    }

    static func ordered(
        _ rows: [ReviewRow], chip: ReviewChip, sort: ReviewSort
    ) -> [ReviewRow] {
        ReviewSorting.sorted(self.rows(rows, chip: chip), by: sort)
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

/// Exact per-chip *reviewable* counts (F6.14). The chip label count is the
/// stored-decision count above; these are the content-filtered counts Select All
/// uses, so a zero-content row can never make the cap notice lie and a finished
/// fill is recognized as complete.
struct ReviewSelectionCounts: Equatable {
    var reviewable = 0
    var reviewableUnreviewed = 0
    var reviewableKeep = 0
    var reviewableReview = 0
    var reviewableNotUseful = 0

    init() {}

    init(
        reviewable: Int,
        reviewableUnreviewed: Int,
        reviewableKeep: Int,
        reviewableReview: Int,
        reviewableNotUseful: Int
    ) {
        self.reviewable = reviewable
        self.reviewableUnreviewed = reviewableUnreviewed
        self.reviewableKeep = reviewableKeep
        self.reviewableReview = reviewableReview
        self.reviewableNotUseful = reviewableNotUseful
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
